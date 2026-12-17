import Foundation
import AVFoundation

/// Locates bundled digital-silence compressed samples and optional operator-provided Blu-ray
/// elementary streams placed in `Documents/Samples/`.
public enum SampleCatalog {

    public struct LoadedSample: Sendable {
        public let codec: TargetBitstreamCodec
        public let fileName: String
        public let source: String
        public let data: Data
        public let isDigitalSilenceFixture: Bool
    }

    public struct ExperimentalFixtureDescriptor: Codable, Sendable {
        public let fileName: String
        public let sourceLabel: String
        public let isGenuineHDOrAtmos: Bool
        public let bitstreamSummary: String
        public let isDigitalSilenceFixture: Bool
    }

    public struct LoadedExperimentalFixture: Sendable {
        public let descriptor: ExperimentalFixtureDescriptor
        public let data: Data
    }

    /// Directories scanned for operator-provided Blu-ray elementary extracts (`.thd`, `.dtshd`, `.dts`).
    public static func operatorSampleDirectories() -> [URL] {
        var dirs: [URL] = []
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            dirs.append(docs.appendingPathComponent("Samples", isDirectory: true))
        }
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            dirs.append(caches.appendingPathComponent("HDMIBitstreamProbe/Samples", isDirectory: true))
        }
        return dirs
    }

    /// Loads the richest available TrueHD fixture for Experimental AVR testing:
    /// prefers genuine operator `truehd_atmos.thd` / `truehd.thd` (verifying major sync header),
    /// falling back to the bundled TrueHD 5.1 fixture with transparent labeling.
    public static func loadExperimentalTrueHD(preferAudibleTone: Bool) -> LoadedExperimentalFixture? {
        for (fileName, _) in [("truehd_atmos.thd", true), ("truehd.thd", false)] {
            if let (url, data) = findOperatorFile(named: fileName) {
                let (hasAtmos, summary) = inspectTrueHDBitstream(data)
                return LoadedExperimentalFixture(
                    descriptor: ExperimentalFixtureDescriptor(
                        fileName: fileName,
                        sourceLabel: "operator (\(url.deletingLastPathComponent().lastPathComponent))",
                        isGenuineHDOrAtmos: hasAtmos,
                        bitstreamSummary: summary,
                        isDigitalSilenceFixture: false
                    ),
                    data: data
                )
            }
        }
        guard let bundled = loadSample(
            for: .trueHD,
            allowBundledFallback: true,
            preferAudibleTone: preferAudibleTone,
            bundledOnly: true,
            requireSilentFixture: !preferAudibleTone
        ) else { return nil }
        let (hasAtmos, summary) = inspectTrueHDBitstream(bundled.data)
        return LoadedExperimentalFixture(
            descriptor: ExperimentalFixtureDescriptor(
                fileName: bundled.fileName,
                sourceLabel: bundled.source,
                isGenuineHDOrAtmos: hasAtmos,
                bitstreamSummary: summary,
                isDigitalSilenceFixture: bundled.isDigitalSilenceFixture
            ),
            data: bundled.data
        )
    }

    /// Loads the richest available DTS / DTS-HD MA / DTS:X fixture for Experimental AVR testing:
    /// prefers genuine operator `dtsx.dtshd` / `dtshd_ma.dtshd` / `dts.dts` (verifying ExSS `0x64582025`),
    /// falling back to the bundled DTS Core 5.1 fixture with transparent labeling.
    public static func loadExperimentalDTS(preferHDExtension: Bool, preferAudibleTone: Bool) -> LoadedExperimentalFixture? {
        let operatorOrder = preferHDExtension
            ? ["dtsx.dtshd", "dtshd_ma.dtshd", "dts.dts"]
            : ["dts.dts", "dtshd_ma.dtshd", "dtsx.dtshd"]
        for fileName in operatorOrder {
            if let (url, data) = findOperatorFile(named: fileName) {
                let (hasExSS, summary) = inspectDTSBitstream(data)
                return LoadedExperimentalFixture(
                    descriptor: ExperimentalFixtureDescriptor(
                        fileName: fileName,
                        sourceLabel: "operator (\(url.deletingLastPathComponent().lastPathComponent))",
                        isGenuineHDOrAtmos: hasExSS,
                        bitstreamSummary: summary,
                        isDigitalSilenceFixture: false
                    ),
                    data: data
                )
            }
        }
        guard let bundled = loadSample(
            for: .dts,
            allowBundledFallback: true,
            preferAudibleTone: preferAudibleTone,
            bundledOnly: true,
            requireSilentFixture: !preferAudibleTone
        ) else { return nil }
        let (hasExSS, summary) = inspectDTSBitstream(bundled.data)
        return LoadedExperimentalFixture(
            descriptor: ExperimentalFixtureDescriptor(
                fileName: bundled.fileName,
                sourceLabel: bundled.source,
                isGenuineHDOrAtmos: hasExSS,
                bitstreamSummary: summary,
                isDigitalSilenceFixture: bundled.isDigitalSilenceFixture
            ),
            data: bundled.data
        )
    }

    /// Quick inventory string shown on the Experimental AVR UI card so testers immediately see
    /// whether genuine Blu-ray TrueHD Atmos / DTS-HD MA / DTS:X files were detected.
    public static func experimentalFixtureInventorySummary(preferAudibleTone: Bool) -> [String] {
        var lines: [String] = []
        if let thd = loadExperimentalTrueHD(preferAudibleTone: preferAudibleTone) {
            let d = thd.descriptor
            lines.append("TrueHD: \(d.fileName) [\(d.sourceLabel)] — \(d.bitstreamSummary)")
        } else {
            lines.append("TrueHD: missing")
        }
        if let dtsHD = loadExperimentalDTS(preferHDExtension: true, preferAudibleTone: preferAudibleTone) {
            let d = dtsHD.descriptor
            lines.append("DTS-HD/X: \(d.fileName) [\(d.sourceLabel)] — \(d.bitstreamSummary)")
        } else {
            lines.append("DTS-HD/X: missing")
        }
        return lines
    }

    private static func findOperatorFile(named fileName: String) -> (URL, Data)? {
        for dir in operatorSampleDirectories() {
            let url = dir.appendingPathComponent(fileName)
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                return (url, data)
            }
        }
        return nil
    }

    /// Inspects the first TrueHD major sync (`0xF8726FBA`) to report substream count & Atmos extension presence.
    public static func inspectTrueHDBitstream(_ data: Data) -> (isGenuineAtmos: Bool, summary: String) {
        guard let frames = try? ElementaryFrameParser.splitTrueHD(data), !frames.isEmpty else {
            return (false, "unparsed TrueHD")
        }
        for frame in frames.prefix(64) {
            let b = [UInt8](frame.data)
            if b.count >= 28, b[4] == 0xF8, b[5] == 0x72, b[6] == 0x6F, b[7] == 0xBA {
                let numSubstreams = Int(b[20] >> 4)
                let hasExtFlag = b.count > 29 ? (b[29] & 0x01) != 0 : false
                let isAtmos = numSubstreams >= 4
                let tag = isAtmos ? "genuine TrueHD Atmos (\(numSubstreams) substreams)" : "TrueHD core (\(numSubstreams) substreams, no Atmos 4th substream)"
                return (isAtmos, "\(tag), \(frame.sampleRate)Hz, \(frames.count) AUs\(hasExtFlag ? ", ext" : "")")
            }
        }
        return (false, "TrueHD \(frames[0].sampleRate)Hz (\(frames.count) AUs, no major sync inspected)")
    }

    /// Inspects DTS frames for the ExSS (`0x64582025`) extension substream used by DTS-HD MA / DTS:X.
    public static func inspectDTSBitstream(_ data: Data) -> (isGenuineHD: Bool, summary: String) {
        guard let frames = try? ElementaryFrameParser.splitDTS(data), !frames.isEmpty else {
            return (false, "unparsed DTS")
        }
        let first = frames[0]
        let coreSize = first.coreByteSize ?? first.data.count
        let hasHD = first.data.count > coreSize
        if hasHD {
            return (true, "genuine DTS-HD/DTS:X (core=\(coreSize)B + ExSS=\(first.data.count - coreSize)B, \(first.sampleRate)Hz, \(frames.count) frames)")
        }
        return (false, "DTS Core only (core=\(coreSize)B, no ExSS HD extension, \(first.sampleRate)Hz, \(frames.count) frames)")
    }

    /// Maps each codec to a fixture for that exact codec. `nil` means the bundle has no matching
    /// fixture; related core codecs are never substituted for Atmos, DTS-HD, or DTS:X.
    public static func fileCandidates(for codec: TargetBitstreamCodec, preferAudibleTone: Bool = false) -> (userOverride: String, bundled: String?) {
        switch codec {
        case .ac3:
            return ("ac3.ac3", preferAudibleTone ? "ac3_51_48k_tone.ac3" : "ac3_51_48k_silent.ac3")
        case .dts:
            return ("dts.dts", preferAudibleTone ? "dts_51_48k_tone.dts" : "dts_51_48k_silent.dts")
        case .eac3:
            return ("eac3.ec3", preferAudibleTone ? "eac3_51_48k_tone.ec3" : "eac3_51_48k_silent.ec3")
        case .eac3Atmos:
            return ("eac3_atmos.ec3", preferAudibleTone ? nil : "eac3_joc_atmos_silent.ec3")
        case .trueHD:
            return ("truehd.thd", preferAudibleTone ? "truehd_51_48k_tone.thd" : "truehd_51_48k_silent.thd")
        case .trueHDAtmos:
            return ("truehd_atmos.thd", nil)
        case .dtsHDMA:
            return ("dtshd_ma.dtshd", nil)
        case .dtsX:
            return ("dtsx.dtshd", nil)
        }
    }

    public static func loadSample(
        for codec: TargetBitstreamCodec,
        allowBundledFallback: Bool = true,
        preferAudibleTone: Bool = false,
        bundledOnly: Bool = false,
        requireSilentFixture: Bool = false
    ) -> LoadedSample? {
        let names = fileCandidates(for: codec, preferAudibleTone: preferAudibleTone)
        let silentOnly = requireSilentFixture || !preferAudibleTone
        let requireBundledFixture = bundledOnly || silentOnly

        // Operator files are intentionally excluded from silent and automated runs because their
        // codec, channel layout, and silence cannot be verified from the filename.
        if !requireBundledFixture,
           let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let userURL = docs.appendingPathComponent("Samples").appendingPathComponent(names.userOverride)
            if let data = try? Data(contentsOf: userURL), !data.isEmpty {
                return LoadedSample(
                    codec: codec,
                    fileName: names.userOverride,
                    source: "operator file (Documents/Samples)",
                    data: data,
                    isDigitalSilenceFixture: false
                )
            }
        }

        // 2. Fall back to bundled fixture (SwiftPM Bundle.module or Host app Bundle.main)
        guard allowBundledFallback, let bundledName = names.bundled else { return nil }
        if let url = locateBundledResource(named: bundledName),
           let data = try? Data(contentsOf: url), !data.isEmpty {
            let isSilent = bundledName.contains("_silent.")
            if silentOnly && !isSilent { return nil }
            return LoadedSample(
                codec: codec,
                fileName: bundledName,
                source: isSilent ? "bundled silent fixture" : "bundled quiet-tone fixture",
                data: data,
                isDigitalSilenceFixture: isSilent
            )
        }
        return nil
    }

    public static func locateBundledResource(named fileName: String) -> URL? {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension

        var candidateBundles: [Bundle] = [Bundle.main]
        #if SWIFT_PACKAGE
        candidateBundles.insert(Bundle.module, at: 0)
        #endif

        for bundle in candidateBundles {
            if let url = bundle.url(forResource: base, withExtension: ext, subdirectory: "Samples") {
                return url
            }
            if let url = bundle.url(forResource: base, withExtension: ext, subdirectory: "Resources/Samples") {
                return url
            }
            if let url = bundle.url(forResource: base, withExtension: ext) {
                return url
            }
        }
        return nil
    }
}

