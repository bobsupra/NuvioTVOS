import SwiftUI

/// Rolling history of recent network download-speed samples (Mbit/s), fed once per
/// debug-HUD refresh (~1s), so the overlay can draw a speed-over-time sparkline (last ~5 minutes).
@MainActor
final class PlaybackSpeedHistory: ObservableObject {
    static let shared = PlaybackSpeedHistory()
    static let capacity = 300

    @Published private(set) var samples: [Double] = []

    func record(_ mbps: Double) {
        samples.append(max(0, mbps))
        if samples.count > Self.capacity {
            samples.removeFirst(samples.count - Self.capacity)
        }
    }

    func reset() { samples.removeAll() }
}

/// Minimal filled sparkline for the speed history. Scales to the largest sample,
/// draws a zero baseline, and marks any zero-speed sample so stalls stand out.
struct SpeedSparkline: View {
    let samples: [Double]
    let peak: Double

    var body: some View {
        Canvas { context, size in
            let maxV = max(peak, 0.1)
            let w = size.width
            let h = size.height

            var baseline = Path()
            baseline.move(to: CGPoint(x: 0, y: h - 0.5))
            baseline.addLine(to: CGPoint(x: w, y: h - 0.5))
            context.stroke(baseline, with: .color(.white.opacity(0.18)), lineWidth: 1)

            guard samples.count > 1 else { return }
            let stepX = w / CGFloat(samples.count - 1)

            func point(_ index: Int) -> CGPoint {
                let value = min(samples[index], maxV)
                return CGPoint(x: CGFloat(index) * stepX, y: h * (1 - CGFloat(value / maxV)))
            }

            var area = Path()
            area.move(to: CGPoint(x: 0, y: h))
            for index in samples.indices { area.addLine(to: point(index)) }
            area.addLine(to: CGPoint(x: w, y: h))
            area.closeSubpath()
            context.fill(area, with: .color(.green.opacity(0.22)))

            var line = Path()
            for index in samples.indices {
                if index == 0 { line.move(to: point(index)) } else { line.addLine(to: point(index)) }
            }
            context.stroke(line, with: .color(.green.opacity(0.9)), lineWidth: 1.5)

            for index in samples.indices where samples[index] <= 0.0001 {
                let center = point(index)
                let radius: CGFloat = 1.5
                let dot = Path(ellipseIn: CGRect(
                    x: center.x - radius, y: center.y - radius,
                    width: radius * 2, height: radius * 2
                ))
                context.fill(dot, with: .color(.red))
            }
        }
    }
}

/// Comprehensive playback diagnostics and telemetry overlay matching the HUD specification.
struct PlaybackDebugHUDView: View {
    let info: PlaybackDebugInfo
    let reason: String

    @ObservedObject private var speedHistory = PlaybackSpeedHistory.shared
    @AppStorage private var hideTorrentStats: Bool

    init(info: PlaybackDebugInfo, reason: String) {
        self.info = info
        self.reason = reason
        _hideTorrentStats = AppStorage(
            wrappedValue: false,
            SettingsKey.p2pHideTorrentStats,
            store: ProfileSettings.current
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    sourceSection
                    sectionDivider
                    videoSection
                    sectionDivider
                    audioSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(width: 1)

                VStack(alignment: .leading, spacing: 8) {
                    networkSection
                    sectionDivider
                    systemSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)

            // Optional Backend Diagnostics / Policy Trace
            if !reason.isEmpty || !info.diagnostics.isEmpty {
                sectionDivider
                diagnosticsSection
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(width: 1080, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(0.88))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
        )
        .clipped()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.trailing, 24)
        .padding(.vertical, 16)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Playback debug overlay")
    }

