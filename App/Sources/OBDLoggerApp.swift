import SwiftUI

@main
struct OBDLoggerApp: App {
    init() {
        // Sets the notification delegate before any regeneration can start, so
        // a banner is shown even while the dashboard is on screen.
        _ = RegenNotifier.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        #if os(macOS)
        .defaultSize(width: 460, height: 620)
        #endif
    }
}
