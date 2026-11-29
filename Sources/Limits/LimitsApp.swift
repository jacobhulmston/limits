import SwiftUI

@main
struct LimitsApp: App {
    @State private var store: UsageStore

    init() {
        let store = UsageStore(demo: CommandLine.arguments.contains("--demo"))
        _store = State(initialValue: store)
        if let dir = Snapshot.directory {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(store.statuses.isEmpty ? 8 : 0.5))
                Snapshot.run(store: store, to: dir)
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            Dropdown(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}
