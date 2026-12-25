#if !os(tvOS)
import SwiftUI
import CFSpeedKit
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Snapshot of a speed test result formatted for sharing as an image.
/// Deliberately excludes the client IP address; ISP is included only when the
/// user opts in from the share sheet.
struct ShareCardData: Identifiable, Sendable {
    let id = UUID()
    let date: Date
    let mode: TestMode
    let downloadMbps: Double
    let uploadMbps: Double
    let idleLatencyMs: Double
    let downloadLoadedLatencyMs: Double?
    let uploadLoadedLatencyMs: Double?
    let bothDirectionsLoadedLatencyMs: Double?
    let quality: NetworkQuality?
    let dataCenter: String?
    let ispName: String?

    init(result: TestResult) {
        self.date = result.date
        self.mode = result.mode
        self.downloadMbps = result.downloadMbps
        self.uploadMbps = result.uploadMbps
        self.idleLatencyMs = result.idleLatency.medianMs
        self.downloadLoadedLatencyMs = result.downloadLoadedLatency?.medianMs
        self.uploadLoadedLatencyMs = result.uploadLoadedLatency?.medianMs
        self.bothDirectionsLoadedLatencyMs = result.bothDirections?.loadedLatency?.medianMs
        self.quality = result.quality
        self.dataCenter = Self.formatDataCenter(city: result.meta.city, colo: result.meta.colo)
        self.ispName = result.meta.ispName
    }

    init(entry: TestHistoryEntry) {
        self.date = entry.date
        self.mode = entry.testMode
        self.downloadMbps = entry.downloadMbps
        self.uploadMbps = entry.uploadMbps
        self.idleLatencyMs = entry.pingMs
        self.downloadLoadedLatencyMs = entry.downloadLoadedLatencyMs
        self.uploadLoadedLatencyMs = entry.uploadLoadedLatencyMs
        self.bothDirectionsLoadedLatencyMs = entry.bothDirectionsLoadedLatencyMs
        self.quality = entry.quality
        self.dataCenter = Self.formatDataCenter(city: entry.city, colo: entry.colo)
        self.ispName = entry.ispName
    }

    private static func formatDataCenter(city: String?, colo: String?) -> String? {
        switch (city, colo) {
        case let (city?, colo?) where !city.isEmpty && !colo.isEmpty: return "\(city) (\(colo))"
        case let (city?, _) where !city.isEmpty: return city
        case let (_, colo?) where !colo.isEmpty: return colo
        default: return nil
        }
    }
}

/// Preview and export sheet for sharing a result card PNG without sending any
/// network traffic.
struct ShareResultSheet: View {
    let data: ShareCardData
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @State private var includeISP = false
    @State private var imageURL: URL?

    private var hasISP: Bool {
        guard let isp = data.ispName else { return false }
        return !isp.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    ShareResultCard(
                        data: data,
                        includeISP: includeISP,
                        colorScheme: colorScheme,
                        contrast: colorSchemeContrast
                    )
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 4)

                    if hasISP {
                        Toggle("Include ISP", isOn: $includeISP)
                            .padding(.horizontal, 4)
                    }

                    if let imageURL {
                        ShareLink(item: imageURL) {
                            Label("Share Image", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 24)
                        }
                        .buttonStyle(.glassProminent)
                        .accessibilityLabel("Share result image")
                    }
                }
                .padding(20)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Share Result")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: RenderKey(includeISP: includeISP, colorScheme: colorScheme, contrast: colorSchemeContrast, dynamicTypeSize: dynamicTypeSize)) {
                imageURL = renderPNG()
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 480, minHeight: 540, idealHeight: 620)
        #endif
    }

    private struct RenderKey: Equatable {
        let includeISP: Bool
        let colorScheme: ColorScheme
        let contrast: ColorSchemeContrast
        let dynamicTypeSize: DynamicTypeSize
    }

    @MainActor
    private func renderPNG() -> URL? {
        let card = ShareResultCard(
            data: data,
            includeISP: includeISP,
            colorScheme: colorScheme,
            contrast: colorSchemeContrast
        )
        .frame(width: ShareResultCard.exportWidth)
        .environment(\.colorScheme, colorScheme)
        .environment(\.dynamicTypeSize, dynamicTypeSize)

        let renderer = ImageRenderer(content: card)
        renderer.scale = max(displayScale, 2.0)

        let pngData: Data?
        #if os(iOS)
        pngData = renderer.uiImage?.pngData()
        #elseif os(macOS)
        if let nsImage = renderer.nsImage,
           let tiff = nsImage.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff) {
            pngData = rep.representation(using: .png, properties: [:])
        } else {
            pngData = nil
        }
        #endif

        guard let pngData else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Edge Speed Result.png")
        do {
            try pngData.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}

