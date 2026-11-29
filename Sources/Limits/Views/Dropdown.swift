import ServiceManagement
import SwiftUI

struct Dropdown: View {
    let store: UsageStore

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

            Divider().padding(.horizontal, 12)

            VStack(spacing: 0) {
                ForEach(Array(store.visible.enumerated()), id: \.element) { index, id in
                    if index > 0 { Divider().padding(.horizontal, 16) }
                    ProviderSection(id: id, status: store.statuses[id])
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
            }

            if !store.hidden.isEmpty {
                notSignedIn
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }

            Divider().padding(.horizontal, 12)

            footer
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
        .frame(width: 300)
        .glassPanel()
        .onAppear { store.refreshIfStale() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Limits")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                Text(updatedText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
            IconButton(symbol: "arrow.clockwise", help: "Refresh now", spinning: store.isRefreshing) {
                Task { await store.refresh() }
            }
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
        }
    }

    private var updatedText: String {
        if store.isRefreshing { return "Updating…" }
        guard let last = store.lastRefresh else { return "" }
        let seconds = Date().timeIntervalSince(last)
        if seconds < 60 { return "Updated just now" }
        return "Updated \(Int(seconds / 60))m ago"
    }

    private var notSignedIn: some View {
        HStack(spacing: 6) {
            Text("Not signed in:")
            Text(store.hidden.map(\.name).formatted(.list(type: .and)))
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .foregroundStyle(.tertiary)
    }

    private var footer: some View {
        HStack(alignment: .bottom) {
            // A grid so both switches line up, whatever their labels' widths.
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow { LaunchAtLoginToggle.label; LaunchAtLoginToggle() }
                GridRow { ShowPercentToggle.label; ShowPercentToggle() }
            }
            .padding(.leading, 6)
            Spacer()
            TextButton(title: "Quit", shortcut: "q") { NSApp.terminate(nil) }
        }
    }
}

// MARK: - Provider section

private struct ProviderSection: View {
    let id: ProviderID
    let status: UsageStore.Status?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                ProviderLogo(id: id, size: 15)
                    .foregroundStyle(id.brandColor.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
                Text(id.name)
                    .font(.system(size: 13, weight: .semibold))
                if let plan = status?.usage?.plan {
                    Text(plan)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(.quaternary.opacity(0.6), in: Capsule())
                }
                Spacer(minLength: 0)
            }

            if let usage = status?.usage {
                ForEach(usage.windows) { WindowRow(window: $0) }
                if usage.tracksSessionCost { SessionsLeftRow(usage: usage) }
                if let spend = usage.spend { SpendRow(spend: spend) }
                if let resets = usage.resetsAvailable { ResetsRow(count: resets, usage: usage) }
            } else if status?.error == nil {
                // First load: hold the space of two rows so the panel doesn't jump.
                ForEach(0..<2, id: \.self) { _ in WindowRow.placeholder }
            }

