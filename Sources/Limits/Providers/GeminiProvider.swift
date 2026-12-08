import Foundation
import Security

/// Gemini quota for the Antigravity agent (what T3 Code runs for Gemini). The agent
/// keeps its Google sign-in in the login keychain (service "gemini", account
/// "antigravity", stored by go-keyring as `go-keyring-base64:<json>`).
///
/// The access token lasts an hour and the agent refreshes it while you use Gemini.
/// Limits doesn't refresh it itself: that needs the agent's own client secret, which
/// isn't ours to copy. Quota only moves when you use Gemini, and then the token is
/// fresh, so the numbers stay right; between uses the last reading stays on screen.
struct GeminiProvider: UsageProvider {
    let id = ProviderID.gemini

    private let base = "https://cloudcode-pa.googleapis.com/v1internal"

    func fetch() async throws -> ProviderUsage {
        guard let stored = Self.keychainItem() else {
            throw ProviderError.notConfigured("Not signed in. Sign in to Gemini (Antigravity) in T3 Code.")
        }
        guard let token = Self.accessToken(from: stored) else {
            throw ProviderError(message: "Couldn't read the Gemini sign-in.")
        }
        if let expiry = token.expiry, expiry < Date() {
            throw ProviderError(message: "Sign-in expired. Use Gemini in T3 Code to refresh it.")
        }

        let assist = try await post("loadCodeAssist", token.value, ["metadata": ["ideType": "ANTIGRAVITY", "pluginType": "GEMINI"]])
        let project = (assist["cloudaicompanionProject"] as? String)
            ?? (assist["cloudaicompanionProject"] as? [String: Any])?["id"] as? String
        let quota = try await post("retrieveUserQuota", token.value, project.map { ["project": $0] } ?? [:])

        var usage = Self.parse(quota)
        usage.plan = Self.planLabel(assist)
        return usage
    }

    // MARK: Parsing

    /// Each model has a bucket with the fraction left and when it resets. They share
    /// allowances, so show the tightest per window length: the free plan has a weekly
    /// allowance, paid plans a 5-hour one. An untouched window keeps sliding its reset
    /// to "now + length", so the length can be read off the reset time.
    static func parse(_ json: [String: Any], now: Date = Date()) -> ProviderUsage {
        let buckets = (json["buckets"] as? [[String: Any]] ?? []).filter {
            !(($0["modelId"] as? String) ?? "").hasPrefix("tab_")   // autocomplete, no real limit
        }
        var session: (left: Double, reset: Date)?
        var weekly: (left: Double, reset: Date)?
        for bucket in buckets {
            guard let left = JSON.double(bucket["remainingFraction"]),
                  let reset = ISODate.parse(bucket["resetTime"]) else { continue }
            let isSession = reset.timeIntervalSince(now) <= 5 * 3600 + 600
            let current = isSession ? session : weekly
            if current == nil || left < current!.left {
                if isSession { session = (left, reset) } else { weekly = (left, reset) }
            }
        }

        var windows: [LimitWindow] = []
        if let session {
            windows.append(LimitWindow(title: "Session", percent: used(session.left), resetsAt: session.reset, duration: 5 * 3600))
        }
        if let weekly {
            windows.append(LimitWindow(title: "Weekly", percent: used(weekly.left), resetsAt: weekly.reset, duration: 7 * 86_400))
        }
        return ProviderUsage(plan: nil, windows: windows, spend: nil)
    }

    private static func used(_ remainingFraction: Double) -> Double {
        min(100, max(0, (1 - remainingFraction) * 100))
    }

    /// `currentTier` can stay "free-tier" while a paid plan (e.g. Google AI Pro) is
    /// attached as `paidTier`, so prefer the paid one when there is one.
    static func planLabel(_ assist: [String: Any]) -> String? {
        let paid = assist["paidTier"] as? [String: Any]
        if let id = paid?["id"] as? String, !id.contains("free"), let name = paid?["name"] as? String {
            return name.replacingOccurrences(of: "Google AI ", with: "")
        }
        let tier = assist["currentTier"] as? [String: Any]
        if let id = tier?["id"] as? String, id.contains("free") { return "Free" }
        return tier?["name"] as? String
    }

    // MARK: Network

    private func post(_ method: String, _ token: String, _ body: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "\(base):\(method)")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The quota endpoint only answers clients that identify as the Antigravity agent;
        // anything else gets a "no valid licence" 403.
        request.setValue("antigravity", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError(message: "No response from Gemini") }
        switch http.statusCode {
        case 200..<300: break
        case 401: throw ProviderError(message: "Sign-in expired. Use Gemini in T3 Code to refresh it.")
        case 403: throw ProviderError(message: "Gemini refused the request (403).")
        default: throw ProviderError(message: "Gemini returned \(http.statusCode)")
        }
        guard let json = JSON.object(data) else { throw ProviderError(message: "Couldn't read Gemini's response") }
        return json
    }

    // MARK: Credentials

    struct Token { let value: String; let expiry: Date? }

    static func accessToken(from stored: String) -> Token? {
        let prefix = "go-keyring-base64:"
        let payload: Data?
        if stored.hasPrefix(prefix) {
            payload = Data(base64Encoded: String(stored.dropFirst(prefix.count)))
        } else {
            payload = Data(stored.utf8)
        }
        guard let payload, let root = JSON.object(payload),
              let token = root["token"] as? [String: Any],
              let value = token["access_token"] as? String, !value.isEmpty else { return nil }
        return Token(value: value, expiry: ISODate.parse(token["expiry"]))
    }

    private static func keychainItem() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "gemini",
            kSecAttrAccount as String: "antigravity",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data, let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return text
        }
        guard let result = Shell.run("/usr/bin/security", ["find-generic-password", "-s", "gemini", "-a", "antigravity", "-w"], timeout: 60),
              result.status == 0 else { return nil }
        let text = result.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
