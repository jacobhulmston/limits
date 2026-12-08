import XCTest
@testable import Limits

final class GeminiTests: XCTestCase {
    /// Trimmed from real `agy usage --json` output.
    private let sample: [String: Any] = ["command": ["name": "usage", "data": ["groups": [
        ["name": "Claude and GPT models", "buckets": [
            ["id": "3p-weekly", "window": "weekly", "remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z"],
            ["id": "3p-5h", "window": "5h", "remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z"],
        ]],
        ["name": "Gemini Models", "buckets": [
            ["id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.9617, "reset_time": "2026-12-15T00:04:31Z"],
            ["id": "gemini-5h", "window": "5h", "remaining_fraction": 0.8473, "reset_time": "2026-12-08T05:04:31Z"],
        ]],
    ]]]]

    func testGeminiGroupComesFirstAsSessionThenWeekly() {
        let usage = GeminiProvider.parse(sample)
        XCTAssertEqual(usage.windows.map(\.title),
                       ["Session", "Weekly", "Session · Claude & GPT", "Weekly · Claude & GPT"])
        XCTAssertEqual(usage.windows[0].percent, 15.27, accuracy: 0.01)
        XCTAssertEqual(usage.windows[1].percent, 3.83, accuracy: 0.01)
        XCTAssertEqual(usage.windows[0].duration, 5 * 3600)
        XCTAssertEqual(usage.windows[1].duration, 7 * 86_400)
    }

    func testUnstartedWindowHasNoResetTime() {
        let usage = GeminiProvider.parse(sample)
        XCTAssertNil(usage.windows[2].resetsAt)
        XCTAssertEqual(usage.windows[2].paceState, .notStarted)
        XCTAssertNotNil(usage.windows[0].resetsAt)
    }

    func testGeminiWindowsFeedSessionCost() {
        XCTAssertNotNil(SessionCostTracker.sample(from: GeminiProvider.parse(sample), at: Date()))
    }

    func testReadsGoKeyringToken() throws {
        let json = #"{"token":{"access_token":"abc","expiry":"2026-12-08T00:32:01.069648Z"}}"#
        let stored = "go-keyring-base64:" + Data(json.utf8).base64EncodedString()
        let token = try XCTUnwrap(GeminiProvider.accessToken(from: stored))
        XCTAssertEqual(token.value, "abc")
        XCTAssertNotNil(token.expiry)
    }

    func testPlanLabel() {
        XCTAssertEqual(GeminiProvider.planLabel(["currentTier": ["id": "free-tier"],
                                                 "paidTier": ["id": "free-tier", "name": "Antigravity Starter Quota"]]), "Free")
        XCTAssertEqual(GeminiProvider.planLabel(["currentTier": ["id": "free-tier"],
                                                 "paidTier": ["id": "g1-pro-tier", "name": "Google AI Pro"]]), "Pro")
    }
}
