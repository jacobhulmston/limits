import Foundation
import Security

/// Gemini limits from the Antigravity CLI (`agy usage --json`), the same numbers the
/// CLI prints. Within each model group Google applies a 5-hour and a weekly limit;
/// the Gemini group comes first and the others (Claude & GPT via Antigravity) follow.
///
/// Going through the CLI keeps the sign-in fresh (agy refreshes its own token) and
/// avoids calling Google's internal quota API directly.
struct GeminiProvider: UsageProvider {
    let id = ProviderID.gemini

    static let candidates = ["~/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        .map { ($0 as NSString).expandingTildeInPath }

    func fetch() async throws -> ProviderUsage {
        guard let agy = Self.candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw ProviderError.notConfigured("Install the Antigravity CLI (agy) and sign in.")
        }
        guard let result = Shell.run(agy, ["usage", "--json"], timeout: 30) else {
            throw ProviderError(message: "agy didn't respond.")
        }
        guard result.status == 0, let json = JSON.object(result.out) else {
            throw ProviderError(message: "Run `agy` once to sign in to Antigravity.")
        }
        var usage = Self.parse(json)
        guard !usage.windows.isEmpty else { throw ProviderError(message: "agy returned no limits.") }
        usage.plan = await Self.planWithin(seconds: 4)
        return usage
    }

    /// The plan name is a nice-to-have. Reading it can wait on a keychain prompt, so
    /// never let it hold up the limits; once read, it's remembered.
    @MainActor private static var cachedPlan: String?

    private static func planWithin(seconds: Double) async -> String? {
        if let plan = await cachedPlan { return plan }
        let plan: String? = await withCheckedContinuation { continuation in
            let once = Once(continuation)
            Task.detached { once.resume(await plan()) }
            Task.detached {
                try? await Task.sleep(for: .seconds(seconds))
                once.resume(nil)
            }
        }
        if let plan { await MainActor.run { cachedPlan = plan } }
        return plan
    }

    /// Resumes a continuation exactly once, whichever side gets there first.
    private final class Once: @unchecked Sendable {
        private var continuation: CheckedContinuation<String?, Never>?
        private let lock = NSLock()
        init(_ continuation: CheckedContinuation<String?, Never>) { self.continuation = continuation }
        func resume(_ value: String?) {
            lock.lock(); let c = continuation; continuation = nil; lock.unlock()
            c?.resume(returning: value)
        }
    }

    // MARK: Parsing

    /// `command.data.groups[].buckets[]` with `window` ("5h" / "weekly"),
    /// `remaining_fraction` and `reset_time`. A window that hasn't started reports a
    /// 1970 reset time.
    static func parse(_ json: [String: Any]) -> ProviderUsage {
        let data = (json["command"] as? [String: Any])?["data"] as? [String: Any]
        var groups = data?["groups"] as? [[String: Any]] ?? []
        // Gemini first, so it's what the menu bar's two bars show.
        groups.sort { isGemini($0) && !isGemini($1) }

        var windows: [LimitWindow] = []
        for group in groups {
            let suffix = isGemini(group) ? "" : " · " + shortName(group["name"] as? String ?? "Other")
            let buckets = (group["buckets"] as? [[String: Any]] ?? []).sorted { window($0) < window($1) }
            for bucket in buckets {
                guard let left = JSON.double(bucket["remaining_fraction"]) else { continue }
                let isSession = (bucket["window"] as? String) == "5h"
                let reset = ISODate.parse(bucket["reset_time"]).flatMap { $0.timeIntervalSince1970 > 86_400 ? $0 : nil }
                windows.append(LimitWindow(
                    title: (isSession ? "Session" : "Weekly") + suffix,
                    percent: min(100, max(0, (1 - left) * 100)),
                    resetsAt: reset,
                    duration: isSession ? 5 * 3600 : 7 * 86_400
                ))
            }
        }
        return ProviderUsage(plan: nil, windows: windows, spend: nil)
    }

    private static func isGemini(_ group: [String: Any]) -> Bool {
        (group["name"] as? String ?? "").localizedCaseInsensitiveContains("gemini")
    }

    /// Session before weekly.
    private static func window(_ bucket: [String: Any]) -> Int {
        (bucket["window"] as? String) == "5h" ? 0 : 1
    }

    /// "Claude and GPT models" → "Claude & GPT".
    static func shortName(_ name: String) -> String {
        name.replacingOccurrences(of: " models", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " Models", with: "")
            .replacingOccurrences(of: " and ", with: " & ")
    }

    // MARK: Plan

    /// The plan name comes from Code Assist's account endpoint, using the sign-in agy
    /// keeps in the keychain. Optional: the limits work without it.
    private static func plan() async -> String? {
        guard let stored = keychainItem(), let token = accessToken(from: stored),
              token.expiry.map({ $0 > Date() }) ?? true else { return nil }
        var request = URLRequest(url: URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["metadata": ["ideType": "ANTIGRAVITY", "pluginType": "GEMINI"]])
        request.setValue("Bearer \(token.value)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.isOK == true, let json = JSON.object(data) else { return nil }
        return planLabel(json)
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

    // MARK: Credentials

    struct Token { let value: String; let expiry: Date? }

    /// agy stores its sign-in via go-keyring: `go-keyring-base64:<json>`.
    static func accessToken(from stored: String) -> Token? {
        let prefix = "go-keyring-base64:"
        let payload = stored.hasPrefix(prefix)
            ? Data(base64Encoded: String(stored.dropFirst(prefix.count)))
            : Data(stored.utf8)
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
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }
}
