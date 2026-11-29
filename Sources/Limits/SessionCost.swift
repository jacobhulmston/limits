import Foundation

/// Learns how much of the weekly limit one full 5-hour session costs, from real readings.
///
/// Every refresh records (session used, weekly used). Between two readings in the *same*
/// session and weekly window, both numbers can only go up, and the weekly rise is the
/// share of the week that session usage cost. Summed over many readings:
///
///     weekly % per full session = Σ Δweekly / Σ Δsession × 100
///
/// The APIs report whole percentages, so single readings are noisy; summing smooths that
/// out. Old data is halved once enough has built up, so a plan change is picked up.
final class SessionCostTracker {
    struct Sample: Codable, Equatable {
        var session: Double
        var weekly: Double
        var sessionReset: Date?
        var weeklyReset: Date?
        var at: Date
    }

    struct Record: Codable, Equatable {
        var last: Sample?
        var sessionPoints: Double = 0   // Σ Δsession
        var weeklyPoints: Double = 0    // Σ Δweekly
    }

    /// Session points needed before the estimate is shown (about a fifth of a session).
    static let minSessionPoints: Double = 20
    private static let decayAbove: Double = 400
    private static let key = "sessionCost.v1"

    private var records: [String: Record]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([String: Record].self, from: data) {
            records = saved
        } else {
            records = [:]
        }
    }

    /// Records a reading and returns the current estimate (weekly % per full session), if any.
    @discardableResult
    func record(_ id: ProviderID, usage: ProviderUsage, now: Date = Date()) -> Double? {
        guard let sample = Self.sample(from: usage, at: now) else { return nil }
        var record = records[id.rawValue] ?? Record()
        if let last = record.last, let (ds, dw) = Self.delta(from: last, to: sample) {
            if ds >= 0, dw >= 0 {
                record.sessionPoints += ds
                record.weeklyPoints += dw
                if record.sessionPoints > Self.decayAbove {
                    record.sessionPoints /= 2
                    record.weeklyPoints /= 2
                }
            }
        }
        record.last = sample
        records[id.rawValue] = record
        save()
        return Self.estimate(record)
    }

    func estimate(_ id: ProviderID) -> Double? {
        records[id.rawValue].flatMap(Self.estimate)
    }

    static func estimate(_ record: Record) -> Double? {
        guard record.sessionPoints >= minSessionPoints, record.weeklyPoints >= 1 else { return nil }
        return record.weeklyPoints / record.sessionPoints * 100
    }

    /// Only accounts with a 5-hour session and a weekly window (Claude, Codex) apply.
    static func sample(from usage: ProviderUsage, at now: Date) -> Sample? {
        guard let session = usage.windows.first(where: { $0.title == "Session" }),
              let weekly = usage.windows.first(where: { $0.title == "Weekly" }) else { return nil }
        return Sample(session: session.percent, weekly: weekly.percent,
                      sessionReset: session.resetsAt, weeklyReset: weekly.resetsAt, at: now)
    }

    /// How much session and weekly usage happened between two readings, when that can be
    /// known cleanly. Nil when it can't (a new week, or a gap where usage went unseen).
    ///
    /// - Same session: the plain difference.
    /// - New session, same week: the new session started from 0%, so all of its usage
    ///   counts, against the weekly rise since the last reading. That's only clean if no
    ///   usage could have slipped into the end of the old session unseen: the old session
    ///   was maxed out (locked), had already ended when we last looked, or we looked
    ///   moments before it ended.
    static func delta(from last: Sample, to sample: Sample) -> (session: Double, weekly: Double)? {
        guard close(last.weeklyReset, sample.weeklyReset) else { return nil }
        let gap = sample.at.timeIntervalSince(last.at)
        if close(last.sessionReset, sample.sessionReset) {
            guard gap < 6 * 3600 else { return nil }
            return (sample.session - last.session, sample.weekly - last.weekly)
        }
        let oldSessionDone = last.session >= 99
            || (last.sessionReset.map { last.at >= $0 } ?? false)
            || gap <= 15 * 60
        guard oldSessionDone else { return nil }
        return (sample.session, sample.weekly - last.weekly)
    }

    private static func close(_ x: Date?, _ y: Date?) -> Bool {
        guard let x, let y else { return false }
        return abs(x.timeIntervalSince(y)) < 600
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: Self.key) }
    }
}

/// Turns a session cost into "how many full sessions are left" and reset advice.
enum ResetPlanner {
    static let sessionLength: TimeInterval = 5 * 3600

    /// Full (100%) sessions it would take to use up what's left of the week.
    static func sessionsLeft(weeklyRemaining: Double, sessionCost: Double) -> Double {
        guard sessionCost > 0 else { return .infinity }
        return max(0, weeklyRemaining) / sessionCost
    }

    /// The most 5-hour windows you could use before `deadline`, back to back: the current
    /// one (if it's still running) plus every full window that fits after it.
    static func windowsBefore(_ deadline: Date, sessionResetsAt: Date?, now: Date = Date()) -> Int {
        guard deadline > now else { return 0 }
        let currentEnds = sessionResetsAt.flatMap { $0 > now ? $0 : nil }
        let start = currentEnds ?? now
        let after = max(0, Int(deadline.timeIntervalSince(start) / sessionLength))
        return (currentEnds == nil ? 0 : 1) + after
    }

    enum Advice: Equatable {
        /// You'll use up the week before this reset expires: save it until then.
        case save(sessionsLeft: Double)
        /// It expires before you could use up the week: spend it the next time
        /// the 5-hour limit stops you, rather than letting it lapse.
        case useBeforeExpiry(windows: Int)
    }

    static func advice(sessionsLeft: Double, expiresAt: Date?, sessionResetsAt: Date?, now: Date = Date()) -> Advice? {
        guard let expiresAt, sessionsLeft.isFinite else { return nil }
        let windows = windowsBefore(expiresAt, sessionResetsAt: sessionResetsAt, now: now)
        return sessionsLeft <= Double(windows) ? .save(sessionsLeft: sessionsLeft) : .useBeforeExpiry(windows: windows)
    }

    /// "less than 1", "1", "2½", "12".
    static func format(_ sessions: Double) -> String {
        if sessions < 1 { return "less than 1" }
        if sessions >= 10 { return "\(Int(sessions.rounded()))" }
        let halves = (sessions * 2).rounded() / 2
        let whole = Int(halves)
        return halves - Double(whole) >= 0.5 ? "\(whole)½" : "\(whole)"
    }
}
