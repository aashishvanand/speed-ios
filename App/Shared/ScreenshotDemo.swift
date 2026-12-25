import SwiftUI
import SwiftData
import CFSpeedKit

/// Debug-only screenshot mode. Launch with `-demo result`, `-demo download`,
/// `-demo both`, `-demo details` or `-demo history` (scripts/take-screenshots.sh does) to show made-up but
/// representative numbers with no network traffic, no automatic test, and no
/// real IP address on screen. Release builds compile all of this out.
enum ScreenshotDemo {
    enum Scene: String {
        case result, download, both, details, history
    }

    #if DEBUG
    static let scene: Scene? = UserDefaults.standard.string(forKey: "demo").flatMap(Scene.init(rawValue:))
    #else
    static let scene: Scene? = nil
    #endif

    #if DEBUG
    /// `-demoMode light` or `-demoMode single_connection` labels the made-up
    /// result, and its row in History, as that kind of test.
    static let mode = UserDefaults.standard.string(forKey: "demoMode").flatMap(TestMode.init(rawValue:)) ?? .full
    /// `-demoBothDirections YES` adds the phase that tests both at once to the
    /// made-up result and its row in History.
    static let hasBothDirections = UserDefaults.standard.bool(forKey: "demoBothDirections")
    /// `-demoIPVersions both` adds the IPv4 and IPv6 comparison to the made-up
    /// result; `-demoIPVersions ipv4` does so for a network without IPv6.
    private static let ipVersions: IPVersionComparison? = switch UserDefaults.standard.string(forKey: "demoIPVersions") {
    case "both": IPVersionComparison(ipv4Ms: 11.1, ipv6Ms: 13.2)
    case "ipv4": IPVersionComparison(ipv4Ms: 11.1, ipv6Ms: nil)
    default: nil
    }
    #endif

    static var isActive: Bool { scene != nil }

    /// Where History keeps its filters: the app's settings, or in demo mode a
    /// separate set that starts empty on each launch, so neither affects the
    /// other. `nil` means the standard ones.
    @MainActor
    static let settings: UserDefaults? = {
        #if DEBUG
        if isActive {
            let name = "me.aashishvanand.speed.demo"
            let defaults = UserDefaults(suiteName: name)
            defaults?.removePersistentDomain(forName: name)
            return defaults
        }
        #endif
        return nil
    }()

    /// The container the app should use: the real store, or a throwaway one
    /// seeded with sample history in demo mode.
    @MainActor
    static var modelContainer: ModelContainer {
        #if DEBUG
        if isActive { return seededContainer }
        #endif
        return HistoryStore.container
    }

    #if DEBUG
    @MainActor
    private static let seededContainer: ModelContainer = {
        let container = HistoryStore.previewContainer()
        let context = container.mainContext
        let now = Date.now
        let rows: [(TimeInterval, Double, Double, Double, ConnectionType)] = [
            (-60 * 4, 487.3, 92.4, 11, .wifi),
            (-3600 * 5, 512.8, 95.1, 10, .wifi),
            (-86_400 * 1 - 3600 * 2, 941.6, 902.3, 4, .wiredEthernet),
            (-86_400 * 1 - 3600 * 9, 186.2, 41.7, 27, .cellular),
            (-86_400 * 2, 463.9, 88.0, 12, .wifi),
            (-86_400 * 3 - 3600 * 4, 498.4, 93.6, 11, .wifi),
            (-86_400 * 4, 224.5, 38.2, 31, .cellular),
            (-86_400 * 5 - 3600 * 7, 935.2, 897.8, 5, .wiredEthernet),
            (-86_400 * 6, 476.0, 90.9, 13, .wifi),
        ]
        for (offset, down, up, ping, type) in rows {
            context.insert(TestHistoryEntry(
                date: now.addingTimeInterval(offset),
                downloadMbps: down,
                uploadMbps: up,
                pingMs: ping,
                jitterMs: 1.6,
                ispName: type == .cellular ? "Example Mobile" : "Example Fiber",
                connectionType: type,
                downloadLoadedLatencyMs: ping + 10.5,
                uploadLoadedLatencyMs: ping + 16.2,
                colo: "SJC",
                city: "San Jose",
                bytesTransferred: Int64((down + up) * 1_000_000),
                testMode: offset == rows[0].0 ? mode : .full,
                placeName: type == .wiredEthernet ? "Desk" : nil,
                testedBothDirections: offset == rows[0].0 && hasBothDirections,
                bothDirectionsLoadedLatencyMs: offset == rows[0].0 && hasBothDirections ? 84.2 : nil
            ))
        }
        try? context.save()
        return container
    }()

