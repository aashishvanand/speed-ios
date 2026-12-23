import Foundation
import Testing
@testable import CFSpeedKit

@Suite("Config sanitizing")
struct ConfigSanitizingTests {
    @Test("Non-HTTPS and malformed base URLs fall back to the default endpoint")
    func enforcesHTTPS() {
        var config = SpeedTestConfig.default
        config.baseURL = URL(string: "http://speed.cloudflare.com")!
        #expect(config.sanitized().baseURL == SpeedTestConfig.default.baseURL)

        config.baseURL = URL(string: "file:///tmp/x")!
        #expect(config.sanitized().baseURL == SpeedTestConfig.default.baseURL)

        config.baseURL = URL(string: "https://example.com")!
        #expect(config.sanitized().baseURL == URL(string: "https://example.com")!)
    }

    @Test("Degenerate values are clamped into a runnable range")
    func clampsValues() {
        var config = SpeedTestConfig.default
        config.concurrency = 0
        config.sampleInterval = 0
        config.downloadDuration = -5
        config.uploadDuration = .nan
        config.idleLatencyProbeCount = 0
        let safe = config.sanitized()
        #expect(safe.concurrency == 1)
        #expect(safe.sampleInterval > 0)
        #expect(safe.downloadDuration >= 1)
        #expect(safe.uploadDuration == SpeedTestConfig.default.uploadDuration)
        #expect(safe.idleLatencyProbeCount == 1)
    }

    @Test("Oversized values are capped")
    func capsValues() {
        var config = SpeedTestConfig.default
        config.concurrency = 64
        config.uploadBytesPerRequest = .max
        config.downloadBytesPerRequest = .max
        let safe = config.sanitized()
        #expect(safe.concurrency == SpeedTestConfig.maxConcurrency)
        #expect(safe.uploadBytesPerRequest == SpeedTestConfig.maxUploadBytesPerRequest)
        #expect(safe.downloadBytesPerRequest == SpeedTestConfig.maxDownloadBytesPerRequest)
        // Workers never use up every connection: probes and metadata need room.
        #expect(CloudflareClient.maxConnections(forConcurrency: safe.concurrency) > safe.concurrency + 1)
    }

    @Test("The default config passes through unchanged")
    func defaultUnchanged() {
        let d = SpeedTestConfig.default
        let s = d.sanitized()
        #expect(s.baseURL == d.baseURL)
        #expect(s.concurrency == d.concurrency)
        #expect(s.sampleInterval == d.sampleInterval)
        #expect(s.downloadDuration == d.downloadDuration)
    }
}