/// Self-contained card rendered both in the preview sheet and by `ImageRenderer`.
/// Uses a capped width with flexible height so large Dynamic Type sizes expand
/// vertically without truncating values.
private struct ShareResultCard: View {
    let data: ShareCardData
    let includeISP: Bool
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast

    /// Exported images are always this wide; the preview shrinks to fit
    /// narrower screens.
    static let exportWidth: CGFloat = 400

    private static let accent = Color(red: 246 / 255, green: 130 / 255, blue: 31 / 255)

    private var backgroundColor: Color {
        colorScheme == .dark
            ? Color(red: 0.11, green: 0.11, blue: 0.12)
            : Color(red: 0.97, green: 0.97, blue: 0.98)
    }

    private var tileColor: Color {
        colorScheme == .dark
            ? Color(red: 0.17, green: 0.17, blue: 0.18)
            : .white
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "gauge.with.needle")
                        .foregroundStyle(Self.accent)
                    Text("Edge Speed")
                        .font(.headline.bold())
                }
                Spacer()
                Text(data.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }

            HStack(spacing: 12) {
                speedTile(title: "Download", mbps: data.downloadMbps, icon: "arrow.down.circle", color: .blue)
                speedTile(title: "Upload", mbps: data.uploadMbps, icon: "arrow.up.circle", color: .purple)
            }

            VStack(spacing: 8) {
                if data.mode != .full {
                    detailRow(label: "Test Type", value: data.mode.displayName)
                }
                detailRow(label: "Idle Latency", value: SpeedFormat.milliseconds(data.idleLatencyMs, fractionDigits: 1))
                if let dlLoaded = data.downloadLoadedLatencyMs {
                    detailRow(label: "Loaded (Download)", value: SpeedFormat.milliseconds(dlLoaded, fractionDigits: 1))
                }
                if let ulLoaded = data.uploadLoadedLatencyMs {
                    detailRow(label: "Loaded (Upload)", value: SpeedFormat.milliseconds(ulLoaded, fractionDigits: 1))
                }
                if let bothLoaded = data.bothDirectionsLoadedLatencyMs {
                    detailRow(label: "Loaded (Both)", value: SpeedFormat.milliseconds(bothLoaded, fractionDigits: 1))
                }
            }
            .padding(14)
            .background(tileColor, in: .rect(cornerRadius: 16))

            if let quality = data.quality {
                VStack(spacing: 8) {
                    gradeRow(label: "Video Streaming", grade: quality.videoStreaming)
                    gradeRow(label: "Online Gaming", grade: quality.onlineGaming)
                    gradeRow(label: "Video Chatting", grade: quality.videoChatting)
                }
                .padding(14)
                .background(tileColor, in: .rect(cornerRadius: 16))
            }

            VStack(alignment: .leading, spacing: 6) {
                if let dataCenter = data.dataCenter {
                    detailRow(label: "Data Center", value: dataCenter)
                }
                if includeISP, let isp = data.ispName, !isp.isEmpty {
                    detailRow(label: "ISP", value: isp)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: Self.exportWidth, alignment: .leading)
        .background(backgroundColor, in: .rect(cornerRadius: 24))
    }

    private func speedTile(title: LocalizedStringResource, mbps: Double, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
            Text(SpeedFormat.value(mbps))
                .font(.title.bold())
                .monospacedDigit()
                .minimumScaleFactor(0.7)
            Text(SpeedFormat.unit(mbps))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tileColor, in: .rect(cornerRadius: 16))
    }

    private func detailRow(label: LocalizedStringResource, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .fontWeight(.medium)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private func gradeRow(label: LocalizedStringResource, grade: QualityGrade) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(grade.displayName)
                .fontWeight(.semibold)
                .foregroundStyle(grade.textColor(scheme: colorScheme, contrast: contrast))
        }
        .font(.subheadline)
    }
}
#endif
