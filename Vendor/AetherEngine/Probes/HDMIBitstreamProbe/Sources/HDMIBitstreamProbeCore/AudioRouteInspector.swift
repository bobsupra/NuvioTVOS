import Foundation
import AVFoundation
import AudioToolbox
import CoreAudioTypes

/// Snapshot of the active audio route and hardware parameters (safe, produces zero audio).
public struct RouteSnapshot: Codable, Sendable {
    public let timestampISO8601: String
    public let platform: String
    public let osVersion: String
    public let sampleRate: Double
    public let preferredSampleRate: Double
    public let outputChannels: Int
    public let preferredOutputChannels: Int
    public let maxOutputChannels: Int
    public let outputLatencyMs: Double
    public let ioBufferDurationMs: Double
    public let renderingMode: String
    public let supportsMultichannelContent: Bool
    public let outputVolume: Float
    public let ports: [PortSnapshot]
    public let supportedOutputChannelLayoutTags: [String]

    public struct PortSnapshot: Codable, Sendable {
        public let portType: String
        public let channelCount: Int
        public let channelLabels: [String]
        public let isSpatialAudioEnabled: Bool
    }

    public var oneLineSummary: String {
        let portStr = ports.map { "\($0.portType)[ch=\($0.channelCount),spatial=\($0.isSpatialAudioEnabled)]" }.joined(separator: ",")
        return "sr=\(Int(sampleRate))Hz(pref=\(Int(preferredSampleRate))) out=\(outputChannels) pref=\(preferredOutputChannels) max=\(maxOutputChannels) mode=\(renderingMode) mc=\(supportsMultichannelContent) lat=\(String(format: "%.1f", outputLatencyMs))ms io=\(String(format: "%.1f", ioBufferDurationMs))ms ports=[\(portStr)]"
    }
}

public struct SampleRateProbeEntry: Codable, Sendable {
    public let requestedHz: Double
    public let actualHz: Double
    public let accepted: Bool
    public let errorDescription: String?
    public let outputChannels: Int
    public let maxOutputChannels: Int
    public let renderingMode: String
}

public struct ChannelCountProbeEntry: Codable, Sendable {
    public let requestedChannels: Int
    public let actualChannels: Int
    public let maxChannels: Int
    public let accepted: Bool
    public let errorDescription: String?
    public let sampleRateHz: Double
    public let renderingMode: String
}

public struct AudioFormatPropertyEntry: Codable, Sendable {
    public let formatIDFourCC: String
    public let label: String
    public let formatInfoStatus: Int32
    public let formatInfoStatusText: String
    public let inDecodeFormatIDs: Bool
    public let inEncodeFormatIDs: Bool
}

public struct OutputAudioUnitAvailability: Codable, Sendable {
    public let subtypeFourCC: String
    public let name: String
    public let available: Bool
}

public struct CapabilityAuditReport: Codable, Sendable {
    public let initialRoute: RouteSnapshot
    public let sampleRateMatrix: [SampleRateProbeEntry]
    public let channelCountMatrix: [ChannelCountProbeEntry]
    public let formatPropertyMatrix: [AudioFormatPropertyEntry]
    public let outputAudioUnits: [OutputAudioUnitAvailability]
    public let allDecodeFormatIDs: [String]
}

/// Inspects tvOS / iOS / macOS audio session routing, sample rate & channel negotiation,
/// AudioFormat decoder registries, and AudioUnit output subtype availability without emitting audio.
public enum AudioRouteInspector {

    public static func currentSnapshot() -> RouteSnapshot {
        let now = ISO8601DateFormatter().string(from: Date())
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        #if os(tvOS)
        let platform = "tvOS"
        #elseif os(iOS)
        let platform = "iOS"
        #elseif os(macOS)
        let platform = "macOS"
        #else
        let platform = "unknown"
        #endif

        #if os(tvOS) || os(iOS)
        let session = AVAudioSession.sharedInstance()
        let ports: [RouteSnapshot.PortSnapshot] = session.currentRoute.outputs.map { port in
            let labels = (port.channels ?? []).map { ch in
                String(format: "0x%X", ch.channelLabel)
            }
            return RouteSnapshot.PortSnapshot(
                portType: port.portType.rawValue,
                channelCount: port.channels?.count ?? 0,
                channelLabels: labels,
                isSpatialAudioEnabled: port.isSpatialAudioEnabled
            )
        }
        let renderingMode: String
        if #available(tvOS 17.2, iOS 17.2, *) {
            switch session.renderingMode {
            case .notApplicable: renderingMode = "notApplicable"
            case .monoStereo: renderingMode = "monoStereo"
            case .surround: renderingMode = "surround"
            case .spatialAudio: renderingMode = "spatialAudio"
            case .dolbyAudio: renderingMode = "dolbyAudio"
            case .dolbyAtmos: renderingMode = "dolbyAtmos"
            @unknown default: renderingMode = "raw(\(session.renderingMode.rawValue))"
            }
        } else {
            renderingMode = "unavailable(<17.2)"
        }

