import AppKit
import SwiftUI

/// Gives the dropdown the same Liquid Glass surface as native menus (macOS 26+).
///
/// MenuBarExtra puts its own frosted plate (a backdrop layer plus a tint layer, a few
/// points larger than the content) behind the SwiftUI view. Drawing glass on top of it
/// leaves a second edge around the panel, so we hide that plate, clear the window, and
/// let SwiftUI draw the glass on its own.
struct GlassPanel: ViewModifier {
    static let cornerRadius: CGFloat = 16

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .background(RemoveSystemBackground())
        } else {
            content
        }
    }
}

extension View {
    func glassPanel() -> some View { modifier(GlassPanel()) }
}

/// Sits directly behind our content, so every sibling view drawn *before* it in the
/// hosting view is MenuBarExtra's own background. Hides those and clears the window.
private struct RemoveSystemBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.contentView?.superview?.layer?.backgroundColor = .clear
            // The plate is added on first layout, so look again once the panel is up.
            DispatchQueue.main.async { [weak self, weak window] in
                self?.hideSystemBackground()
                self?.alignTop()
                window?.invalidateShadow()
            }
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didMoveNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name, object: window)
            }
        }

        @objc private func windowChanged() { alignTop() }

        /// The window is placed so the plate sits flush under the menu bar, with our content
        /// a few points lower. Native menus leave a 3pt gap under the menu bar, so lift the
        /// window until the glass does the same. The strip above is transparent and lets
        /// clicks through.
        private static let gapBelowMenuBar: CGFloat = 3
        private var alignedMaxY: CGFloat?

        private func alignTop() {
            guard let window, let host = superview else { return }
            let content = host.convert(host.bounds, to: nil)
            let gap = window.frame.height - content.maxY - Self.gapBelowMenuBar
            guard gap > 0.5, window.frame.maxY != alignedMaxY else { return }
            var origin = window.frame.origin
            origin.y += gap
            alignedMaxY = origin.y + window.frame.height
            window.setFrameOrigin(origin)
        }

        override func layout() {
            super.layout()
            hideSystemBackground()
        }

        private func hideSystemBackground() {
            guard let host = superview, let hosting = host.superview,
                  let index = hosting.subviews.firstIndex(of: host) else { return }
            for view in hosting.subviews[..<index] where !String(describing: type(of: view)).contains("KeyViewProxy") {
                view.isHidden = true
            }
        }
    }
}
