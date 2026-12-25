import AppIntents
import CFSpeedKit
import SwiftUI
import WidgetKit

@main
struct SpeedWidgets: WidgetBundle {
    var body: some Widget {
        LatestResultWidget()
        StartTestControl()
    }
}

/// A Control Center or Lock Screen button that opens the app and starts a
/// test. The app shows its metered-network warning first, as for a tap.
struct StartTestControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "me.aashishvanand.speed.start") {
            ControlWidgetButton(action: StartSpeedTestIntent()) {
                Label("Start Speed Test", systemImage: "gauge.with.needle")
            }
        }
        .displayName("Start Speed Test")
        .description("Opens Edge Speed and starts a test.")
    }
}

/// The newest result in History. A widget can't run a test itself, so tapping
/// it opens the app.
struct LatestResultWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "me.aashishvanand.speed.latest", provider: LatestResultProvider()) { entry in
            LatestResultView(result: entry.result)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Last Result")
        .description("Your most recent speed test.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct LatestResultEntry: TimelineEntry {
    /// When to show this entry, not when the test ran.
    let date = Date.now
    let result: LatestResult?
}

struct LatestResultProvider: TimelineProvider {
    private static let sample = LatestResult(
        date: .now, downloadMbps: 487, uploadMbps: 92, latencyMs: 11, connectionType: .wifi, testMode: .full
    )

    private var latest: LatestResult? {
        LatestResult.sharedFile.flatMap(LatestResult.read)
    }

    func placeholder(in context: Context) -> LatestResultEntry {
        LatestResultEntry(result: Self.sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (LatestResultEntry) -> Void) {
        // The gallery shows what a result looks like even before the first one.
        completion(LatestResultEntry(result: latest ?? (context.isPreview ? Self.sample : nil)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LatestResultEntry>) -> Void) {
        // The app reloads the widget when the newest result changes.
        completion(Timeline(entries: [LatestResultEntry(result: latest)], policy: .never))
    }
}

struct LatestResultView: View {
    let result: LatestResult?
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let result {
            VStack(alignment: .leading, spacing: 0) {
                if family == .systemSmall {
                    speed("Download", result.downloadMbps, icon: "arrow.down.circle", color: .blue)
                    Spacer(minLength: 4)
                    speed("Upload", result.uploadMbps, icon: "arrow.up.circle", color: .purple)
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        speed("Download", result.downloadMbps, icon: "arrow.down.circle", color: .blue)
                        speed("Upload", result.uploadMbps, icon: "arrow.up.circle", color: .purple)
                        metric("Latency", value: SpeedFormat.number(result.latencyMs, fractionDigits: 0), unit: "ms", icon: "timer", color: .orange)
                    }
                }
                Spacer(minLength: 4)
                footer(result)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            VStack(spacing: 6) {
                Image(systemName: "gauge.with.needle")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("No Results Yet")
                    .font(.headline)
                Text("Open Edge Speed to run a test.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.7)
        }
    }

    /// When it was measured, which is a fixed date rather than "5 min ago" so
    /// it can't go stale, and the kind of test if its speeds read lower for it.
    @ViewBuilder
    private func footer(_ result: LatestResult) -> some View {
        let date = result.date.formatted(.dateTime.month().day().hour().minute())
        let details = [
            date,
            family == .systemSmall ? nil : result.connectionType.displayName,
            result.testMode == .full ? nil : result.testMode.displayName,
        ].compactMap { $0 }
        if family == .systemSmall, details.count > 1 {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(details.reversed(), id: \.self) { Text($0) }
            }
        } else {
            Text(details.joined(separator: " · "))
        }
    }

    private func speed(_ title: LocalizedStringKey, _ mbps: Double, icon: String, color: Color) -> some View {
        metric(title, value: SpeedFormat.value(mbps), unit: SpeedFormat.unit(mbps), icon: icon, color: color)
    }

    private func metric(_ title: LocalizedStringKey, value: String, unit: String, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
                .widgetAccentable()
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(family == .systemSmall ? .title2.bold() : .title.bold())
                    .monospacedDigit()
                Text(unit)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

#Preview("Small", as: .systemSmall) {
    LatestResultWidget()
} timeline: {
    LatestResultEntry(result: LatestResult(date: .now, downloadMbps: 487, uploadMbps: 92, latencyMs: 11, connectionType: .wifi, testMode: .light))
    LatestResultEntry(result: nil)
}
