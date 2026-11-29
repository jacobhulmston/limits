import SwiftUI

/// What sits in the menu bar: per account, a glyph, two bars (first window over
/// second, e.g. session over weekly) each showing what's left with a pace tick, and the lowest remaining percentage.
///
/// Rendered to an image (MenuBarExtra labels can't host custom drawing) and kept to a
/// single ink colour so it reads like every other menu bar item. Ink follows the menu
/// bar's light/dark appearance.
struct MenuBarLabel: View {
    let store: UsageStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // Read the store HERE, not inside the renderer: Observation only tracks reads
        // made during body, and without them the label never redraws after a fetch.
        let items = store.visible.map { id in
            Strip.Item(id: id, usage: store.statuses[id]?.usage, failed: store.statuses[id]?.error != nil)
        }
        let loaded = !store.statuses.isEmpty
        Image(nsImage: render(items: loaded ? items : []))
    }

    @MainActor
    private func render(items: [Strip.Item]) -> NSImage {
        let ink: Color = scheme == .dark ? .white : .black
        let renderer = ImageRenderer(content: Strip(items: items, ink: ink))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        return renderer.nsImage ?? NSImage()
    }
}

private struct Strip: View {
    struct Item: Identifiable {
        let id: ProviderID
        let usage: ProviderUsage?
        let failed: Bool
    }

    let items: [Item]
    let ink: Color

    var body: some View {
        HStack(spacing: 7) {
            if items.isEmpty {
                // Before the first fetch lands, or with no accounts signed in.
                Image(systemName: "gauge.with.dots.needle.33percent")
                    .font(.system(size: 13, weight: .medium))
            } else {
                ForEach(items) { item in
                    Segment(id: item.id, usage: item.usage, failed: item.failed, ink: ink)
                }
            }
        }
        .foregroundStyle(ink)
        .frame(height: 22)
        .padding(.horizontal, 1)
    }
}

private struct Segment: View {
    let id: ProviderID
    let usage: ProviderUsage?
    let failed: Bool
    let ink: Color

    private let barWidth: CGFloat = 32
    private let barHeight: CGFloat = 5

    var body: some View {
        HStack(spacing: 4) {
            ProviderLogo(id: id, size: 13)

            VStack(spacing: 3) {
                bar(usage?.windows.first)
                bar(usage?.windows.dropFirst().first)
            }

            Text(usage.map { "\(Int($0.lowestRemaining.rounded()))%" } ?? "–")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
        }
        // Stale numbers fade back rather than disappearing.
        .opacity(failed ? 0.5 : 1)
    }

    private func bar(_ window: LimitWindow?) -> some View {
        let p = min(1, (window?.remaining ?? 0) / 100)
        return ZStack(alignment: .leading) {
            Capsule().fill(ink.opacity(0.25))
            Capsule().fill(ink)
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
