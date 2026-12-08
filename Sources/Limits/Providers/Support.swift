import Foundation

enum Shell {
    /// Runs a tool with a hard timeout. `/usr/bin/security` has been seen to hang on
    /// some macOS builds, so nothing here may block forever.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 5) -> (status: Int32, out: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice   // an unread pipe could fill and stall the child
        do { try process.run() } catch { return nil }

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        // Read while running so a large payload can't fill the pipe and deadlock.
        let data = out.fileHandleForReading.readDataToEndOfFile()
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

enum JSON {
    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func object(_ string: String) -> [String: Any]? {
        object(Data(string.utf8))
    }

    /// Numbers arrive as Int, Double or String depending on the API's mood.
    static func double(_ value: Any?) -> Double? {
        switch value {
        case let v as Double: v.isFinite ? v : nil
        case let v as Int: Double(v)
        case let v as NSNumber: v.doubleValue
        case let v as String: Double(v)
        default: nil
        }
    }

    static func jwtPayload(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64.append("=") }
        return Data(base64Encoded: b64).flatMap { object($0) }
    }
}

enum ISODate {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    static func parse(_ value: Any?) -> Date? {
        guard var s = value as? String, !s.isEmpty else { return nil }
        if let d = fractional.date(from: s) ?? plain.date(from: s) { return d }
        // Microsecond precision ("…:00.123456+00:00") trips the formatter; drop the fraction.
        if let r = s.range(of: #"\.\d+"#, options: .regularExpression) {
            s.removeSubrange(r)
            return plain.date(from: s)
        }
        return nil
    }
}

extension HTTPURLResponse {
    var isOK: Bool { (200..<300).contains(statusCode) }
}
