import Foundation

/// Codex (ChatGPT plan) limits from `~/.codex/auth.json`, the file `codex login` writes.
/// Endpoint and window handling ported from the Claude Usage fork (originally CodexBar, MIT).
struct CodexProvider: UsageProvider {
    let id = ProviderID.codex

    private let refreshURL = URL(string: "https://auth.openai.com/oauth/token")!
    private let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"

    private var home: URL {
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }
    private var authFile: URL { home.appendingPathComponent("auth.json") }

    func fetch() async throws -> ProviderUsage {
        var creds = try loadCredentials()
        if creds.isStale { creds = (try? await refresh(creds)) ?? creds }

        do {
            return try await fetchUsage(creds)
        } catch let error as ProviderError where error.message.hasPrefix("Sign-in") && creds.refreshToken != nil {
            // Access token died before the 8-day mark: refresh once and retry.
            return try await fetchUsage(try await refresh(creds))
        }
    }

    private func fetchUsage(_ creds: Credentials) async throws -> ProviderUsage {
        async let credits = fetchResetCredits(creds)
        var request = URLRequest(url: endpoint("/wham/usage", "/api/codex/usage"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Bearer \(creds.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let account = creds.accountID { request.setValue(account, forHTTPHeaderField: "ChatGPT-Account-Id") }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError(message: "No response from Codex") }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw ProviderError(message: "Sign-in expired. Run `codex login`.")
        default: throw ProviderError(message: "Codex returned \(http.statusCode)")
        }
        guard let json = JSON.object(data) else { throw ProviderError(message: "Couldn't read Codex's response") }
        var usage = Self.parse(json)
        usage.resetCredits = await credits
        if !usage.resetCredits.isEmpty { usage.resetsAvailable = usage.resetCredits.count }
        return usage
    }

    // MARK: Parsing

    static func parse(_ json: [String: Any]) -> ProviderUsage {
        struct Window { let percent: Double; let reset: Date?; let minutes: Int? }

        func window(_ any: Any?) -> Window? {
            guard let w = any as? [String: Any] else { return nil }
            var pct = JSON.double(w["used_percent"])
            if pct == nil, let remaining = JSON.double(w["remaining_percent"] ?? w["percent_remaining"]) { pct = 100 - remaining }
            return Window(
                percent: pct ?? 0,
                reset: JSON.double(w["reset_at"]).map { Date(timeIntervalSince1970: $0) },
                minutes: JSON.double(w["limit_window_seconds"]).map { Int($0) / 60 }
            )
        }

        let rate = json["rate_limit"] as? [String: Any]
        let windows = [window(rate?["primary_window"]), window(rate?["secondary_window"])].compactMap { $0 }

        // primary/secondary aren't guaranteed to be session/weekly: classify by length.
        var session: Window?, weekly: Window?
        for w in windows {
            if w.minutes == 10080 { weekly = w } else if session == nil { session = w } else { weekly = weekly ?? w }
        }

        var out: [LimitWindow] = []
        if let session { out.append(LimitWindow(title: "Session", percent: session.percent, resetsAt: session.reset,
                                                duration: TimeInterval((session.minutes ?? 300) * 60))) }
        if let weekly { out.append(LimitWindow(title: "Weekly", percent: weekly.percent, resetsAt: weekly.reset,
                                               duration: TimeInterval((weekly.minutes ?? 10080) * 60))) }

        let plan = (json["plan_type"] as? String).map { $0.replacingOccurrences(of: "_", with: " ").capitalized }
        // Codex's "Reset usage" credits: prefer the count that applies to this plan.
        let resets = json["rate_limit_reset_credits"] as? [String: Any]
        // `available_count` is what you own; `applicable_…` drops to 0 whenever a reset
        // wouldn't do anything right now (e.g. you still have headroom), so don't use it.
        let available = JSON.double(resets?["available_count"]).map { Int($0) }

        return ProviderUsage(plan: plan, windows: out, spend: nil, resetsAvailable: available)
    }

    // MARK: Endpoint

    /// Lists unused limit resets with their expiry dates. Read-only GET: never call the
    /// sibling `/consume` endpoint, which spends a reset. Optional extra, so failures are quiet.
    private func fetchResetCredits(_ creds: Credentials) async -> [ResetCredit] {
        var request = URLRequest(url: endpoint("/wham/rate-limit-reset-credits", "/api/codex/rate-limit-reset-credits"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.setValue("Bearer \(creds.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let account = creds.accountID { request.setValue(account, forHTTPHeaderField: "ChatGPT-Account-Id") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.isOK == true,
              let json = JSON.object(data) else { return [] }
        return Self.parseResetCredits(json)
    }

    static func parseResetCredits(_ json: [String: Any]) -> [ResetCredit] {
        let list = json["credits"] as? [[String: Any]] ?? []
        return list
            .filter { ($0["status"] as? String ?? "available") == "available" && ($0["is_supported_by_plan"] as? Bool ?? true) }
            .map { ResetCredit(id: $0["id"] as? String ?? UUID().uuidString,
                               title: ($0["title"] as? String) ?? "Limit reset",
                               expiresAt: ISODate.parse($0["expires_at"])) }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    /// Honours `chatgpt_base_url` in ~/.codex/config.toml (enterprise proxies), which use
    /// `/api/codex/…` paths instead of the ChatGPT backend's `/wham/…`.
    private func endpoint(_ backendPath: String, _ apiPath: String) -> URL {
        var base = "https://chatgpt.com/backend-api"
        if let toml = try? String(contentsOf: home.appendingPathComponent("config.toml"), encoding: .utf8) {
            for line in toml.split(whereSeparator: \.isNewline) {
                let code = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                let parts = code.split(separator: "=", maxSplits: 1)
                guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "chatgpt_base_url" else { continue }
                base = parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
        }
        while base.hasSuffix("/") { base.removeLast() }
        if (base.hasPrefix("https://chatgpt.com") || base.hasPrefix("https://chat.openai.com")), !base.contains("/backend-api") {
            base += "/backend-api"
        }
        let path = base.contains("/backend-api") ? backendPath : apiPath
        return URL(string: base + path)!
    }

    // MARK: Credentials

    private struct Credentials {
        var raw: [String: Any]
        var accessToken: String
        var refreshToken: String?
        var idToken: String?
        var accountID: String?
        var lastRefresh: Date?

        /// Codex CLI refreshes every 8 days; match it.
        var isStale: Bool {
            guard refreshToken != nil else { return false }
            guard let lastRefresh else { return true }
            return Date().timeIntervalSince(lastRefresh) > 8 * 86_400
        }
    }

    private func loadCredentials() throws -> Credentials {
        guard let data = try? Data(contentsOf: authFile), let root = JSON.object(data) else {
            throw ProviderError.notConfigured("Not signed in. Run `codex login`.")
        }
        let tokens = root["tokens"] as? [String: Any] ?? [:]
        guard let access = (tokens["access_token"] as? String) ?? (root["OPENAI_API_KEY"] as? String), !access.isEmpty else {
            throw ProviderError.notConfigured("Not signed in. Run `codex login`.")
        }
        let idToken = tokens["id_token"] as? String
        var account = tokens["account_id"] as? String
        if account == nil {
            for jwt in [idToken, access].compactMap({ $0 }) {
                let claims = JSON.jwtPayload(jwt)
                account = (claims?["https://api.openai.com/auth"] as? [String: Any])?["chatgpt_account_id"] as? String
                    ?? claims?["chatgpt_account_id"] as? String
                if account != nil { break }
            }
        }
        return Credentials(
            raw: root,
            accessToken: access,
            refreshToken: (tokens["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            idToken: idToken,
            accountID: account,
            lastRefresh: ISODate.parse(root["last_refresh"])
        )
    }

    private func refresh(_ creds: Credentials) async throws -> Credentials {
        guard let refreshToken = creds.refreshToken else { return creds }
        var request = URLRequest(url: refreshURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "client_id": clientID, "grant_type": "refresh_token",
            "refresh_token": refreshToken, "scope": "openid profile email",
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let json = JSON.object(data) else {
            throw ProviderError(message: "Sign-in expired. Run `codex login`.")
        }

        var updated = creds
        updated.accessToken = json["access_token"] as? String ?? creds.accessToken
        updated.refreshToken = json["refresh_token"] as? String ?? refreshToken
        updated.idToken = json["id_token"] as? String ?? creds.idToken
        updated.lastRefresh = Date()

        // Write back atomically so the Codex CLI picks up the rotated refresh token.
        var tokens = creds.raw["tokens"] as? [String: Any] ?? [:]
        tokens["access_token"] = updated.accessToken
        tokens["refresh_token"] = updated.refreshToken
        if let id = updated.idToken { tokens["id_token"] = id }
        updated.raw["tokens"] = tokens
        updated.raw["last_refresh"] = ISO8601DateFormatter().string(from: Date())
        if let out = try? JSONSerialization.data(withJSONObject: updated.raw, options: [.prettyPrinted, .sortedKeys]) {
            let staged = authFile.deletingLastPathComponent().appendingPathComponent(".auth.json.limits-\(UUID().uuidString)")
            if FileManager.default.createFile(atPath: staged.path, contents: out, attributes: [.posixPermissions: 0o600]),
               rename(staged.path, authFile.path) != 0 {
                try? FileManager.default.removeItem(at: staged)
            }
        }
        return updated
    }
}
