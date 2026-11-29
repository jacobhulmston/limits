import Foundation

/// Claude subscription limits via Claude Code's OAuth sign-in.
///
/// Credentials live in the login keychain item Claude Code writes
/// ("Claude Code-credentials"). Claude Code refreshes the token while you use it;
/// when it has gone stale (CLI idle), we refresh once and write the rotated tokens
/// back to the same item, so the CLI keeps working and never needs `/login`.
struct ClaudeProvider: UsageProvider {
    let id = ProviderID.claude

    private let service = "Claude Code-credentials"
    private let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    private let refreshURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    private let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"

    func fetch() async throws -> ProviderUsage {
        var creds = try loadCredentials()
        if creds.isExpired {
            creds = try await refresh(creds)
        }

        var request = URLRequest(url: usageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Bearer \(creds.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError(message: "No response from Claude") }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw ProviderError(message: "Sign-in expired. Open Claude Code to refresh it.")
        case 429: throw ProviderError(message: "Claude is rate-limiting usage checks. Will retry.")
        default: throw ProviderError(message: "Claude returned \(http.statusCode)")
        }
        guard let json = JSON.object(data) else { throw ProviderError(message: "Couldn't read Claude's response") }

        var usage = Self.parse(json)
        usage.plan = creds.plan
        return usage
    }

    // MARK: Parsing

    static func parse(_ json: [String: Any]) -> ProviderUsage {
        let week: TimeInterval = 7 * 86_400
        func window(_ key: String, _ title: String, _ duration: TimeInterval = week) -> LimitWindow? {
            guard let w = json[key] as? [String: Any], let pct = JSON.double(w["utilization"]) else { return nil }
            return LimitWindow(title: title, percent: pct, resetsAt: ISODate.parse(w["resets_at"]), duration: duration)
        }

        var windows: [LimitWindow] = []
        if let s = window("five_hour", "Session", 5 * 3600) { windows.append(s) }
        if let w = window("seven_day", "Weekly") { windows.append(w) }

        // Per-model weekly caps. Newer responses put these in `limits[]` and null the
        // legacy seven_day_* fields, so prefer `limits[]` and fall back to the old keys.
        var models: [LimitWindow] = []
        if let limits = json["limits"] as? [[String: Any]] {
            for limit in limits where limit["kind"] as? String == "weekly_scoped" {
                guard let model = (limit["scope"] as? [String: Any])?["model"] as? [String: Any],
                      let name = model["display_name"] as? String,
                      let pct = JSON.double(limit["percent"]) else { continue }
                models.append(LimitWindow(title: "Weekly · \(name)", percent: pct, resetsAt: ISODate.parse(limit["resets_at"]), duration: week))
            }
        }
        if models.isEmpty {
            for (key, name) in [("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet"), ("seven_day_fable", "Fable")] {
                if let w = window(key, "Weekly · \(name)") { models.append(w) }
            }
        }
        windows += models

        var spend: Spend?
        if let extra = json["extra_usage"] as? [String: Any],
           extra["is_enabled"] as? Bool == true,
           let limit = JSON.double(extra["monthly_limit"]), limit > 0 {
            // Amounts are reported in minor units (pence / cents).
            let used = JSON.double(extra["used_credits"]) ?? 0
            spend = Spend(used: used / 100, limit: limit / 100, currency: extra["currency"] as? String)
        }

        return ProviderUsage(plan: nil, windows: windows, spend: spend)
    }

    // MARK: Credentials

    private struct Credentials {
        var raw: [String: Any]          // full keychain JSON, so write-back preserves unknown keys
        var accessToken: String
        var refreshToken: String?
        var expiresAt: Date?
        var plan: String?

        var isExpired: Bool {
            guard let expiresAt else { return false }
            return expiresAt.timeIntervalSinceNow < 60
        }
    }

    private func loadCredentials() throws -> Credentials {
        let fileURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/.credentials.json")
        let keychain = Shell.run("/usr/bin/security", ["find-generic-password", "-s", service, "-a", NSUserName(), "-w"], timeout: 60)
        let raw: String
        if let keychain, keychain.status == 0, !keychain.out.isEmpty {
            raw = keychain.out
        } else if let file = try? String(contentsOf: fileURL, encoding: .utf8) {
            raw = file
        } else {
            throw ProviderError.notConfigured("Not signed in. Run `claude` and log in.")
        }

        guard let root = JSON.object(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String else {
            throw ProviderError(message: "Couldn't read Claude Code's sign-in")
        }
        return Credentials(
            raw: root,
            accessToken: token,
            refreshToken: oauth["refreshToken"] as? String,
            expiresAt: JSON.double(oauth["expiresAt"]).map { Date(timeIntervalSince1970: $0 / 1000) },
            plan: (oauth["subscriptionType"] as? String).map(Self.planLabel)
        )
    }

    private func refresh(_ creds: Credentials) async throws -> Credentials {
        guard let refreshToken = creds.refreshToken else {
            throw ProviderError(message: "Sign-in expired. Open Claude Code to refresh it.")
        }
        var form = URLComponents()
        form.queryItems = [
            .init(name: "grant_type", value: "refresh_token"),
            .init(name: "refresh_token", value: refreshToken),
            .init(name: "client_id", value: clientID),
        ]
        var request = URLRequest(url: refreshURL, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data((form.percentEncodedQuery ?? "").utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.isOK == true,
              let json = JSON.object(data),
              let access = json["access_token"] as? String else {
            throw ProviderError(message: "Sign-in expired. Open Claude Code to refresh it.")
        }

        var updated = creds
        updated.accessToken = access
        updated.refreshToken = (json["refresh_token"] as? String) ?? refreshToken
        let expiresIn = JSON.double(json["expires_in"]) ?? 3600
        updated.expiresAt = Date().addingTimeInterval(expiresIn)

        // Hand the rotated tokens back to Claude Code. Single-line JSON: newlines have
        // been seen to corrupt values stored through `security -w`.
        var oauth = creds.raw["claudeAiOauth"] as? [String: Any] ?? [:]
        oauth["accessToken"] = updated.accessToken
        oauth["refreshToken"] = updated.refreshToken
        oauth["expiresAt"] = Int64(updated.expiresAt!.timeIntervalSince1970 * 1000)
        updated.raw["claudeAiOauth"] = oauth
        if let out = try? JSONSerialization.data(withJSONObject: updated.raw, options: [.sortedKeys]) {
            _ = Shell.run("/usr/bin/security", ["add-generic-password", "-U", "-s", service, "-a", NSUserName(),
                                                "-w", String(decoding: out, as: UTF8.self)])
        }
        return updated
    }

    private static func planLabel(_ raw: String) -> String {
        switch raw.lowercased() {
        case "max": "Max"
        case "pro": "Pro"
        case "team": "Team"
        case "enterprise": "Enterprise"
        default: raw.capitalized
        }
    }
}
