import AppKit
import SwiftUI

/// Dev-only: `Limits --demo --snapshot <dir>` renders the real dropdown and menu bar
/// strip (light + dark) to PNGs, then quits. Used for design review without screen access.
@MainActor
enum Snapshot {
    static var directory: URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), args.indices.contains(i + 1) else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }

    static func run(store: UsageStore, to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let look = NSAppearance(named: appearance)!

            // Dropdown, on the same material the menu bar panel uses.
            let host = NSHostingView(rootView: Dropdown(store: store))
            host.appearance = look
            let size = host.fittingSize
            let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
            effect.material = .popover
            effect.state = .active
            effect.appearance = look
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 12
            host.frame = effect.bounds
            effect.addSubview(host)
            let window = NSWindow(contentRect: effect.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = look
            window.contentView = effect
            window.layoutIfNeeded()
            write(effect, to: dir.appendingPathComponent("dropdown-\(name).png"))

            // Menu bar strip on a light / dark bar.
            let label = MenuBarLabel(store: store)
            let strip = HStack { label }
                .environment(\.colorScheme, name == "dark" ? .dark : .light)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(name == "dark" ? Color(white: 0.16) : Color(white: 0.93))
            let r = ImageRenderer(content: strip)
            r.scale = 2
            if let cg = r.cgImage { save(NSBitmapImageRep(cgImage: cg), to: dir.appendingPathComponent("bar-\(name).png")) }
        }
        NSApp.terminate(nil)
    }

    private static func write(_ view: NSView, to url: URL) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        save(rep, to: url)
    }

    private static func save(_ rep: NSBitmapImageRep, to url: URL) {
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