    /// Puts the runner into the state for `scene`.
    @MainActor
    static func apply(_ scene: Scene, to runner: SpeedTestRunner) {
        let download = samples(peak: 487, count: 40, seed: 3)
        let upload = samples(peak: 92, count: 40, seed: 11)
        switch scene {
        case .download:
            runner.showDemoState(phase: .download, result: nil, downloadSamples: Array(download.prefix(27)), uploadSamples: [], latencyMs: 19, downloadLatencySamples: [12.4, 15.8, 21.5, 19.8, 24.1, 20.3, 22.7, 19.1])
        case .both:
            runner.showDemoState(phase: .bothDirections, result: nil, downloadSamples: download, uploadSamples: upload, latencyMs: 82, bothDirectionsLatencySamples: [31.2, 58.4, 79.9, 91.3, 86.5, 88.1, 82.0])
        case .result, .details, .history:
            runner.showDemoState(phase: .finished, result: result, downloadSamples: download, uploadSamples: upload, latencyMs: 11)
        }
    }

    /// Addresses and AS numbers come from the ranges reserved for
    /// documentation (RFC 5737, RFC 5398), so nothing real appears.
    private static let result = TestResult(
        mode: mode,
        meta: NetworkMeta(
            clientIP: "203.0.113.42",
            colo: "SJC",
            city: "San Jose",
            country: "US",
            asn: "64500",
            ispName: "Example Fiber",
            latitude: 37.3626,
            longitude: -121.9291
        ),
        idleLatency: LatencySummary(samples: [10.8, 11.4, 10.9, 12.6, 11.1, 10.7, 13.0, 11.2, 10.9, 11.6, 12.1, 10.8, 11.0, 11.9, 10.6, 11.3, 12.4, 11.0, 10.9, 11.5])!,
        download: ThroughputSummary(bytes: 452_000_000, durationSeconds: 8, meanMbps: 452.1, medianMbps: 468.9, p25Mbps: 431.2, p75Mbps: 479.5, p90Mbps: 487.3),
        downloadLoadedLatency: LatencySummary(samples: [18.2, 21.5, 19.8, 24.1, 20.3, 22.7, 19.1, 23.4, 20.9, 21.8]),
        upload: ThroughputSummary(bytes: 86_000_000, durationSeconds: 8, meanMbps: 92.4, medianMbps: 93.1, p25Mbps: 87.6, p75Mbps: 97.2, p90Mbps: 101.5),
        uploadLoadedLatency: LatencySummary(samples: [24.6, 27.9, 25.3, 29.8, 26.1, 28.4, 25.7, 27.2, 26.8, 30.1]),
        bothDirections: hasBothDirections ? BothDirectionsResult(bytes: 410_000_000, loadedLatency: LatencySummary(samples: [58.4, 79.9, 91.3, 86.5, 88.1, 82.0, 84.4])) : nil,
        ipVersions: ipVersions
    )

    /// A plausible throughput trace: a TCP ramp-up, then noise around the peak.
    private static func samples(peak: Double, count: Int, seed: UInt64) -> [Double] {
        var state = seed
        func noise() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 33) / Double(1 << 31) - 0.5
        }
        return (0..<count).map { i in
            let ramp = min(1, Double(i + 1) / 7)
            return max(0, peak * (0.9 * ramp + 0.08 * noise() + 0.02))
        }
    }
    #endif
}
