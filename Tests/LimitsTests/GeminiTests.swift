import XCTest
@testable import Limits

final class GeminiTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func iso(_ offset: TimeInterval) -> String {
        ISO8601DateFormatter().string(from: now.addingTimeInterval(offset))
    }

    func testFreePlanIsOneWeeklyWindowAtTheTightestModel() {
        let usage = GeminiProvider.parse(["buckets": [
            ["modelId": "gemini-3-flash", "remainingFraction": 0.8, "resetTime": iso(5 * 86_400)],
            ["modelId": "gemini-3.5-flash-lite", "remainingFraction": 0.6, "resetTime": iso(5 * 86_400)],
            ["modelId": "tab_flash_lite_preview", "remainingFraction": 0.1],
        ]], now: now)
        XCTAssertEqual(usage.windows.map(\.title), ["Weekly"])
        XCTAssertEqual(usage.windows.first?.percent ?? 0, 40, accuracy: 0.001)
    }

    func testShortResetIsASession() {
        let usage = GeminiProvider.parse(["buckets": [
            ["modelId": "gemini-3-pro", "remainingFraction": 0.25, "resetTime": iso(3 * 3600)],
            ["modelId": "gemini-3-flash", "remainingFraction": 0.9, "resetTime": iso(6 * 86_400)],
        ]], now: now)
        XCTAssertEqual(usage.windows.map(\.title), ["Session", "Weekly"])
        XCTAssertEqual(usage.windows.first?.percent ?? 0, 75, accuracy: 0.001)
    }

    func testReadsGoKeyringToken() throws {
        let json = #"{"token":{"access_token":"abc","expiry":"2026-12-08T00:32:01.069648Z"}}"#
        let stored = "go-keyring-base64:" + Data(json.utf8).base64EncodedString()
        let token = try XCTUnwrap(GeminiProvider.accessToken(from: stored))
        XCTAssertEqual(token.value, "abc")
        XCTAssertNotNil(token.expiry)
    }

    func testPlanLabel() {
        XCTAssertEqual(GeminiProvider.planLabel(["currentTier": ["id": "free-tier"]]), "Free")
        XCTAssertEqual(GeminiProvider.planLabel(["currentTier": ["id": "free-tier"],
                                                 "paidTier": ["id": "free-tier", "name": "Antigravity Starter Quota"]]), "Free")
        XCTAssertEqual(GeminiProvider.planLabel(["currentTier": ["id": "free-tier"],
                                                 "paidTier": ["id": "g1-pro-tier", "name": "Google AI Pro"]]), "Pro")
    }
}
