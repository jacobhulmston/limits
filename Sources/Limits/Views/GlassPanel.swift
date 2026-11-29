import AppKit
import SwiftUI

/// Gives the dropdown the same Liquid Glass surface as native menus (macOS 26+).
///
/// MenuBarExtra's window ships with an older frosted `NSVisualEffectView` behind the
/// content. We make the window itself clear, hide that view, and let SwiftUI draw the
/// glass, so it refracts what's underneath like every other menu in the bar.
struct GlassPanel: ViewModifier {
    static let cornerRadius: CGFloat = 16

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .background(ClearWindow())
        } else {
            content
        }
    }
}

extension View {
    func glassPanel() -> some View { modifier(GlassPanel()) }
}

/// Clears the hosting window's own background once the view is in it.
private struct ClearWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            if let frame = window.contentView?.superview { hideMaterials(in: frame) }
            // The shadow follows the glass shape, which only exists after the first draw.
            DispatchQueue.main.async { [weak window] in window?.invalidateShadow() }
        }

        private func hideMaterials(in view: NSView) {
            for sub in view.subviews {
                if let effect = sub as? NSVisualEffectView {
                    effect.isHidden = true
                }
                hideMaterials(in: sub)
            }
        }
    }
}