        var layoutTags: [String] = []
        if #available(tvOS 17.2, iOS 17.2, *) {
            layoutTags = session.supportedOutputChannelLayouts.map { layout in
                let tag = layout.layoutTag
                return String(format: "0x%08X(ch=%u)", tag, layout.channelCount)
            }
        }

        return RouteSnapshot(
            timestampISO8601: now,
            platform: platform,
            osVersion: osVer,
            sampleRate: session.sampleRate,
            preferredSampleRate: session.preferredSampleRate,
            outputChannels: session.outputNumberOfChannels,
            preferredOutputChannels: session.preferredOutputNumberOfChannels,
            maxOutputChannels: session.maximumOutputNumberOfChannels,
            outputLatencyMs: session.outputLatency * 1000.0,
            ioBufferDurationMs: session.ioBufferDuration * 1000.0,
            renderingMode: renderingMode,
            supportsMultichannelContent: session.supportsMultichannelContent,
            outputVolume: session.outputVolume,
            ports: ports,
            supportedOutputChannelLayoutTags: layoutTags
        )
        #else
        return RouteSnapshot(
            timestampISO8601: now,
            platform: platform,
            osVersion: osVer,
            sampleRate: 48_000,
            preferredSampleRate: 0,
            outputChannels: 2,
            preferredOutputChannels: 0,
            maxOutputChannels: 2,
            outputLatencyMs: 0,
            ioBufferDurationMs: 0,
            renderingMode: "n/a(macOS)",
            supportsMultichannelContent: true,
            outputVolume: 1.0,
            ports: [],
            supportedOutputChannelLayoutTags: []
        )
        #endif
    }

    /// Returns a stable in-memory identity for the current physical output endpoints.
    /// This value is deliberately not included in the serializable route snapshot.
    public static func currentOutputRouteIdentity() -> String {
        #if os(tvOS) || os(iOS)
        return AVAudioSession.sharedInstance().currentRoute.outputs
            .map { $0.uid.isEmpty ? $0.portType.rawValue : $0.uid }
            .sorted()
            .joined(separator: "|")
        #else
        return ""
        #endif
    }

    /// Configures `AVAudioSession` for HDMI movie playback with multichannel content enabled.
    @discardableResult
    public static func configurePlaybackSession(
        longFormAudio: Bool = false,
        supportsMultichannel: Bool = true,
        preferredSampleRate: Double? = nil,
        preferredChannels: Int? = nil
    ) -> [String] {
        var logs: [String] = []
        #if os(tvOS) || os(iOS)
        let session = AVAudioSession.sharedInstance()
        let policy: AVAudioSession.RouteSharingPolicy = longFormAudio ? .longFormAudio : .default
        do {
            try session.setCategory(.playback, mode: .moviePlayback, policy: policy, options: [])
        } catch {
            logs.append("setCategory error: \(error.localizedDescription)")
        }
        do {
            try session.setSupportsMultichannelContent(supportsMultichannel)
        } catch {
            logs.append("setSupportsMultichannelContent(\(supportsMultichannel)) error: \(error.localizedDescription)")
        }
        do {
            try session.setActive(true)
        } catch {
            logs.append("setActive(true) error: \(error.localizedDescription)")
        }
        if let sr = preferredSampleRate {
            do {
                try session.setPreferredSampleRate(sr)
            } catch {
                logs.append("setPreferredSampleRate(\(sr)) error: \(error.localizedDescription)")
            }
        }
        if let ch = preferredChannels {
            do {
                try session.setPreferredOutputNumberOfChannels(ch)
            } catch {
                logs.append("setPreferredOutputNumberOfChannels(\(ch)) error: \(error.localizedDescription)")
            }
        }
        #endif
        return logs
    }

    /// Changes preferred rate/channel values without changing category or activation state.
    /// Capability probes use this after the runner has activated the default playback session.
    @discardableResult
    public static func configurePlaybackPreferences(
        preferredSampleRate: Double? = nil,
        preferredChannels: Int? = nil
    ) -> [String] {
        var logs: [String] = []
        #if os(tvOS) || os(iOS)
        let session = AVAudioSession.sharedInstance()
        if let sampleRate = preferredSampleRate {
            do {
                try session.setPreferredSampleRate(sampleRate)
            } catch {
                logs.append("setPreferredSampleRate(\(sampleRate)) error: \(error.localizedDescription)")
            }
        }
        if let channels = preferredChannels {
            do {
                try session.setPreferredOutputNumberOfChannels(channels)
            } catch {
                logs.append("setPreferredOutputNumberOfChannels(\(channels)) error: \(error.localizedDescription)")
            }
        }
        #endif
        return logs
    }

    /// Runs the complete zero-audio capability audit (Arm 0).
    public static func runCapabilityAudit(runGuard: ProbeRunGuard? = nil) -> CapabilityAuditReport {
        let activeRunGuard = runGuard ?? ProbeRunGuard()
        let initial = currentSnapshot()

        // 1. Sample rate negotiation matrix (44.1 kHz through 768 kHz)
        let requestedRates: [Double] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 384_000, 768_000]
        var rateEntries: [SampleRateProbeEntry] = []
        #if os(tvOS) || os(iOS)
        let session = AVAudioSession.sharedInstance()
        for (index, rate) in requestedRates.enumerated() {
            guard activeRunGuard.checkHDMI() else {
                let reason = activeRunGuard.stopReason ?? "HDMI route guard stopped capability discovery."
                for skippedRate in requestedRates[index...] {
                    let snap = currentSnapshot()
                    rateEntries.append(SampleRateProbeEntry(
                        requestedHz: skippedRate,
                        actualHz: snap.sampleRate,
                        accepted: false,
                        errorDescription: "SKIPPED: \(reason)",
                        outputChannels: snap.outputChannels,
                        maxOutputChannels: snap.maxOutputChannels,
                        renderingMode: snap.renderingMode
                    ))
                }
                break
            }
            var errMsg: String?
            do {
                try session.setPreferredSampleRate(rate)
            } catch {
                errMsg = error.localizedDescription
            }
            let snap = currentSnapshot()
            let routeSafe = activeRunGuard.checkHDMI()
            if !routeSafe, errMsg == nil {
                errMsg = activeRunGuard.stopReason ?? "Audio route guard stopped capability discovery."
            }
            let accepted = routeSafe && errMsg == nil && abs(snap.sampleRate - rate) < 1.0
            rateEntries.append(SampleRateProbeEntry(
                requestedHz: rate,
                actualHz: snap.sampleRate,
                accepted: accepted,
                errorDescription: errMsg,
                outputChannels: snap.outputChannels,
                maxOutputChannels: snap.maxOutputChannels,
                renderingMode: snap.renderingMode
            ))
        }
        // Reset preferred sample rate to 48 kHz baseline
        if activeRunGuard.checkHDMI() {
            try? session.setPreferredSampleRate(48_000)
        }
        #endif

        // 2. Channel count negotiation matrix (including 8ch, 12ch, 16ch, 32ch HDMI routes)
        let requestedChannels = [2, 6, 8, 12, 16, 32]
        var chEntries: [ChannelCountProbeEntry] = []
        #if os(tvOS) || os(iOS)
        for (index, ch) in requestedChannels.enumerated() {
            guard activeRunGuard.checkHDMI() else {
                let reason = activeRunGuard.stopReason ?? "HDMI route guard stopped capability discovery."
                for skippedChannels in requestedChannels[index...] {
                    let snap = currentSnapshot()
                    chEntries.append(ChannelCountProbeEntry(
                        requestedChannels: skippedChannels,
                        actualChannels: snap.outputChannels,
                        maxChannels: snap.maxOutputChannels,
                        accepted: false,
                        errorDescription: "SKIPPED: \(reason)",
                        sampleRateHz: snap.sampleRate,
                        renderingMode: snap.renderingMode
                    ))
                }
                break
            }
            var errMsg: String?
            do {
                try session.setPreferredOutputNumberOfChannels(ch)
            } catch {
                errMsg = error.localizedDescription
            }
            let snap = currentSnapshot()
            let routeSafe = activeRunGuard.checkHDMI()
            if !routeSafe, errMsg == nil {
                errMsg = activeRunGuard.stopReason ?? "Audio route guard stopped capability discovery."
            }
            chEntries.append(ChannelCountProbeEntry(
                requestedChannels: ch,
                actualChannels: snap.outputChannels,
                maxChannels: snap.maxOutputChannels,
                accepted: routeSafe && errMsg == nil && snap.outputChannels == ch,
                errorDescription: errMsg,
                sampleRateHz: snap.sampleRate,
                renderingMode: snap.renderingMode
            ))
        }
        // Restore "no preference" (0) so we do not leave the route pinned
        if activeRunGuard.checkHDMI() {
            try? session.setPreferredOutputNumberOfChannels(0)
        }
        #endif

        // 3. AudioFormat registry audit
        let canContinueDiscovery = activeRunGuard.checkHDMI()
        let decodeIDs = canContinueDiscovery ? queryFormatIDList(kAudioFormatProperty_DecodeFormatIDs) : []
        let encodeIDs = canContinueDiscovery ? queryFormatIDList(kAudioFormatProperty_EncodeFormatIDs) : []
        let decodeSet = Set(decodeIDs)
        let encodeSet = Set(encodeIDs)

        let formatEntries: [AudioFormatPropertyEntry] = canContinueDiscovery ? ProbedFormatCandidate.negotiationMatrix.map { cand in
            var asbd = cand.asbd
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            let status = AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &size, &asbd)
            return AudioFormatPropertyEntry(
                formatIDFourCC: cand.formatIDFourCC,
                label: cand.label,
                formatInfoStatus: status,
                formatInfoStatusText: FourCC.formatOSStatus(status),
                inDecodeFormatIDs: decodeSet.contains(cand.formatID),
                inEncodeFormatIDs: encodeSet.contains(cand.formatID)
            )
        } : []

        // 4. AudioUnit output subtype availability
        let unitChecks: [(UInt32, String)] = [
            (FourCC.make("rioc"), "kAudioUnitSubType_RemoteIO"),
            (FourCC.make("vpio"), "kAudioUnitSubType_VoiceProcessingIO"),
            (FourCC.make("genr"), "kAudioUnitSubType_GenericOutput"),
            (FourCC.make("ahal"), "kAudioUnitSubType_HALOutput (macOS-only)"),
            (FourCC.make("def "), "kAudioUnitSubType_DefaultOutput (macOS-only)"),
        ]
        let unitResults: [OutputAudioUnitAvailability] = canContinueDiscovery ? unitChecks.map { subtype, name in
            var desc = AudioComponentDescription(
                componentType: kAudioUnitType_Output,
                componentSubType: subtype,
                componentManufacturer: kAudioUnitManufacturer_Apple,
                componentFlags: 0,
                componentFlagsMask: 0
            )
            let comp = AudioComponentFindNext(nil, &desc)
            return OutputAudioUnitAvailability(
                subtypeFourCC: FourCC.string(subtype),
                name: name,
                available: comp != nil
            )
        } : []

        return CapabilityAuditReport(
            initialRoute: initial,
            sampleRateMatrix: rateEntries,
            channelCountMatrix: chEntries,
            formatPropertyMatrix: formatEntries,
            outputAudioUnits: unitResults,
            allDecodeFormatIDs: decodeIDs.map(FourCC.string).sorted()
        )
    }

    private static func queryFormatIDList(_ propertyID: AudioFormatPropertyID) -> [UInt32] {
        var size: UInt32 = 0
        let sizeStatus = AudioFormatGetPropertyInfo(propertyID, 0, nil, &size)
        guard sizeStatus == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<UInt32>.size
        var values = [UInt32](repeating: 0, count: count)
        let getStatus = AudioFormatGetProperty(propertyID, 0, nil, &size, &values)
        guard getStatus == noErr else { return [] }
        return values
    }
}
