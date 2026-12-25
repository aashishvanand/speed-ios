import Foundation

/// Which saved results History shows. `nil` means any.
public struct HistoryFilter: Equatable, Sendable {
    public var connection: ConnectionType?
    public var isp: String?
    /// Light and single connection tests read lower than full ones, so a
    /// trend is only fair within one type.
    public var testMode: TestMode?

    public init(connection: ConnectionType? = nil, isp: String? = nil, testMode: TestMode? = nil) {
        self.connection = connection
        self.isp = isp
        self.testMode = testMode
    }

    public var isActive: Bool { self != HistoryFilter() }

    public func matches(_ entry: TestHistoryEntry) -> Bool {
        (connection == nil || entry.connectionType == connection)
            && (isp == nil || entry.ispName == isp)
            && (testMode == nil || entry.testMode == testMode)
    }
}

/// Where a series of measurements is heading.
public enum HistoryTrend: Sendable {
    case rising, falling, steady

    /// Compares the median of the older half with that of the newer half, so
    /// one odd result at either end doesn't decide it. Changes under 10% are
    /// ordinary variation between runs. `nil` with fewer than four values.
    ///
    /// - Parameter values: oldest first.
    public init?(_ values: [Double]) {
        guard values.count >= 4 else { return nil }
        let half = values.count / 2
        let older = Self.median(values.prefix(half))
        let newer = Self.median(values.suffix(half))
        // Multiplied up rather than by 1.1, which rounds: 20 * 1.1 > 22.
        if newer == older || abs(newer - older) * 10 < older {
            self = .steady
        } else {
            self = newer > older ? .rising : .falling
        }
    }

    private static func median(_ values: ArraySlice<Double>) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

extension TestHistoryEntry {
    /// The worse of the download and upload loaded latencies, or `nil` if
    /// neither was measured. Leaves out both directions at once, which only
    /// some runs test: turning that on would read as the link getting worse.
    public var worstLoadedLatencyMs: Double? {
        [downloadLoadedLatencyMs, uploadLoadedLatencyMs].compactMap { $0 }.max()
    }
}