@Suite("Engine primitives")
struct EnginePrimitiveTests {
    @Test("ByteCounter is exact under heavy concurrent increments")
    func counterIsExact() async {
        let counter = ByteCounter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<10_000 { counter.add(3) }
                }
            }
        }
        #expect(counter.snapshot().total == 8 * 10_000 * 3)
    }

    /// Found by CodeRabbit on #46: a refused upload's bytes left the total
    /// but stayed in the samples, which raised the average.
    @Test("Refused bytes come out of the ticks they were counted in")
    func subtractsFromTheRightTicks() {
        let counter = ByteCounter()
        counter.add(100)
        let first = counter.add(50)
        _ = counter.closeTick()
        counter.add(100)
        let second = counter.add(30)
        #expect(counter.closeTick() == 280)
        counter.add(100) // accepted traffic after the refused bytes went out
        counter.subtract([first: 50, second: 30])
        #expect(counter.closeTick() == 300)
        #expect(counter.closedTicks == [100, 100, 100])
    }

    @Test("A phase's average leaves out bytes refused after their tick closed")
    func phaseRebuildsSamples() async {
        let outcome = await measureThroughput(
            concurrency: 1, duration: 2, sampleInterval: 0.1,
            lossWatch: LossWatch(), onTick: { _, _ in }
        ) { counter in
            /// Polls until `count` ticks have closed; false if the phase ended.
            func waitForTicks(_ count: Int) async -> Bool {
                while counter.closedTicks.count < count {
                    do { try await Task.sleep(for: .milliseconds(5)) } catch { return false }
                }
                return true
            }
            // Tick 11 starts at 1.1 s or later, past the 1 s ramp-up.
            guard await waitForTicks(11) else { return }
            counter.add(100_000)
            let tick = counter.add(50_000_000)
            guard await waitForTicks(tick + 1) else { return }
            counter.subtract([tick: 50_000_000])
        }
        #expect(outcome.summary.bytes == 100_000)
        // 100 kB over about 1 s is 0.8 Mbps; the refused 50 MB would add 400.
        #expect(outcome.summary.meanMbps > 0)
        #expect(outcome.summary.meanMbps < 2)
    }

    @Test("A transfer reports which ticks its upload bytes were counted in")
    func transferTracksTicks() async throws {
        let counter = ByteCounter()
        let delegate = TransferDelegate(direction: .upload(bodyLength: 100), counter: counter)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: URL(string: "https://unused.stub.test")!)
        let outcome = try await withCheckedThrowingContinuation { continuation in
            delegate.attach(continuation)
            delegate.urlSession(session, task: task, didSendBodyData: 60, totalBytesSent: 60, totalBytesExpectedToSend: 100)
            _ = counter.closeTick()
            delegate.urlSession(session, task: task, didSendBodyData: 40, totalBytesSent: 100, totalBytesExpectedToSend: 100)
            delegate.urlSession(session, task: task, didCompleteWithError: nil)
        }
        #expect(outcome.bytesSentByTick == [0: 60, 1: 40])
        counter.subtract(outcome.bytesSentByTick)
        #expect(counter.snapshot().total == 0)
        #expect(counter.closedTicks == [0])
    }

    @Test("OneShot lets exactly one caller win")
    func oneShot() async {
        let flag = OneShot()
        let wins = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<50 { group.addTask { flag.claim() } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(wins == 1)
    }

    @Test("URL builders produce the expected endpoints")
    func urls() {
        let client = CloudflareClient(baseURL: URL(string: "https://speed.cloudflare.com")!, measId: "abc")
        defer { client.invalidate() }
        #expect(client.downURL(bytes: 0).absoluteString == "https://speed.cloudflare.com/__down?bytes=0&measId=abc")
        #expect(client.upURL().absoluteString == "https://speed.cloudflare.com/__up?measId=abc")
    }

    @Test("Summary drops the ramp-up samples")
    func summaryDropsRampUp() {
        // 10 s at 1 s ticks: the first 2 s (20%) are slow start and must not count.
        let values: [Double] = [1, 1, 100, 100, 100, 100, 100, 100, 100, 100]
        let samples = values.enumerated().map { ThroughputSample(start: Double($0.offset), end: Double($0.offset + 1), mbps: $0.element) }
        let summary = summarize(totalBytes: 1, samples: samples, duration: 10)
        #expect(summary.p25Mbps == 100)
        #expect(summary.meanMbps == 100)
    }

    /// A 20 Mbps uplink whose send progress arrives in one burst every
    /// second: one 200 ms tick in five reads 100 Mbps and the rest read 0.
    @Test("Bursty upload progress reports the link's rate, not the bursts")
    func burstyUploadHeadline() throws {
        let samples = (0..<40).map { i -> ThroughputSample in
            let start = Double(i) * 0.2
            let mbps: Double = i % 5 == 4 ? 100 : 0
            return ThroughputSample(start: start, end: start + 0.2, mbps: mbps)
        }
        let summary = summarize(totalBytes: 20_000_000, samples: samples, duration: 8)
        let latency = try #require(LatencySummary(samples: [10, 11]))
        let result = TestResult(meta: NetworkMeta(), idleLatency: latency, download: summary, downloadLoadedLatency: nil, upload: summary, uploadLoadedLatency: nil)
        #expect(summary.p90Mbps == 100)
        // One burst more or less in the 32-sample window moves it by 3.1.
        #expect(abs(result.uploadMbps - 20) < 3.2)
        #expect(result.downloadMbps == summary.p90Mbps)
    }

    @Test("The average weights a late, longer sample by its length")
    func meanIsTimeWeighted() {
        let samples = [
            ThroughputSample(start: 2, end: 3, mbps: 100),
            ThroughputSample(start: 3, end: 6, mbps: 20),
        ]
        #expect(summarize(totalBytes: 1, samples: samples, duration: 6).meanMbps == 40)
    }
}

@Suite("History storage codes")
struct HistoryCodeTests {
    @Test("Connection types persist as stable codes, not display labels")
    func stableCodes() {
        #expect(ConnectionType.wifi.rawValue == "wifi")
        #expect(ConnectionType.wiredEthernet.rawValue == "ethernet")
        #expect(ConnectionType.wifi.displayName == "Wi-Fi")
        #expect(ConnectionType(rawValue: "Wi-Fi") == nil)
    }
}

@Suite("Server-Timing parsing")
struct ServerTimingTests {
    @Test("Sums Cloudflare's speed-test entries")
    func sumsSpeedEntries() {
        #expect(CloudflareClient.serverProcessingMs(serverTiming: "cfSpeedEdge;dur=3, cfSpeedWorker;dur=15") == 18)
    }

    @Test("Ignores the connection-level cfL4 entry")
    func ignoresL4() {
        let header = #"cfSpeedEdge;dur=3, cfSpeedWorker;dur=20, cfL4;desc="?proto=TCP&rtt=4022&min_rtt=4009""#
        #expect(CloudflareClient.serverProcessingMs(serverTiming: header) == 23)
    }

    @Test("Understands the older cfRequestDuration entry")
    func legacyEntry() {
        #expect(CloudflareClient.serverProcessingMs(serverTiming: "cfRequestDuration;dur=12.5") == 12.5)
    }

    @Test("Missing, unrelated or malformed headers count as zero")
    func zeroCases() {
        #expect(CloudflareClient.serverProcessingMs(serverTiming: nil) == 0)
        #expect(CloudflareClient.serverProcessingMs(serverTiming: "") == 0)
        #expect(CloudflareClient.serverProcessingMs(serverTiming: "db;dur=50, app;dur=10") == 0)
        #expect(CloudflareClient.serverProcessingMs(serverTiming: "cfSpeedEdge;dur=abc, cfSpeedWorker;dur=-4") == 0)
    }
}
