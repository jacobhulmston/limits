import CommonCrypto
import Foundation
import Security

/// Cursor plan usage via the same internal endpoint Cursor's dashboard uses.
/// Credentials come from the signed-in Cursor app's local state database.
struct CursorProvider: UsageProvider {
    let id = ProviderID.cursor

    private let usageURL = URL(string: "https://api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage")!
    private var database: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    }

    func fetch() async throws -> ProviderUsage {
        guard let stored = read("cursorAuth/accessToken") else {
            throw ProviderError.notConfigured("Not signed in. Open Cursor and sign in.")
        }
        guard let token = SafeStorage.decode(stored) else {
            throw ProviderError(message: "Couldn't unlock Cursor's sign-in. Allow keychain access to “Cursor Safe Storage”.")
        }

        var request = URLRequest(url: usageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError(message: "No response from Cursor") }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw ProviderError(message: "Sign-in expired. Open Cursor to refresh it.")
        default: throw ProviderError(message: "Cursor returned \(http.statusCode)")
        }
        guard let json = JSON.object(data) else { throw ProviderError(message: "Couldn't read Cursor's response") }

        var usage = Self.parse(json)
        usage.plan = read("cursorAuth/stripeMembershipType").map(Self.planLabel)
        return usage
    }

    /// Cursor meters two pools against the plan's included usage: Auto (incl. Composer)
    /// and named API models. Both reset with the billing cycle.
    static func parse(_ json: [String: Any]) -> ProviderUsage {
        let plan = json["planUsage"] as? [String: Any] ?? [:]
        let end = JSON.double(json["billingCycleEnd"]).map { Date(timeIntervalSince1970: $0 / 1000) }
        let start = JSON.double(json["billingCycleStart"]).map { Date(timeIntervalSince1970: $0 / 1000) }
        var cycle: TimeInterval = 30 * 86_400
        if let start, let end { cycle = end.timeIntervalSince(start) }

        func window(_ title: String, _ key: String) -> LimitWindow? {
            JSON.double(plan[key]).map {
                LimitWindow(title: title, percent: min(100, max(0, $0)), resetsAt: end, duration: cycle)
            }
        }

        var windows = [window("Auto", "autoPercentUsed"), window("API models", "apiPercentUsed")].compactMap { $0 }
        if windows.isEmpty, let total = window("Monthly", "totalPercentUsed") { windows = [total] }
        return ProviderUsage(plan: nil, windows: windows, spend: nil)
    }

    private func read(_ key: String) -> String? {
        guard FileManager.default.fileExists(atPath: database.path),
              let result = Shell.run("/usr/bin/sqlite3", ["-readonly", database.path,
                  "SELECT value FROM ItemTable WHERE key = '\(key)' LIMIT 1;"]),
              result.status == 0 else { return nil }
        let value = result.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func planLabel(_ raw: String) -> String {
        raw.lowercased() == "pro_plus" ? "Pro+" : raw.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

/// Cursor (3.3x+) stores auth tokens as `cursor-safe-storage:v1:<base64>`, where the
/// payload is Electron `safeStorage` output. On macOS that's "v10" + AES-128-CBC with
/// a key derived (PBKDF2-SHA1, "saltysalt", 1003 rounds) from the "Cursor Safe Storage"
/// keychain password, IV of 16 spaces. Older builds store the token in plain text.
private enum SafeStorage {
    static let prefix = "cursor-safe-storage:v1:"
    private static var cachedKey: Data?

    static func decode(_ stored: String) -> String? {
        guard stored.hasPrefix(prefix) else { return stored }
        guard let blob = Data(base64Encoded: String(stored.dropFirst(prefix.count))),
              blob.starts(with: Data("v10".utf8)),
              let key = key() else { return nil }

        let ciphertext = Data(blob.dropFirst(3))
        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var out = Data(count: ciphertext.count + kCCBlockSizeAES128)
        let outCount = out.count
        var written = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            ciphertext.withUnsafeBytes { inPtr in
                iv.withUnsafeBytes { ivPtr in
                    key.withUnsafeBytes { keyPtr in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyPtr.baseAddress, key.count, ivPtr.baseAddress,
                                inPtr.baseAddress, ciphertext.count,
                                outPtr.baseAddress, outCount, &written)
                    }
                }
            }
        }
        guard status == kCCSuccess else { cachedKey = nil; return nil }
        let token = String(decoding: out.prefix(written), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    /// Reads Cursor's safeStorage password in-process, so macOS shows its own
    /// "Limits wants to use…" prompt (choose Always Allow) instead of silently refusing
    /// the `security` CLI. Falls back to the CLI if the native read fails.
    private static func keychainPassword() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Cursor Safe Storage",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data, !data.isEmpty {
            return data
        }
        guard let result = Shell.run("/usr/bin/security", ["find-generic-password", "-s", "Cursor Safe Storage", "-w"], timeout: 60),
              result.status == 0 else { return nil }
        let text = result.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : Data(text.utf8)
    }

    private static func key() -> Data? {
        if let cachedKey { return cachedKey }
        guard let password = keychainPassword() else { return nil }
        let salt = Data("saltysalt".utf8)
        var key = Data(count: kCCKeySizeAES128)
        let status = key.withUnsafeMutableBytes { keyPtr in
            password.withUnsafeBytes { pwPtr in
                salt.withUnsafeBytes { saltPtr in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         pwPtr.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                         saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                         keyPtr.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        cachedKey = key
        return key
    }
}