            if let error = status?.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct WindowRow: View {
    let window: LimitWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer(minLength: 8)
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    if let reset = Self.resetText(window.resetsAt) {
                        Text(reset)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                LeftText(value: "\(Int(window.remaining.rounded()))%", color: Meter.textColor(window.remaining))
                    .frame(minWidth: 58, alignment: .trailing)
                    .frame(minWidth: 34, alignment: .trailing)
            }
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                Meter(remaining: window.remaining, pace: window.paceRemaining)
            }
        }
    }

    static var placeholder: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Session").font(.system(size: 12)).redacted(reason: .placeholder)
            Meter(remaining: 0)
        }
    }

    static func resetText(_ date: Date?) -> String? {
        guard let date else { return nil }
        let seconds = date.timeIntervalSinceNow
        if seconds < 60 { return "resets now" }
        if seconds < 3600 { return "resets in \(Int(seconds / 60))m" }
        if seconds < 86_400 {
            let h = Int(seconds / 3600), m = Int(seconds.truncatingRemainder(dividingBy: 3600) / 60)
            return m == 0 ? "resets in \(h)h" : "resets in \(h)h \(m)m"
        }
        if seconds < 6 * 86_400 {
            return "resets " + date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        return "resets " + date.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// Codex grants a few one-off limit resets ("Reset usage" in Codex when you run out).
/// Each expires about 30 days after it's granted, so list them soonest first.
private struct ResetsRow: View {
    let count: Int
    let usage: ProviderUsage
    private var credits: [ResetCredit] { usage.resetCredits }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Limit resets").font(.system(size: 12))
                Spacer(minLength: 8)
                LeftText(value: "\(count)", color: count > 0 ? .primary : .secondary, suffix: "available")
            }
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                VStack(alignment: .leading, spacing: 3) {
                    if let advice {
                        AdviceText(advice: advice)
                            .padding(.bottom, 3)
                    }
                    ForEach(credits) { credit in
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                            Text(credit.title)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text(Self.expiryText(credit.expiresAt))
                                .foregroundStyle(Self.isSoon(credit.expiresAt) ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .font(.system(size: 11))
                    }
                }
            }
        }
        .help("One-off resets you can use in Codex when you run out of messages")
    }

    /// Should the soonest-expiring reset be saved, or spent before it lapses?
    private var advice: ResetPlanner.Advice? {
        guard let sessionsLeft = usage.sessionsLeft, let next = credits.first else { return nil }
        return ResetPlanner.advice(sessionsLeft: sessionsLeft, expiresAt: next.expiresAt,
                                   sessionResetsAt: usage.sessionWindow?.resetsAt)
    }

    static func isSoon(_ date: Date?) -> Bool {
        guard let date else { return false }
        return date.timeIntervalSinceNow < 48 * 3600
    }

    static func expiryText(_ date: Date?) -> String {
        guard let date else { return "no expiry" }
        let seconds = date.timeIntervalSinceNow
        if seconds <= 0 { return "expired" }
        if seconds < 3600 { return "expires in \(max(1, Int(seconds / 60)))m" }
        if seconds < 86_400 { return "expires in \(Int(seconds / 3600))h" }
        if seconds < 6 * 86_400 {
            return "expires " + date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        return "expires " + date.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// How many maxed-out 5-hour sessions the rest of the week is worth, learned from usage.
private struct SessionsLeftRow: View {
    let usage: ProviderUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text("Week lasts").font(.system(size: 12))
                Spacer(minLength: 8)
                if let left = usage.sessionsLeft {
                    LeftText(value: (left < 1 ? "" : "~") + ResetPlanner.format(left), color: .primary,
                             suffix: left >= 0.5 && left < 1.5 ? "full session" : "full sessions")
                } else {
                    Text("learning…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Text(caption)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help("Learned from how your weekly usage rises as your 5-hour session fills up")
    }

    private var caption: String {
        if let cost = usage.sessionCost {
            return "One full 5h session ≈ \(Int(cost.rounded()))% of your week"
        }
        return "Learns from your usage as your session fills up"
    }
}

/// The verdict on the next reset, phrased as what to do.
private struct AdviceText: View {
    let advice: ResetPlanner.Advice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var icon: String {
        switch advice {
        case .save: "hand.raised"
        case .useBeforeExpiry: "clock.badge.exclamationmark"
        }
    }

    private var text: String {
        switch advice {
        case .save(let left):
            "Save the next reset: your week runs out after ~\(ResetPlanner.format(left)) full sessions, before it expires."
        case .useBeforeExpiry:
            "Next reset expires before your week would run out. Use it the next time your 5h limit stops you."
        }
    }
}

private struct SpendRow: View {
    let spend: Spend

    var body: some View {
        let left = max(0, spend.limit - spend.used)
        let remaining = spend.limit > 0 ? left / spend.limit * 100 : 0
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text("Extra usage").font(.system(size: 12))
                Spacer(minLength: 8)
                LeftText(value: "\(format(left)) of \(format(spend.limit))", color: Meter.textColor(remaining))
            }
            Meter(remaining: remaining)
        }
    }

    private func format(_ value: Double) -> String {
        if let code = spend.currency {
            return value.formatted(.currency(code: code).presentation(.narrow).precision(.fractionLength(value.rounded() == value ? 0 : 2)))
        }
        return value.formatted(.number.precision(.fractionLength(2)))
    }
}

// MARK: - Shared bits

/// A remaining-allowance bar: full at the start of a window, draining towards empty.
struct Meter: View {
    /// What's left, 0–100.
    let remaining: Double
    /// Pace marker (0–1): how much *should* be left right now if usage were even.
    var pace: Double? = nil

    static func color(_ remaining: Double) -> Color {
        switch remaining {
        case ...10: .red
        case ...25: .orange
        default: .green
        }
    }

    /// Numbers stay neutral until they matter; green text is unreadable on light vibrancy.
    static func textColor(_ remaining: Double) -> Color {
        remaining <= 25 ? color(remaining) : .primary
    }

    private var behindPace: Bool {
        guard let pace else { return false }
        return remaining / 100 < pace - 0.02
    }

    var body: some View {
        Capsule()
            .fill(.primary.opacity(0.09))
            .frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule()
                        .fill(Self.color(remaining).gradient)
                        .frame(width: remaining > 0 ? max(4, geo.size.width * min(1, remaining / 100)) : 0)
                }
            }
            .overlay {
                if let pace {
                    // Where the bar would be if usage were spread evenly across the window.
                    // Red when you've dropped below it. The halo keeps it legible on any fill.
                    GeometryReader { geo in
                        PaceTick(ahead: behindPace, ink: .primary.opacity(0.85), halo: Color(nsColor: .windowBackgroundColor),
                                 width: 2, height: 10)
                            .position(x: min(geo.size.width - 1, max(1, geo.size.width * pace)), y: geo.size.height / 2)
                    }
                }
            }
            .animation(.smooth(duration: 0.5), value: remaining)
            .help(pace.map { "Pace: about \(Int(($0 * 100).rounded()))% should be left by now" } ?? "")
    }
}

