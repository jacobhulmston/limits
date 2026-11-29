import XCTest
@testable import Limits

final class PaceTests: XCTestCase {
    /// A 5h window that's `elapsed` of the way through, with `used`% gone.
    private func window(used: Double, elapsed: Double) -> LimitWindow {
        let duration: TimeInterval = 5 * 3600
        return LimitWindow(title: "Session", percent: used,
                           resetsAt: Date().addingTimeInterval(duration * (1 - elapsed)), duration: duration)
    }

    func testOnPaceWhenWithinRoundingOfAnEvenSpread() {
        XCTAssertEqual(window(used: 50, elapsed: 0.5).paceState, .onPace)
        XCTAssertEqual(window(used: 54, elapsed: 0.5).paceState, .onPace)
        XCTAssertEqual(window(used: 20, elapsed: 0.5).paceState, .onPace)
    }

    func testOrangeOnceFivePointsAhead() {
        XCTAssertEqual(window(used: 56, elapsed: 0.5).paceState, .over)
        XCTAssertEqual(window(used: 64, elapsed: 0.5).paceState, .over)
    }

    func testRedOnceFifteenPointsAhead() {
        XCTAssertEqual(window(used: 66, elapsed: 0.5).paceState, .wayOver)
        XCTAssertEqual(window(used: 100, elapsed: 0.2).paceState, .wayOver)
    }

    func testUnknownPaceStaysNeutral() {
        let noReset = LimitWindow(title: "Session", percent: 90, resetsAt: nil, duration: 5 * 3600)
        XCTAssertEqual(noReset.paceState, .onPace)
    }
}
