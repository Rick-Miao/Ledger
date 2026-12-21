import SwiftUI
import LedgerCore

@main
struct LedgerApp: App {
    @State private var runtime: AppRuntime

    init() {
        BackgroundTaskBridge.shared.register()
        _runtime = State(initialValue: AppRuntime())
    }

    var body: some Scene {
        WindowGroup {
            RootView(runtime: runtime)
                .environment(runtime.store)
                .environment(runtime.services)
                .environment(runtime.router)
                .environment(runtime.syncMonitor)
                .environment(runtime.notifications)
        }
    }
}