/// "42% left": the number carries the weight, the suffix stays quiet.
private struct LeftText: View {
    let value: String
    let color: Color
    var suffix = "left"

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(color)
            Text(suffix)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .fixedSize()
    }
}

struct PaceTick: View {
    let ahead: Bool
    let ink: Color
    let halo: Color
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: width / 2)
            .fill(ahead ? Color.red : ink)
            .frame(width: width, height: height)
            .padding(1)
            .background(halo, in: RoundedRectangle(cornerRadius: width / 2 + 1))
    }
}

private struct IconButton: View {
    let symbol: String
    let help: String
    var spinning = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(spinning ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default, value: spinning)
                .frame(width: 22, height: 22)
                .background(.primary.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hovering = $0 }
        .help(help)
        .keyboardShortcut("r")
        .focusEffectDisabled()
    }
}

private struct TextButton: View {
    let title: String
    var shortcut: KeyEquivalent?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.primary.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .modifier(OptionalShortcut(key: shortcut))
        .focusEffectDisabled()
    }
}

private struct OptionalShortcut: ViewModifier {
    let key: KeyEquivalent?
    func body(content: Content) -> some View {
        if let key { content.keyboardShortcut(key) } else { content }
    }
}

/// Hides the % after each account's bars, for a narrower menu bar item.
private struct ShowPercentToggle: View {
    @AppStorage(MenuBarLabel.showPercentKey) private var showPercent = true

    var body: some View {
        Toggle("Show % in menu bar", isOn: $showPercent)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .focusEffectDisabled()
    }

    static var label: some View { Text("Show % in menu bar").font(.system(size: 12)) }
}

private struct LaunchAtLoginToggle: View {
    @State private var enabled = SMAppService.mainApp.status == .enabled

    static var label: some View { Text("Open at login").font(.system(size: 12)) }

    var body: some View {
        Toggle("Open at login", isOn: $enabled)
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.mini)
        .focusEffectDisabled()
        .onChange(of: enabled) { _, on in
            do {
                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                enabled = SMAppService.mainApp.status == .enabled
            }
        }
    }
}
