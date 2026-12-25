import SwiftUI
import CFSpeedKit

@main
struct CFSpeedMacApp: App {
    init() {
        WidgetUpdates.start()
    }

    var body: some Scene {
        // One window, not a WindowGroup: every window owns a runner that
        // starts by itself, and two tests at once skew each other, double
        // the data and save two history rows. `Window` also drops
        // File → New Window.
        Window("Edge Speed", id: "main") {
            SpeedTestView()
                // The root is a ScrollView, which has no minimum size of its
                // own. Keep the numbers and the button in view: about an
                // iPhone's width, and tall enough for the hero card, the
                // stats row and Start Test.
                .frame(minWidth: 420, minHeight: 560)
        }
        // Local-only store (CloudKit explicitly off) with retention; a seeded
        // in-memory one in Debug screenshot mode.
        .modelContainer(ScreenshotDemo.modelContainer)
        // Sized by the person, above the content's minimum, like a browser
        // window: the results reflow into two columns once it's wide enough.
        // `.contentSize` would size the window to the layout, and the
        // layout to the window.
        .windowResizability(.contentMinSize)
        .defaultSize(width: 680, height: 880)
    }
}
