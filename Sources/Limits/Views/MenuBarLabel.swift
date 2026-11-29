import SwiftUI

/// What sits in the menu bar: per account, a glyph, two bars (first window over
/// second, e.g. session over weekly) each showing what's left with a pace tick, and the lowest remaining percentage.
///
/// Rendered to an image (MenuBarExtra labels can't host custom drawing) and kept to a
/// single ink colour so it reads like every other menu bar item, except a bar turns
/// white until a window is started, green while a 5h session is on pace, orange when you're running ahead of pace and red when well ahead (over 20 / 50 points). Ink and
/// warning colours follow the menu bar's light/dark appearance.
struct MenuBarLabel: View {
    let store: UsageStore
    @Environment(\.colorScheme) private var scheme
    static let showPercentKey = "showPercentInMenuBar"
    @AppStorage(showPercentKey) private var showPercent = true

    var body: some View {
        // Read the store HERE, not inside the renderer: Observation only tracks reads
        // made during body, and without them the label never redraws after a fetch.
        let items = store.visible.map { id in
            Strip.Item(id: id, usage: store.statuses[id]?.usage, failed: store.statuses[id]?.error != nil)
        }
        let loaded = !store.statuses.isEmpty
        Image(nsImage: render(items: loaded ? items : [], showPercent: showPercent))
    }

    @MainActor
    private func render(items: [Strip.Item], showPercent: Bool) -> NSImage {
        let renderer = ImageRenderer(content: Strip(items: items, palette: .init(scheme), showPercent: showPercent))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        return renderer.nsImage ?? NSImage()
    }
}

/// Fixed colours: ImageRenderer doesn't resolve dynamic system colours against the
/// menu bar, so pick the light or dark variant of Apple's orange and red by hand.
private struct Palette {
    let ink: Color
    let onPace: Color
    let over: Color
    let wayOver: Color

    init(_ scheme: ColorScheme) {
        if scheme == .dark {
            ink = .white
            onPace = Color(red: 0.19, green: 0.82, blue: 0.35)  // systemGreen, dark
            over = Color(red: 1, green: 0.62, blue: 0.04)      // systemOrange, dark
            wayOver = Color(red: 1, green: 0.27, blue: 0.23)   // systemRed, dark
        } else {
            ink = .black
            onPace = Color(red: 0.14, green: 0.66, blue: 0.27)
            over = Color(red: 0.96, green: 0.52, blue: 0)
            wayOver = Color(red: 0.9, green: 0.16, blue: 0.13)
        }
    }

    /// Green only marks a running 5h session. Weekly and monthly windows are nearly
    /// always running, so they stay plain until they need a warning.
    func fill(_ window: LimitWindow) -> Color {
        switch window.paceState {
        case .notStarted: ink
        case .onPace: window.title == "Session" ? onPace : ink
        case .over: over
        case .wayOver: wayOver
        }
    }
}

private struct Strip: View {
    struct Item: Identifiable {
        let id: ProviderID
        let usage: ProviderUsage?
        let failed: Bool
    }

    let items: [Item]
    let palette: Palette
    let showPercent: Bool

    var body: some View {
        HStack(spacing: 7) {
            if items.isEmpty {
                // Before the first fetch lands, or with no accounts signed in.
                Image(systemName: "gauge.with.dots.needle.33percent")
                    .font(.system(size: 13, weight: .medium))
            } else {
                ForEach(items) { item in
                    Segment(id: item.id, usage: item.usage, failed: item.failed, palette: palette, showPercent: showPercent)
                }
            }
        }
        .foregroundStyle(palette.ink)
        .frame(height: 22)
        .padding(.horizontal, 1)
    }
}

private struct Segment: View {
    let id: ProviderID
    let usage: ProviderUsage?
    let failed: Bool
    let palette: Palette
    let showPercent: Bool
    private var ink: Color { palette.ink }

    private let barWidth: CGFloat = 32
    private let barHeight: CGFloat = 5

    var body: some View {
        HStack(spacing: 4) {
            ProviderLogo(id: id, size: 13)

            VStack(spacing: 3) {
                bar(usage?.windows.first)
                bar(usage?.windows.dropFirst().first)
            }

            if showPercent {
                Text(usage.map { "\(Int($0.lowestRemaining.rounded()))%" } ?? "–")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
            }
        }
        // Stale numbers fade back rather than disappearing.
        .opacity(failed ? 0.5 : 1)
    }

    private func bar(_ window: LimitWindow?) -> some View {
        let p = min(1, (window?.remaining ?? 0) / 100)
        let fill = window.map(palette.fill) ?? ink
        return ZStack(alignment: .leading) {
            Capsule().fill(fill.opacity(0.25))
            Capsule().fill(fill)
                .frame(width: p > 0 ? max(barHeight, barWidth * p) : 0)
            if let pace = window?.paceRemaining {
                // Pace tick: a full-height line with a clear gap either side, so it
                // reads on the fill and on the track without needing colour.
                let x = min(barWidth - 1, max(1, barWidth * pace))
                Rectangle()
                    .frame(width: 3.5)
                    .offset(x: x - 1.75)
                    .blendMode(.destinationOut)
                Rectangle()
                    .fill(ink)
                    .frame(width: 1.5)
                    .offset(x: x - 0.75)
            }
        }
        .frame(width: barWidth, height: barHeight)
        .compositingGroup()
        .opacity(window == nil ? 0.4 : 1)
    }
}
