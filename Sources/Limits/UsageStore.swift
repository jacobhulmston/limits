import Foundation
import Observation

@MainActor
@Observable
final class UsageStore {
    struct Status {
        var usage: ProviderUsage?
        var error: String?
        var configured = true
    }

    private(set) var statuses: [ProviderID: Status] = [:]
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?

    private let providers: [any UsageProvider] = [ClaudeProvider(), CodexProvider(), CursorProvider(), GeminiProvider()]
    private let sessionCosts = SessionCostTracker()
    private let interval: TimeInterval = 5 * 60
    private var timer: Timer?
    private let demo: Bool

    /// Providers worth showing: signed in, or not yet checked.
    var visible: [ProviderID] {
        ProviderID.allCases.filter { statuses[$0]?.configured ?? true }
    }

    var hidden: [ProviderID] {
        ProviderID.allCases.filter { statuses[$0]?.configured == false }
    }

    init(demo: Bool = false) {
        self.demo = demo
        if demo {
            statuses = Self.demoData
            lastRefresh = Date().addingTimeInterval(-90)
            return
        }
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
    }

    /// Called when the dropdown opens: refresh unless we just did.
    func refreshIfStale() {
        guard let lastRefresh, Date().timeIntervalSince(lastRefresh) < 60 else {
            Task { await refresh() }
            return
        }
    }

    func refresh() async {
        guard !isRefreshing, !demo else { return }
        isRefreshing = true
        defer { isRefreshing = false; lastRefresh = Date() }

        await withTaskGroup(of: (ProviderID, Result<ProviderUsage, Error>).self) { group in
            for provider in providers {
                group.addTask {
                    do { return (provider.id, .success(try await provider.fetch())) }
                    catch { return (provider.id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                var status = statuses[id] ?? Status()
                switch result {
                case .success(var usage):
                    usage.tracksSessionCost = SessionCostTracker.sample(from: usage, at: Date()) != nil
                    usage.sessionCost = sessionCosts.record(id, usage: usage)
                    status = Status(usage: usage, error: nil, configured: true)
                case .failure(let error as ProviderError) where error.notConfigured:
                    status = Status(usage: nil, error: error.message, configured: false)
                case .failure(let error):
                    // Keep the last good numbers on screen; just flag that they're stale.
                    status.error = (error as? ProviderError)?.message ?? Self.describe(error)
                    status.configured = true
                }
                statuses[id] = status
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        if (error as? URLError)?.code == .notConnectedToInternet { return "Offline" }
        return error.localizedDescription
    }

    // Matches the shape of real responses; used with `--demo` for design checks.
    private static var demoData: [ProviderID: Status] {
        let now = Date()
        return [
            .claude: Status(usage: ProviderUsage(plan: "Max", windows: [
                LimitWindow(title: "Session", percent: 48, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60), duration: 5 * 3600),
                LimitWindow(title: "Weekly", percent: 91, resetsAt: now.addingTimeInterval(4 * 86_400), duration: 7 * 86_400),
                LimitWindow(title: "Weekly · Sonnet", percent: 12, resetsAt: now.addingTimeInterval(4 * 86_400), duration: 7 * 86_400),
            ], spend: Spend(used: 0, limit: 50, currency: "GBP"), sessionCost: 12, tracksSessionCost: true)),
            .codex: Status(usage: ProviderUsage(plan: "Pro", windows: [
                LimitWindow(title: "Session", percent: 0, resetsAt: now.addingTimeInterval(4 * 3600), duration: 5 * 3600),
                LimitWindow(title: "Weekly", percent: 45, resetsAt: now.addingTimeInterval(2 * 86_400 + 3600), duration: 7 * 86_400),
            ], resetsAvailable: 3, resetCredits: [
                ResetCredit(id: "a", title: "Full reset (Weekly + 5 hr)", expiresAt: now.addingTimeInterval(20 * 3600)),
                ResetCredit(id: "b", title: "Full reset (Weekly + 5 hr)", expiresAt: now.addingTimeInterval(2 * 86_400 + 3600)),
                ResetCredit(id: "c", title: "Full reset (Weekly + 5 hr)", expiresAt: now.addingTimeInterval(13 * 86_400)),
            ], sessionCost: 15, tracksSessionCost: true)),
            .cursor: Status(usage: ProviderUsage(plan: "Pro", windows: [
                LimitWindow(title: "Auto", percent: 73, resetsAt: now.addingTimeInterval(11 * 86_400), duration: 30 * 86_400),
                LimitWindow(title: "API models", percent: 6, resetsAt: now.addingTimeInterval(11 * 86_400), duration: 30 * 86_400),
            ]), error: "Sign-in expired. Open Cursor to refresh it."),
            .gemini: Status(usage: ProviderUsage(plan: "Free", windows: [
                LimitWindow(title: "Weekly", percent: 35, resetsAt: now.addingTimeInterval(5 * 86_400), duration: 7 * 86_400),
            ])),
        ]
    }
}