    // MARK: - SOURCE Section

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("SOURCE")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.55))
                .tracking(1.2)

            VStack(alignment: .leading, spacing: 2) {
                hudRow(label: "Add-on", value: info.addon.isEmpty ? "Direct" : info.addon)
                hudRow(label: "Provider", value: info.provider.isEmpty ? "Direct" : info.provider)
                if !hideTorrentStats && TorrentEngineManager.shared.isStreaming {
                    let stats = TorrentEngineManager.shared.activeStats
                    hudRow(label: "P2P Swarm", value: "\(stats.connectedSeeds) seeds · \(stats.connectedPeers) peers · \(stats.downloadRateFormatted)")
                    if let diag = TorrentEngineManager.shared.activeDiagnostics {
                        hudRow(label: "P2P Net", value: "DHT: \(diag.dhtNodes) nodes · Peers: \(diag.listPeers) · Fails: \(diag.connectFailures)")
                        if !diag.lastPeerSource.isEmpty {
                            hudRow(label: "Last Tracker", value: diag.lastPeerSource)
                        }
                    }
                }
                if !hideTorrentStats && UsenetEngineManager.shared.isStreaming {
                    let usenet = UsenetEngineManager.shared.activeStats
                    hudRow(label: "Usenet", value: usenet.connectionLine)
                    hudRow(label: "NNTP cache", value: usenet.cacheLine)
                    if let diskLine = usenet.diskLine {
                        hudRow(label: "NNTP disk", value: diskLine)
                    }
                }
                hudRow(label: "Server", value: info.server.isEmpty ? "--" : info.server)
                fileRow
                hudRow(label: "Size", value: info.size.isEmpty ? "--" : info.size)
            }
        }
    }

    private var fileRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            statusDotSpacer

            Text("File")
                .font(.system(size: 13, weight: .regular, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.60))
                .frame(width: 96, alignment: .leading)

            HStack(spacing: 6) {
                Text(info.fileExtension.isEmpty ? "MKV" : info.fileExtension.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.90))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.white.opacity(0.12))
                    )

                Text(info.fileName.isEmpty ? "Top.Gun.Maverick.2022.L" : info.fileName)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.95))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - VIDEO Section

    private var videoSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("VIDEO")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.55))
                .tracking(1.2)

            VStack(alignment: .leading, spacing: 2) {
                hudRow(label: "Video", value: info.video.isEmpty ? "Unavailable" : info.video)
                if let upscaling = info.videoUpscaling, !upscaling.isEmpty {
                    hudRow(
                        label: "Upscaling",
                        value: upscaling,
                        hasDot: true,
                        dotColor: upscaling.hasPrefix("Disabled") ? .yellow : .green
                    )
                }
                if let crop = info.videoCrop, !crop.isEmpty {
                    let cropDot: Color = crop.contains("Scanning") ? .yellow : (crop.hasPrefix("Full") || crop == "Unavailable" ? .gray : .green)
                    hudRow(
                        label: "Crop",
                        value: crop,
                        hasDot: true,
                        dotColor: cropDot
                    )
                }
                if let stereo = info.videoStereo, !stereo.isEmpty {
                    hudRow(
                        label: "3D",
                        value: stereo,
                        hasDot: true,
                        dotColor: .green
                    )
                }
                hudRow(label: "HDR", value: info.hdr.isEmpty ? "Unavailable" : info.hdr)
                if let toneMapping = info.videoToneMapping, !toneMapping.isEmpty {
                    let toneMapDot: Color = toneMapping.hasPrefix("Disabled")
                        ? .yellow
                        : (toneMapping == "Off" || toneMapping.hasPrefix("Skipped") ? .gray : .green)
                    hudRow(
                        label: "Tone map",
                        value: toneMapping,
                        hasDot: true,
                        dotColor: toneMapDot
                    )
                }
                hudRow(label: "V bitrate", value: info.vBitrate.isEmpty ? "Unavailable" : info.vBitrate)
                hudRow(
                    label: "DV",
                    value: info.dv.isEmpty ? "None" : info.dv,
                    hasDot: info.dv != "None" && !info.dv.isEmpty,
                    dotColor: .green
                )
                hudRow(label: "DV HDR", value: info.dvHdr.isEmpty ? "Unavailable" : info.dvHdr)
                hudRow(label: "Decoder", value: info.decoder.isEmpty ? "Unavailable" : info.decoder)
                hudRow(
                    label: "Dropped",
                    value: info.dropped.isEmpty ? "0 frames" : info.dropped,
                    hasDot: true,
                    dotColor: info.droppedCount > 10 ? .red : (info.droppedCount > 0 ? .yellow : .green)
                )
                hudRow(label: "Frame lead", value: info.frameLead.isEmpty ? "Unavailable" : info.frameLead, hasDot: true, dotColor: info.frameLead == "Unavailable" ? .gray : .green)
                hudRow(label: "Display", value: info.display.isEmpty ? "Unavailable" : info.display, hasDot: true, dotColor: info.display == "Unavailable" ? .gray : .green)
            }
        }
    }

    // MARK: - AUDIO Section

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("AUDIO")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.55))
                .tracking(1.2)

            VStack(alignment: .leading, spacing: 2) {
                hudRow(label: "Audio", value: info.audio.isEmpty ? "Unavailable" : info.audio, hasDot: true, dotColor: info.audio == "Unavailable" ? .gray : .green)
                if let outputFormat = info.audioOutputFormat, !outputFormat.isEmpty {
                    hudRow(
                        label: "A output",
                        value: outputFormat,
                        hasDot: info.audioStereoFoldedWarning,
                        dotColor: .yellow
                    )
                }
                if let shapingDetail = info.audioShapingDetail, !shapingDetail.isEmpty {
                    hudRow(label: "A shaping", value: shapingDetail)
                }
                hudRow(label: "A bitrate", value: info.aBitrate.isEmpty ? "Unavailable" : info.aBitrate)
                hudRow(label: "Underruns", value: info.underruns.isEmpty ? "0 · native 0" : info.underruns, hasDot: true, dotColor: info.underrunsCount > 0 ? .yellow : .green)
                hudRow(label: "Route", value: info.route.isEmpty ? "Unavailable" : info.route)
                hudRow(label: "A jitter", value: info.aJitter.isEmpty ? "Unavailable" : info.aJitter, hasDot: true, dotColor: info.aJitter == "Unavailable" ? .gray : .green)
            }
        }
    }

    // MARK: - NETWORK Section

    private var networkSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("NETWORK")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.55))
                .tracking(1.2)

            VStack(alignment: .leading, spacing: 2) {
                hudRow(
                    label: "RAM buffer",
                    value: info.buffer.isEmpty ? "--" : info.buffer,
                    hasDot: true,
                    dotColor: (info.buffer.contains("cushion") || info.bufferSeconds >= 1.0) ? .green : (info.bufferSeconds > 0 ? .yellow : .red)
                )
                if let runway = info.readerRunway, !runway.isEmpty {
                    hudRow(
                        label: "Runway",
                        value: runway,
                        hasDot: true,
                        dotColor: runway.hasPrefix("0 ") ? .yellow : .green
                    )
                }
                hudRow(
                    label: "Disk cache",
                    value: info.diskBuffer.isEmpty ? "--" : info.diskBuffer,
                    hasDot: true,
                    dotColor: info.diskCachePaused ? .red
                        : (info.diskBufferSeconds >= 10.0 ? .green : (info.diskBufferSeconds > 0 ? .yellow : .gray))
                )
                hudRow(
                    label: "Concurrency",
                    value: info.concurrency.isEmpty ? "--" : info.concurrency,
                    hasDot: true,
                    dotColor: (info.concurrency.isEmpty || info.concurrency == "--") ? .gray : (info.concurrency.contains("idle") ? .yellow : .green)
                )
                speedRow
                speedGraphRow
                hudRow(label: "Ping", value: info.ping.isEmpty ? "--" : info.ping, hasDot: true, dotColor: info.ping == "--" ? .gray : .green)
                hudRow(label: "Loaded", value: info.loaded.isEmpty ? "Unavailable" : info.loaded)
                hudRow(
                    label: "Stalls",
                    value: info.stalls.isEmpty ? "0" : info.stalls,
                    hasDot: true,
                    dotColor: info.stallsCount > 1 ? .red : (info.stallsCount == 1 ? .yellow : .green)
                )
                let chapterStills = SeekPreviewDiagnostics.shared.chapterLine
                if !chapterStills.isEmpty {
                    hudRow(
                        label: "Chapters",
                        value: chapterStills,
                        hasDot: true,
                        dotColor: chapterStills.contains("done") ? .green : (chapterStills.contains("waiting") ? .yellow : .gray)
                    )
                }
                let seekr = SeekPreviewDiagnostics.shared.seekrLine
                if !seekr.isEmpty {
                    hudRow(
                        label: "Seekr",
                        value: seekr,
                        hasDot: true,
                        dotColor: seekr.hasPrefix("found") ? .green
                            : (seekr.contains("401") || seekr.contains("limit") ? .red : (seekr.hasSuffix("…") ? .yellow : .gray))
                    )
                }
                let sync = SeekPreviewDiagnostics.shared.syncLine
                if !sync.isEmpty {
                    hudRow(
                        label: "AutoSubSync",
                        value: sync,
                        hasDot: true,
                        dotColor: sync.hasPrefix("ok") || sync.hasPrefix("in sync") ? .green
                            : (sync.hasSuffix("…") ? .yellow : .gray)
                    )
                }
                let previews = SeekPreviewDiagnostics.shared.line
                if !previews.isEmpty {
                    hudRow(
                        label: "Previews",
                        value: previews,
                        hasDot: true,
                        dotColor: previews.hasPrefix("stopped") ? .red : (previews.hasPrefix("net on") ? .green : .gray)
                    )
                }
                // The last stills the preview card showed, newest first: target, path←origin,
                // and how far the frame is from the target.
                let shownStills = SeekPreviewDiagnostics.shared.shown
                ForEach(Array(shownStills.enumerated()), id: \.offset) { index, still in
                    hudRow(label: index == 0 ? "Shown" : "", value: still)
                }
            }
        }
    }

    // MARK: - SYSTEM Section

    private var systemSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("SYSTEM")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.55))
                .tracking(1.2)

            VStack(alignment: .leading, spacing: 2) {
                hudRow(
                    label: "App CPU",
                    value: info.appCpu.isEmpty ? "-- %" : info.appCpu,
                    hasDot: true,
                    dotColor: info.appCpuPercent > 85 ? .yellow : .green
                )
                hudRow(label: "Memory", value: info.memory.isEmpty ? "Unavailable" : info.memory, hasDot: true, dotColor: info.memory == "Unavailable" ? .gray : .green)
                hudRow(
                    label: "SoC temp",
                    value: info.socTemp.isEmpty ? "Unavailable" : info.socTemp,
                    hasDot: true,
                    dotColor: info.isThermalElevated ? .yellow : .green
                )
                hudRow(label: "CPU clock", value: info.cpuClock.isEmpty ? "Unavailable" : info.cpuClock, hasDot: true, dotColor: info.cpuClock == "Unavailable" ? .gray : .green)
            }
        }
    }

    // MARK: - Optional Diagnostics / Policy Section

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !reason.isEmpty {
                Text("POLICY   \(reason)")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(.yellow.opacity(0.9))
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
            ForEach(Array(info.diagnostics.suffix(6).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.cyan.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    // MARK: - Row Helpers

    private var sectionDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.12))
            .frame(height: 1)
            .padding(.vertical, 1)
    }

    private var statusDotSpacer: some View {
        Color.clear
            .frame(width: 12, height: 12)
    }

    private var speedRow: some View {
        let peak = speedHistory.samples.max() ?? 0
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            statusDot(info.speed == "Unavailable" ? .gray : .green)

            Text("Speed")
                .font(.system(size: 13, weight: .regular, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.60))
                .frame(width: 96, alignment: .leading)

            Text(info.speed.isEmpty ? "Unavailable" : info.speed)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.95))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            if peak > 0 {
                Text(String(format: "peak %.1f Mbit/s", peak))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.75))
            }
        }
    }

    private var speedGraphRow: some View {
        let samples = speedHistory.samples
        let peak = samples.max() ?? 0
        return HStack(alignment: .center, spacing: 0) {
            statusDotSpacer

            if samples.count > 1 {
                SpeedSparkline(samples: samples, peak: peak)
                    .frame(height: 40)
                    .frame(maxWidth: .infinity)
            } else {
                Text("collecting…")
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.45))
                Spacer(minLength: 0)
            }
        }
    }

    private func statusDot(_ color: Color) -> some View {
        ZStack {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
        }
        .frame(width: 12, height: 12)
    }

    private func hudRow(
        label: String,
        value: String,
        hasDot: Bool = false,
        dotColor: Color = .green
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if hasDot && value != "--" {
                statusDot(dotColor)
            } else {
                statusDotSpacer
            }

            Text(label)
                .font(.system(size: 13, weight: .regular, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.60))
                .frame(width: 96, alignment: .leading)

            Text(value)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.95))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 0)
        }
    }

}
