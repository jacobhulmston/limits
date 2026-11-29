import XCTest
@testable import Limits

final class SessionCostTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var sessionReset: Date { t0.addingTimeInterval(4 * 3600) }
    private var weeklyReset: Date { t0.addingTimeInterval(3 * 86_400) }

    private func usage(session: Double, weekly: Double, sessionReset: Date? = nil, weeklyReset: Date? = nil) -> ProviderUsage {
        ProviderUsage(plan: nil, windows: [
            LimitWindow(title: "Session", percent: session, resetsAt: sessionReset ?? self.sessionReset, duration: 5 * 3600),
            LimitWindow(title: "Weekly", percent: weekly, resetsAt: weeklyReset ?? self.weeklyReset, duration: 7 * 86_400),
        ], spend: nil)
    }

    private func freshTracker() -> SessionCostTracker {
        let defaults = UserDefaults(suiteName: "LimitsTests-\(UUID().uuidString)")!
        return SessionCostTracker(defaults: defaults)
    }

    func testLearnsRatioFromReadingsInTheSameWindows() {
        let tracker = freshTracker()
        // Claude readings from 29 Nov: session 67→97 while weekly 11→15.
        let readings: [(Double, Double)] = [(67, 11), (77, 12), (88, 13), (94, 14), (97, 15)]
        var estimate: Double?
        for (i, r) in readings.enumerated() {
            estimate = tracker.record(.claude, usage: usage(session: r.0, weekly: r.1), now: t0.addingTimeInterval(Double(i) * 600))
        }
        XCTAssertEqual(estimate!, 4.0 / 30.0 * 100, accuracy: 0.001)   // ≈ 13.3% of the week per session
    }

    func testNeedsEnoughMovementBeforeEstimating() {
        let tracker = freshTracker()
        tracker.record(.codex, usage: usage(session: 10, weekly: 50), now: t0)
        XCTAssertNil(tracker.record(.codex, usage: usage(session: 20, weekly: 51), now: t0.addingTimeInterval(300)))
    }

    func testNewSessionCountsFromZeroWhenOldOneWasMaxedOut() {
        // This morning's Codex: locked at 100% session / 55% weekly, then a new session
        // reaches 23% while weekly reaches 59%. One full session ≈ 4/23 of the week.
        let tracker = freshTracker()
        tracker.record(.codex, usage: usage(session: 100, weekly: 55), now: t0)
        let next = sessionReset.addingTimeInterval(5 * 3600)
        let e = tracker.record(.codex, usage: usage(session: 23, weekly: 59, sessionReset: next), now: t0.addingTimeInterval(3 * 3600))
        XCTAssertEqual(e!, 4.0 / 23.0 * 100, accuracy: 0.001)
    }

    func testNewSessionCountsWhenOldOneHadAlreadyEnded() {
        let tracker = freshTracker()
        // Last reading taken after the old session's reset time: nothing more could be used in it.
        tracker.record(.codex, usage: usage(session: 40, weekly: 30), now: sessionReset.addingTimeInterval(60))
        let next = sessionReset.addingTimeInterval(6 * 3600)
        let e = tracker.record(.codex, usage: usage(session: 25, weekly: 34, sessionReset: next), now: sessionReset.addingTimeInterval(2 * 3600))
        XCTAssertEqual(e!, 4.0 / 25.0 * 100, accuracy: 0.001)
    }

    func testNewSessionIgnoredWhenUsageMayHaveGoneUnseen() {
        let tracker = freshTracker()
        // Old session half-used, then a long gap: some weekly rise may belong to the old session.
        tracker.record(.codex, usage: usage(session: 50, weekly: 30), now: t0)
        let next = sessionReset.addingTimeInterval(5 * 3600)
        XCTAssertNil(tracker.record(.codex, usage: usage(session: 25, weekly: 36, sessionReset: next), now: t0.addingTimeInterval(3 * 3600)))
    }

    func testNewWeekIsNeverCounted() {
        let tracker = freshTracker()
        tracker.record(.codex, usage: usage(session: 100, weekly: 90), now: t0)
        let next = sessionReset.addingTimeInterval(5 * 3600)
        let nextWeek = weeklyReset.addingTimeInterval(7 * 86_400)
        XCTAssertNil(tracker.record(.codex, usage: usage(session: 30, weekly: 4, sessionReset: next, weeklyReset: nextWeek), now: t0.addingTimeInterval(3600)))
    }

    func testPersistsBetweenLaunches() {
        let defaults = UserDefaults(suiteName: "LimitsTests-\(UUID().uuidString)")!
        let a = SessionCostTracker(defaults: defaults)
        a.record(.codex, usage: usage(session: 0, weekly: 10), now: t0)
        a.record(.codex, usage: usage(session: 50, weekly: 20), now: t0.addingTimeInterval(600))
        XCTAssertEqual(SessionCostTracker(defaults: defaults).estimate(.codex)!, 20, accuracy: 0.001)
    }

    func testSkipsAccountsWithoutSessionAndWeekly() {
        let tracker = freshTracker()
        let cursor = ProviderUsage(plan: nil, windows: [LimitWindow(title: "Auto", percent: 30, resetsAt: nil)], spend: nil)
        XCTAssertNil(tracker.record(.cursor, usage: cursor, now: t0))
    }

    func testSessionsLeft() {
        XCTAssertEqual(ResetPlanner.sessionsLeft(weeklyRemaining: 45, sessionCost: 15), 3, accuracy: 0.0001)
    }

    func testWindowsBeforeDeadlineCountsCurrentAndFollowingWindows() {
        // Current window ends in 2h; deadline in 31h → current + 5 full windows (2h + 25h = 27h ≤ 31h).
        let now = t0
        let w = ResetPlanner.windowsBefore(now.addingTimeInterval(31 * 3600), sessionResetsAt: now.addingTimeInterval(2 * 3600), now: now)
        XCTAssertEqual(w, 6)
        XCTAssertEqual(ResetPlanner.windowsBefore(now.addingTimeInterval(-60), sessionResetsAt: nil, now: now), 0)
    }

    func testAdvice() {
        let now = t0
        let expiry = now.addingTimeInterval(31 * 3600)          // ~6 windows
        let reset = now.addingTimeInterval(2 * 3600)
        XCTAssertEqual(ResetPlanner.advice(sessionsLeft: 3, expiresAt: expiry, sessionResetsAt: reset, now: now), .save(sessionsLeft: 3))
        XCTAssertEqual(ResetPlanner.advice(sessionsLeft: 9, expiresAt: expiry, sessionResetsAt: reset, now: now), .useBeforeExpiry(windows: 6))
    }

    func testFormat() {
        XCTAssertEqual(ResetPlanner.format(0.4), "less than 1")
        XCTAssertEqual(ResetPlanner.format(2.7), "2½")
        XCTAssertEqual(ResetPlanner.format(3.1), "3")
        XCTAssertEqual(ResetPlanner.format(12.4), "12")
    }
}
