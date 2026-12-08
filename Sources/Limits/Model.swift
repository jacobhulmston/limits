import AppKit
import SwiftUI

enum ProviderID: String, CaseIterable, Identifiable {
    case claude, codex, cursor, gemini

    var id: String { rawValue }

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .gemini: "Gemini"
        }
    }

    /// Logo mask shipped in the app's Resources (alpha only; tinted where drawn).
    var logo: NSImage {
        let image = NSImage(named: rawValue) ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil)!
        image.isTemplate = true
        return image
    }

    /// Brand tint for the dropdown; nil means use the text colour.
    var brandColor: Color? {
        switch self {
        case .claude: Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255)
        case .gemini: Color(red: 78 / 255, green: 134 / 255, blue: 248 / 255)
        default: nil
        }
    }
}

/// One rate-limit window, e.g. "Session · 5h" at 48%.
struct LimitWindow: Identifiable, Equatable {
    var id: String { title }
    let title: String
    let percent: Double          // 0–100, amount used
    let resetsAt: Date?
    /// Full length of the window, so we can tell how far through it we are.
    var duration: TimeInterval? = nil

    /// Pace: the share of the window that has elapsed (0–1). If usage is ahead of
    /// this, you're burning faster than the window allows. Nil when unknown.
    var elapsed: Double? {
        guard let resetsAt, let duration, duration > 0 else { return nil }
        let fraction = 1 - resetsAt.timeIntervalSinceNow / duration
        return (0...1).contains(fraction) ? fraction : nil
    }

    /// True when usage is running ahead of an even spread across the window.
    var isAheadOfPace: Bool {
        guard let elapsed else { return false }
        return percent / 100 > elapsed + 0.02
    }

    enum PaceState: Equatable { case notStarted, onPace, over, wayOver }

    /// How far usage has run ahead of an even spread, in percentage points. Up to 20
    /// points over is fine; orange from just over 20, red from just over 50. A window
    /// with nothing used yet (e.g. a 5h session you haven't started) is its own state.
    var paceState: PaceState {
        if percent < 0.5 { return .notStarted }
        guard let elapsed else { return .onPace }
        let over = percent - elapsed * 100
        if over > Self.wayOverPace { return .wayOver }
        if over > Self.overPace { return .over }
        return .onPace
    }

    static let overPace: Double = 20
    static let wayOverPace: Double = 50

    /// What's left, 0–100. The UI shows this rather than what's been used.
    var remaining: Double { max(0, min(100, 100 - percent)) }

    /// Where the remaining bar *should* be right now if usage were spread evenly (0–1).
    var paceRemaining: Double? { elapsed.map { 1 - $0 } }
}

/// Pay-as-you-go spend on top of the plan (Claude extra usage, Cursor on-demand).
struct Spend: Equatable {
    let used: Double
    let limit: Double
    let currency: String?
}

struct ProviderUsage: Equatable {
    var plan: String?
    var windows: [LimitWindow]
    var spend: Spend?
    /// One-off "reset my limit" credits the provider grants (Codex). Nil when not offered.
    var resetsAvailable: Int? = nil
    /// The individual credits, soonest-expiring first, when the provider lists them.
    var resetCredits: [ResetCredit] = []
    /// Learned: % of the weekly limit one full 5-hour session uses. Nil while learning.
    var sessionCost: Double? = nil
    /// True for accounts with a session + weekly pair (so "learning…" makes sense).
    var tracksSessionCost = false

    var sessionWindow: LimitWindow? { windows.first { $0.title == "Session" } }
    var weeklyWindow: LimitWindow? { windows.first { $0.title == "Weekly" } }

    /// Full sessions left before the weekly limit runs out, once the cost is known.
    var sessionsLeft: Double? {
        guard let sessionCost, let weekly = weeklyWindow else { return nil }
        return ResetPlanner.sessionsLeft(weeklyRemaining: weekly.remaining, sessionCost: sessionCost)
    }

    /// The window you'll hit first: what the menu bar shows.
    var tightest: Double { windows.map(\.percent).max() ?? 0 }
    var lowestRemaining: Double { windows.map(\.remaining).min() ?? 100 }
}

/// One unused limit reset (Codex grants these; each expires ~30 days after it's granted).
struct ResetCredit: Equatable, Identifiable {
    let id: String
    let title: String
    let expiresAt: Date?
}

/// Errors a provider surfaces to the UI, already phrased for people.
struct ProviderError: LocalizedError {
    let message: String
    /// True when the account simply isn't set up on this Mac, so the provider is hidden.
    var notConfigured = false
    var errorDescription: String? { message }

    static func notConfigured(_ message: String) -> ProviderError {
        ProviderError(message: message, notConfigured: true)
    }
}

protocol UsageProvider {
    var id: ProviderID { get }
    func fetch() async throws -> ProviderUsage
}

/// A provider's logo at a given size, tinted by the current foreground style.
struct ProviderLogo: View {
    let id: ProviderID
    var size: CGFloat = 12

    var body: some View {
        Image(nsImage: id.logo)
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }
}
