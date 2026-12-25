import SwiftUI
import CFSpeedKit

@main
struct CFSpeedApp: App {
    init() {
        WidgetUpdates.start()
    }

    var body: some Scene {
        WindowGroup {
            SpeedTestView()
        }
        // Local-only store (CloudKit explicitly off) with retention; a seeded
        // in-memory one in Debug screenshot mode.
        .modelContainer(ScreenshotDemo.modelContainer)
    }
}
