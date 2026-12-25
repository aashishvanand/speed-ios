#if !os(tvOS)
import WidgetKit
import CFSpeedKit
import os

/// Keeps the widget showing the newest result in History.
enum WidgetUpdates {
    private static let logger = Logger(subsystem: "me.aashishvanand.speed", category: "widget")

    /// Call once at launch, before any view opens History.
    @MainActor
    static func start() {
        // Demo mode shows made-up results; leave the real one on the widget.
        guard !ScreenshotDemo.isActive else { return }
        HistoryStore.onSave = share
        HistoryStore.shareLatest(in: HistoryStore.container.mainContext)
    }

    private static func share(_ result: LatestResult?) {
        guard let file = LatestResult.sharedFile else { return }
        do {
            guard try LatestResult.write(result, to: file) else { return }
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            logger.error("Sharing the newest result failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
#endif
