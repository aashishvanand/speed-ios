import SwiftUI
import Charts
import CFSpeedKit

/// Saved speeds, or loaded latency, over time.
struct HistoryChart: View {
    enum Metric: String, CaseIterable {
        case speed, loadedLatency

        var name: String {
            switch self {
            case .speed: return String(localized: "Speed")
            case .loadedLatency: return String(localized: "Loaded Latency")
            }
        }
    }

    private struct Point: Identifiable {
        let id: Int
        let date: Date
        let value: Double
    }

    private struct Series: Identifiable {
        let name: String
        let color: Color
        let points: [Point]
        var id: String { name }
    }

    let metric: Metric
    private let series: [Series]

    /// - Parameter entries: newest first, as History lists them.
    init(entries: [TestHistoryEntry], metric: Metric) {
        self.metric = metric
        let oldestFirst = Array(entries.reversed())
        func points(_ value: (TestHistoryEntry) -> Double?) -> [Point] {
            oldestFirst.enumerated().compactMap { index, entry in
                value(entry).map { Point(id: index, date: entry.date, value: $0) }
            }
        }
        switch metric {
        case .speed:
            series = [
                Series(name: String(localized: "Download"), color: .blue, points: points(\.downloadMbps)),
                Series(name: String(localized: "Upload"), color: .purple, points: points(\.uploadMbps)),
            ]
        case .loadedLatency:
            series = [Series(name: String(localized: "Loaded Latency"), color: .orange, points: points(\.worstLoadedLatencyMs))]
        }
    }

    private var pointCount: Int { series.map(\.points.count).max() ?? 0 }

    var body: some View {
        if pointCount < 2 {
            Text("Two or more results are needed for a chart.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: Self.height)
        } else {
            // One summary rather than hundreds of points to swipe through. It
            // is beside the chart, not on it, and the marks are hidden too: a
            // chart otherwise keeps its points in the tree.
            ZStack {
                chart.accessibilityHidden(true)
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabelAndValue(String(localized: "\(metric.name) over time"), summary)
            }
            .frame(height: Self.height)
            // Larger labels leave no room for the lines. The rows below have
            // the same numbers at full size.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }

    private var chart: some View {
        Chart(series) { series in
            ForEach(series.points) { point in
                LineMark(x: .value("Date", point.date), y: .value(metric.name, point.value))
                PointMark(x: .value("Date", point.date), y: .value(metric.name, point.value))
                    .symbolSize(pointCount > 60 ? 12 : 30)
            }
            .foregroundStyle(by: .value("Series", series.name))
            // Shape as well as colour tells the lines apart.
            .symbol(by: .value("Series", series.name))
            .accessibilityHidden(true)
        }
        .chartForegroundStyleScale(domain: series.map(\.name), range: series.map(\.color))
        .chartLegend(series.count > 1 ? .visible : .hidden)
        .chartYScale(domain: .automatic(includesZero: true))
        // Few enough that dates aren't cut short on a phone.
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 3))
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let number = value.as(Double.self) { Text(verbatim: axisText(number)) }
                }
            }
        }
    }

    #if os(tvOS)
    private static let height: CGFloat = 240
    #else
    private static let height: CGFloat = 170
    #endif

    private func axisText(_ value: Double) -> String {
        guard value > 0 else { return "0" }
        return metric == .speed ? SpeedFormat.text(value) : SpeedFormat.milliseconds(value)
    }

    /// "9 results, Dec 18 to Dec 24. Download between 186 Mbps and 942 Mbps, steady. …"
    private var summary: String {
        var sentences: [String] = []
        if let points = series.first?.points, let first = points.first, let last = points.last {
            let format = Date.FormatStyle.dateTime.month().day()
            sentences.append(String(localized: "\(points.count) results, \(first.date.formatted(format)) to \(last.date.formatted(format))."))
        }
        for series in series {
            let values = series.points.map(\.value)
            guard let low = values.min(), let high = values.max() else { continue }
            let range = String(localized: "\(series.name) between \(axisText(low)) and \(axisText(high))")
            switch HistoryTrend(values) {
            case .rising?: sentences.append(String(localized: "\(range), rising."))
            case .falling?: sentences.append(String(localized: "\(range), falling."))
            case .steady?: sentences.append(String(localized: "\(range), steady."))
            case nil: sentences.append("\(range).")
            }
        }
        return sentences.joined(separator: " ")
    }
}