/// Optional companion activator mirroring AetherEngine's `AtmosOutputActivator` (loops bundled
/// `silent-atmos.mp4` via `AVQueuePlayer` + `AVPlayerLooper`) to observe tvOS 27's 32-channel /
/// Dolby MAT HDMI route state during probe experiments.
@MainActor
public final class ProbeAtmosRouteActivator {
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var runGuard: ProbeRunGuard?
    private var guardMonitor: Task<Void, Never>?

    public private(set) var isActive: Bool = false

    public init() {}

    @discardableResult
    public func start() -> Bool {
        guard !isActive else { return true }
        let routeBeforeActivation = AudioRouteInspector.currentSnapshot()
        guard isHDMIOutput(routeBeforeActivation) else { return false }
        let routeIdentityBeforeActivation = AudioRouteInspector.currentOutputRouteIdentity()
        _ = AudioRouteInspector.configurePlaybackSession(longFormAudio: false, supportsMultichannel: true)
        let routeAfterActivation = AudioRouteInspector.currentSnapshot()
        guard isHDMIOutput(routeAfterActivation),
              AudioRouteInspector.currentOutputRouteIdentity() == routeIdentityBeforeActivation else { return false }
        let runGuard = ProbeRunGuard()
        guard runGuard.checkHDMI() else { return false }
        guard let url = SampleCatalog.locateBundledResource(named: "silent-atmos.mp4") else {
            return false
        }
        let item = AVPlayerItem(url: url)
        let queuePlayer = AVQueuePlayer()
        queuePlayer.isMuted = false
        queuePlayer.volume = 1.0
        let playerLooper = AVPlayerLooper(player: queuePlayer, templateItem: item)
        queuePlayer.play()
        self.player = queuePlayer
        self.looper = playerLooper
        self.runGuard = runGuard
        self.isActive = true
        guardMonitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, let runGuard = self.runGuard else { return }
                if !runGuard.checkHDMI() {
                    self.stop()
                    return
                }
            }
        }
        return true
    }

    public func stop() {
        guardMonitor?.cancel()
        guardMonitor = nil
        runGuard = nil
        looper?.disableLooping()
        looper = nil
        player?.pause()
        player?.removeAllItems()
        player = nil
        isActive = false
    }

    private func isHDMIOutput(_ route: RouteSnapshot) -> Bool {
        !route.ports.isEmpty && route.ports.allSatisfy {
            $0.portType.caseInsensitiveCompare("HDMI") == .orderedSame
                || $0.portType.caseInsensitiveCompare("HDMIOutput") == .orderedSame
        }
    }
}
