import XCTest
@testable import Limits

final class PaceTests: XCTestCase {
    /// A 5h window that's `elapsed` of the way through, with `used`% gone.
    private func window(used: Double, elapsed: Double) -> LimitWindow {
        let duration: TimeInterval = 5 * 3600
        return LimitWindow(title: "Session", percent: used,
                           resetsAt: Date().addingTimeInterval(duration * (1 - elapsed)), duration: duration)
    }

    func testUpToTwentyPointsOverStaysNeutral() {
        XCTAssertEqual(window(used: 20, elapsed: 0.5).paceState, .onPace)
        XCTAssertEqual(window(used: 50, elapsed: 0.5).paceState, .onPace)
        XCTAssertEqual(window(used: 69.5, elapsed: 0.5).paceState, .onPace)
    }

    func testOrangeFromTwentyOneToFiftyOver() {
        XCTAssertEqual(window(used: 71, elapsed: 0.5).paceState, .over)
        XCTAssertEqual(window(used: 70, elapsed: 0.2).paceState, .over)
    }

    func testRedPastFiftyOver() {
        XCTAssertEqual(window(used: 71, elapsed: 0.2).paceState, .wayOver)
        XCTAssertEqual(window(used: 100, elapsed: 0.1).paceState, .wayOver)
    }

    func testNothingUsedIsNotStarted() {
        // Claude: an unstarted session has no reset time. Codex: a reset 5h out.
        XCTAssertEqual(LimitWindow(title: "Session", percent: 0, resetsAt: nil, duration: 5 * 3600).paceState, .notStarted)
        XCTAssertEqual(window(used: 0, elapsed: 0).paceState, .notStarted)
        XCTAssertEqual(window(used: 1, elapsed: 0).paceState, .onPace)
    }

    func testUnknownPaceStaysNeutral() {
        let noReset = LimitWindow(title: "Session", percent: 90, resetsAt: nil, duration: 5 * 3600)
        XCTAssertEqual(noReset.paceState, .onPace)
    }
}
