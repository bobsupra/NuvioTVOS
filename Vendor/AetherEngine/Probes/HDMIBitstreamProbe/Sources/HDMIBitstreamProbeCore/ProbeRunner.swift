import Foundation
import AudioToolbox
import CoreAudioTypes

/// Complete serializable report emitted by `ProbeRunner`.
public struct FullProbeReport: Codable, Sendable {
    public let generatedAtISO8601: String
    public let capabilityAudit: CapabilityAuditReport
    public let discoverySkipReason: String?
    public let remoteIOHardwareFormats: [OutputUnitHardwareProbe]
    public let audioQueueNegotiation: [ExperimentOutcome]
    public let sampleBufferRendererNegotiation: [ExperimentOutcome]
    public let remoteIOCompressedNegotiation: [ExperimentOutcome]
    public let playbackExperiments: [ExperimentOutcome]
}

/// Coordinates all non-destructive negotiation probes (Arm 0..3) and interactive per-codec
/// playback experiments (AC-3, DTS, E-AC-3, E-AC-3 Atmos, TrueHD / Atmos, DTS-HD MA, DTS:X).
public final class ProbeRunner: @unchecked Sendable {
    private let audioQueueExp = AudioQueueExperiment()
    private let sbrExp = SampleBufferRendererExperiment()
    private let remoteIOExp = RemoteIOExperiment()

    public init() {}

    /// Runs the full safe negotiation & capability matrix (zero PCM-carrier noise risk).
    public func runSafeDiscoveryMatrix() -> FullProbeReport {
        let initialRoute = AudioRouteInspector.currentSnapshot()
        guard isHDMIOutput(initialRoute) else {
            let report = makeSkippedDiscoveryReport(initialRoute: initialRoute, reason: "Active output route is not HDMI.")
            emitReportSummary(report)
            saveReportJSON(report)
            return report
        }
        let initialRouteIdentity = AudioRouteInspector.currentOutputRouteIdentity()
        _ = AudioRouteInspector.configurePlaybackSession(longFormAudio: false, supportsMultichannel: true)
        let activatedRoute = AudioRouteInspector.currentSnapshot()
        let runGuard = ProbeRunGuard()
        let report: FullProbeReport
        if !isHDMIOutput(activatedRoute) || AudioRouteInspector.currentOutputRouteIdentity() != initialRouteIdentity {
            report = makeSkippedDiscoveryReport(initialRoute: activatedRoute, reason: "Output route changed during default session activation.")
        } else {
            report = performDiscovery(runGuard: runGuard)
        }
        emitReportSummary(report)
        saveReportJSON(report)
        return report
    }

    private func isHDMIOutput(_ route: RouteSnapshot) -> Bool {
        !route.ports.isEmpty && route.ports.allSatisfy {
            $0.portType.caseInsensitiveCompare("HDMI") == .orderedSame
                || $0.portType.caseInsensitiveCompare("HDMIOutput") == .orderedSame
        }
    }

    /// Performs capability inspection only after the active route has passed the HDMI safety gate.
    /// The guard is shared with playback so media-service resets and physical route changes during
    /// discovery prevent later playback in the same suite.
    private func performDiscovery(runGuard: ProbeRunGuard) -> FullProbeReport {
        guard runGuard.checkHDMI() else {
            return makeSkippedDiscoveryReport(
                initialRoute: AudioRouteInspector.currentSnapshot(),
                reason: runGuard.stopReason ?? "Active output route is not HDMI."
            )
        }

        let audit = AudioRouteInspector.runCapabilityAudit(runGuard: runGuard)
        guard runGuard.checkHDMI() else {
            return makeDiscoveryReport(
                audit: audit,
                discoverySkipReason: runGuard.stopReason ?? "The audio route changed during capability discovery."
            )
        }

        let hwFormats = remoteIOExp.probeHardwareStreamFormats(runGuard: runGuard)
        let aqMatrix = runGuard.checkHDMI() ? audioQueueExp.probeNegotiationMatrix(runGuard: runGuard) : []
        let sampleBursts = buildDiscoveryPayloads()
        let sbrMatrix = runGuard.checkHDMI()
            ? sbrExp.probeNegotiationMatrix(sampleBurstsByFormatID: sampleBursts, runGuard: runGuard)
            : []
        let auCompressed = runGuard.checkHDMI() ? remoteIOExp.probeCompressedFormatAcceptance(runGuard: runGuard) : []

        let reason = runGuard.checkHDMI() ? nil : (runGuard.stopReason ?? "The audio route changed during discovery.")
        return makeDiscoveryReport(
            audit: audit,
            discoverySkipReason: reason,
            remoteIOHardwareFormats: hwFormats,
            audioQueueNegotiation: aqMatrix,
            sampleBufferRendererNegotiation: sbrMatrix,
            remoteIOCompressedNegotiation: auCompressed
        )
    }

    private func buildDiscoveryPayloads() -> [UInt32: Data] {
        var payloads: [UInt32: Data] = [:]
        let packetizer = IEC61937Packetizer()

        if let sample = SampleCatalog.loadSample(
            for: .ac3, preferAudibleTone: false, bundledOnly: true, requireSilentFixture: true
        ),
           let frames = try? ElementaryFrameParser.splitAC3(sample.data),
           let frame = frames.first,
           frame.sampleRate == 48_000,
           frame.samplesPerFrame == 1_536 {
            payloads[kAudioFormatAC3] = frame.data
            if let burst = try? packetizer.packetizeAC3(frame.data),
               burst.carrierSampleRate == 48_000,
               burst.periodBytes == 6_144,
               burst.data.count == 6_144 {
                payloads[kAudioFormat60958AC3] = burst.data
            }
        }

        if let sample = SampleCatalog.loadSample(
            for: .eac3, preferAudibleTone: false, bundledOnly: true, requireSilentFixture: true
        ),
           let frames = try? ElementaryFrameParser.splitEAC3(sample.data),
           let frame = frames.first,
           frame.sampleRate == 48_000,
           frame.samplesPerFrame == 1_536 {
            payloads[kAudioFormatEnhancedAC3] = frame.data
            let eac3Packetizer = IEC61937Packetizer()
            for frame in frames {
                if let burst = try? eac3Packetizer.packetizeEAC3(frame.data),
                   burst.carrierSampleRate == 192_000,
                   burst.periodBytes == 24_576,
                   burst.data.count == 24_576 {
                    payloads[FourCC.make("cec3")] = burst.data
                    break
                }
            }
        }

        if let sample = SampleCatalog.loadSample(
            for: .eac3Atmos, preferAudibleTone: false, bundledOnly: true, requireSilentFixture: true
        ),
           let frames = try? ElementaryFrameParser.splitEAC3(sample.data) {
            let eac3Packetizer = IEC61937Packetizer()
            for frame in frames {
                if let burst = try? eac3Packetizer.packetizeEAC3(frame.data),
                   burst.carrierSampleRate == 192_000,
                   burst.periodBytes == 24_576,
                   burst.data.count == 24_576 {
                    payloads[FourCC.make("cc+3")] = burst.data
                    break
                }
            }
        }

        if let sample = SampleCatalog.loadSample(
            for: .trueHD, preferAudibleTone: false, bundledOnly: true, requireSilentFixture: true
        ),
           let frames = try? ElementaryFrameParser.splitTrueHD(sample.data) {
            let trueHDPacketizer = IEC61937Packetizer()
            for frame in frames {
                if let burst = try? trueHDPacketizer.packetizeTrueHD(frame.data).first,
                   burst.carrierSampleRate == 768_000,
                   burst.periodBytes == 61_440,
                   burst.data.count == 61_440 {
                    payloads[FourCC.make("mtct")] = burst.data
                    break
                }
            }
        }

        return payloads
    }

    private func makeSkippedDiscoveryReport(initialRoute: RouteSnapshot, reason: String) -> FullProbeReport {
        let emptyAudit = CapabilityAuditReport(
            initialRoute: initialRoute,
            sampleRateMatrix: [],
            channelCountMatrix: [],
            formatPropertyMatrix: [],
            outputAudioUnits: [],
            allDecodeFormatIDs: []
        )
        return makeDiscoveryReport(audit: emptyAudit, discoverySkipReason: reason)
    }

    private func makeDiscoveryReport(
        audit: CapabilityAuditReport,
        discoverySkipReason: String?,
        remoteIOHardwareFormats: [OutputUnitHardwareProbe] = [],
        audioQueueNegotiation: [ExperimentOutcome] = [],
        sampleBufferRendererNegotiation: [ExperimentOutcome] = [],
        remoteIOCompressedNegotiation: [ExperimentOutcome] = []
    ) -> FullProbeReport {
        FullProbeReport(
            generatedAtISO8601: ISO8601DateFormatter().string(from: Date()),
            capabilityAudit: audit,
            discoverySkipReason: discoverySkipReason,
            remoteIOHardwareFormats: remoteIOHardwareFormats,
            audioQueueNegotiation: audioQueueNegotiation,
            sampleBufferRendererNegotiation: sampleBufferRendererNegotiation,
            remoteIOCompressedNegotiation: remoteIOCompressedNegotiation,
            playbackExperiments: []
        )
    }

    /// Runs a single codec experiment across the requested transport mode.
    public enum TransportStrategy: String, CaseIterable, Sendable {
        case audioQueueCompressedFourCC = "AudioQueue (Compressed FourCC)"
        case sampleBufferCompressedFourCC = "AVSampleBufferAudioRenderer (Compressed FourCC)"
        case remoteIOPCMCarrier16Bit = "RemoteIO Bit-Exact Int16 PCM Carrier (OPT-IN)"
        case audioQueuePCMCarrier16Bit = "AudioQueue Bit-Exact Int16 PCM Carrier (OPT-IN)"
    }

    public func runCodecExperiment(
        codec: TargetBitstreamCodec,
        strategy: TransportStrategy,
        durationSeconds: Double = 4.0,
        preferAudibleTone: Bool = false,
        policy: ProbeSafetyPolicy = .safeDefault
    ) -> ExperimentOutcome {
        let isPCMCarrier = strategy == .remoteIOPCMCarrier16Bit || strategy == .audioQueuePCMCarrier16Bit
        if isPCMCarrier && !policy.allowPCMCarrierIEC61937 {
            return ExperimentOutcome(
                id: "blocked_\(codec.rawValue)",
                backend: strategy.rawValue,
                codec: codec.displayName,
                requestedFormat: ASBDSnapshot(AudioStreamBasicDescription()),
                openStatus: kAudio_ParamError,
                routeBefore: "not inspected (PCM carrier opt-in required)",
                routeAfter: "not inspected (PCM carrier opt-in required)",
                softwarePlaybackSucceeded: false,
                abortReason: "PCM carrier opt-in required.",
                notes: ["SKIPPED: PCM carrier requires explicit opt-in and minimum receiver volume."]
            )
        }

        let routeBeforeActivation = AudioRouteInspector.currentSnapshot()
        let routeBefore = routeBeforeActivation.oneLineSummary

        guard isHDMIOutput(routeBeforeActivation) else {
            return skippedOutcome(
                id: "skipped_\(codec.rawValue)",
                codec: codec,
                backend: strategy.rawValue,
                routeBefore: routeBefore,
                reason: "Active output route is not HDMI."
            )
        }
        let routeIdentityBeforeActivation = AudioRouteInspector.currentOutputRouteIdentity()
        _ = AudioRouteInspector.configurePlaybackSession(longFormAudio: false, supportsMultichannel: true)
        let routeAfterActivation = AudioRouteInspector.currentSnapshot()
        let runGuard = ProbeRunGuard()
        guard isHDMIOutput(routeAfterActivation),
              AudioRouteInspector.currentOutputRouteIdentity() == routeIdentityBeforeActivation,
              runGuard.checkHDMI() else {
            return skippedOutcome(
                id: "skipped_\(codec.rawValue)",
                codec: codec,
                backend: strategy.rawValue,
                routeBefore: routeBefore,
                reason: runGuard.stopReason ?? "Output route changed during default session activation."
            )
        }

        guard codec != .trueHDAtmos, codec != .dtsHDMA, codec != .dtsX else {
            return skippedOutcome(
                id: "skipped_\(codec.rawValue)",
                codec: codec,
                backend: strategy.rawValue,
                routeBefore: routeBefore,
                reason: "No matching bundled TrueHD Atmos, DTS-HD MA, or DTS:X fixture and no safe mtc+ payload is available."
            )
        }

        let silentOnly = policy.requireSilentFixturesInAutomatedTests || !preferAudibleTone
        let useTone = preferAudibleTone && !silentOnly
        guard let sample = SampleCatalog.loadSample(
            for: codec,
            preferAudibleTone: useTone,
            bundledOnly: silentOnly,
            requireSilentFixture: silentOnly
        ) else {
            return skippedOutcome(
                id: "missing_\(codec.rawValue)",
                codec: codec,
                backend: strategy.rawValue,
                routeBefore: routeBefore,
                reason: "No exact \(useTone ? "bundled tone" : "bundled silent") fixture is available for \(codec.displayName)."
            )
        }

        if codec == .eac3Atmos && sample.fileName != "eac3_joc_atmos_silent.ec3" {
            return skippedOutcome(
                id: "skipped_\(codec.rawValue)",
                codec: codec,
                backend: strategy.rawValue,
                routeBefore: routeBefore,
                reason: "Atmos playback requires the bundled E-AC-3 JOC fixture; this source is not verified as JOC."
            )
        }

        let bursts: [IEC61937Burst]
        do {
            bursts = try buildIEC61937Bursts(for: codec, elementaryData: sample.data)
        } catch {
            return skippedOutcome(
                id: "parse_err_\(codec.rawValue)",
                codec: codec,
                backend: strategy.rawValue,
                routeBefore: routeBefore,
                reason: "Failed to parse/packetize \(sample.fileName): \(error.localizedDescription)"
            )
        }

        guard !bursts.isEmpty else {
            return skippedOutcome(
                id: "empty_bursts_\(codec.rawValue)",
                codec: codec,
                backend: strategy.rawValue,
                routeBefore: routeBefore,
                reason: "Packetizer emitted zero bursts for \(sample.fileName)."
            )
        }

        let burstDatas = bursts.map(\.data)
        let compressedPackets: [Data]
        if codec == .dts {
            guard let frames = try? ElementaryFrameParser.splitDTS(sample.data),
                  !frames.isEmpty,
                  frames.allSatisfy({ $0.sampleRate == 48_000 && $0.samplesPerFrame == 512 }) else {
                return skippedOutcome(
                    id: "skip_dts_format_\(codec.rawValue)",
                    codec: codec,
                    backend: strategy.rawValue,
                    routeBefore: routeBefore,
                    reason: "The bundled DTS core frames do not match the raw DTS decoder-control ASBD (48 kHz / 512 frames)."
                )
            }
            compressedPackets = frames.map(\.data)
        } else {
            compressedPackets = burstDatas
        }

        guard runGuard.checkHDMI() else {
            return skippedOutcome(
                id: "aborted_\(codec.rawValue)",
                codec: codec,
                backend: strategy.rawValue,
                routeBefore: routeBefore,
                reason: runGuard.stopReason ?? "The audio route changed before playback."
            )
        }

        let peakOccupancy = bursts.map(\.occupancyPercent).max() ?? 0
        let dtsFallbacks = bursts.filter(\.fellBackToDTSCore).count
        guard let preferredCandidate = preferredCompressedCandidate(for: codec) else {
            return skippedOutcome(
                id: "skip_format_\(codec.rawValue)",
                codec: codec,
                backend: strategy.rawValue,
                routeBefore: routeBefore,
                reason: "No ASBD matches this codec's supplied payload."
            )
        }

        let rawOutcome: ExperimentOutcome
        switch strategy {
        case .audioQueueCompressedFourCC:
            rawOutcome = audioQueueExp.runPlayback(
                id: "play_aq_\(codec.rawValue)",
                codecLabel: "\(codec == .dts ? "DTS Core raw decoder control" : "\(codec.displayName) IEC 61937 carrier") [\(sample.source)/\(sample.fileName)]",
                requestedASBD: preferredCandidate.asbd,
                bursts: compressedPackets,
                isCompressedVariablePacket: codec == .dts,
                durationSeconds: durationSeconds,
                policy: policy,
                runGuard: runGuard
            )

        case .sampleBufferCompressedFourCC:
            rawOutcome = sbrExp.runSubmission(
                id: "play_sbr_\(codec.rawValue)",
                codecLabel: "\(codec == .dts ? "DTS Core raw decoder control" : "\(codec.displayName) IEC 61937 carrier") [\(sample.source)/\(sample.fileName)]",
                asbd: preferredCandidate.asbd,
                packets: compressedPackets,
                framesPerPacket: Int(preferredCandidate.framesPerPacket),
                compressedPacket: true,
                disableSpatialization: false,
                playbackSeconds: durationSeconds,
                policy: policy,
                runGuard: runGuard
            )

        case .remoteIOPCMCarrier16Bit:
            let (sr, ch) = pcmCarrierGeometry(for: codec)
            rawOutcome = remoteIOExp.runBitExactPCMCarrierExperiment(
                id: "play_rio_pcm_\(codec.rawValue)",
                codecLabel: "\(codec.displayName) [\(sample.source)/\(sample.fileName)]",
                sampleRate: sr,
                channels: ch,
                nonMixableFlag: false,
                bursts: burstDatas,
                durationSeconds: durationSeconds,
                policy: policy,
                runGuard: runGuard
            )

        case .audioQueuePCMCarrier16Bit:
            let (sr, ch) = pcmCarrierGeometry(for: codec)
            let bpf = ch * 2
            let pcmASBD = AudioStreamBasicDescription(
                mSampleRate: sr,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: ProbedFormatCandidate.signedInt16PackedFlags,
                mBytesPerPacket: bpf,
                mFramesPerPacket: 1,
                mBytesPerFrame: bpf,
                mChannelsPerFrame: ch,
                mBitsPerChannel: 16,
                mReserved: 0
            )
            rawOutcome = audioQueueExp.runPlayback(
                id: "play_aq_pcm_\(codec.rawValue)",
                codecLabel: "\(codec.displayName) [\(sample.source)/\(sample.fileName)]",
                requestedASBD: pcmASBD,
                bursts: burstDatas,
                isCompressedVariablePacket: false,
                durationSeconds: durationSeconds,
                policy: policy,
                runGuard: runGuard
            )
        }

        var mergedNotes = rawOutcome.notes
        mergedNotes.append(String(format: "source=%@/%@ silentFixture=%@ bursts=%d peakOccupancy=%.1f%% dtsFallbacks=%d",
                                  sample.source, sample.fileName,
                                  sample.isDigitalSilenceFixture ? "true" : "false",
                                  bursts.count, peakOccupancy, dtsFallbacks))

        return ExperimentOutcome(
            id: rawOutcome.id,
            backend: rawOutcome.backend,
            codec: rawOutcome.codec,
            requestedFormat: rawOutcome.requestedFormat,
            negotiatedFormat: rawOutcome.negotiatedFormat,
            openStatus: rawOutcome.openStatus,
            startStatus: rawOutcome.startStatus,
            rendererError: rawOutcome.rendererError,
            routeBefore: rawOutcome.routeBefore,
            routeAfter: rawOutcome.routeAfter,
            packetsSubmitted: rawOutcome.packetsSubmitted,
            burstsCompleted: rawOutcome.burstsCompleted,
            underruns: rawOutcome.underruns,
            peakBurstOccupancyPercent: peakOccupancy,
            carrierBitrateMbps: rawOutcome.carrierBitrateMbps,
            dtsCoreFallbackCount: dtsFallbacks,
            rendererStatus: rawOutcome.rendererStatus,
            syncTimeSeconds: rawOutcome.syncTimeSeconds,
            automaticFlushCount: rawOutcome.automaticFlushCount,
            softwarePlaybackSucceeded: rawOutcome.softwarePlaybackSucceeded,
            abortReason: rawOutcome.abortReason,
            notes: mergedNotes
        )
    }

    public func buildIEC61937Bursts(for codec: TargetBitstreamCodec, elementaryData: Data) throws -> [IEC61937Burst] {
        let packetizer = IEC61937Packetizer(bigEndian: false)
        switch codec {
        case .ac3:
            let frames = try ElementaryFrameParser.splitAC3(elementaryData)
            return try frames.map { try packetizer.packetizeAC3($0.data) }
        case .dts:
            let frames = try ElementaryFrameParser.splitDTS(elementaryData)
            return try frames.map { try packetizer.packetizeDTS($0.data, dtsHDRate: 0) }
        case .eac3, .eac3Atmos:
            let frames = try ElementaryFrameParser.splitEAC3(elementaryData)
            return try frames.compactMap { try packetizer.packetizeEAC3($0.data) }
        case .trueHD:
            let frames = try ElementaryFrameParser.splitTrueHD(elementaryData)
            var out: [IEC61937Burst] = []
            for f in frames {
                out.append(contentsOf: try packetizer.packetizeTrueHD(f.data))
            }
            return out
        case .trueHDAtmos, .dtsHDMA, .dtsX:
            throw IEC61937Error.invalidFrame("No exact Atmos, DTS-HD MA, or DTS:X fixture is available for this codec.")
        }
    }

    private func preferredCompressedCandidate(for codec: TargetBitstreamCodec) -> ProbedFormatCandidate? {
        let matrix = ProbedFormatCandidate.negotiationMatrix
        switch codec {
        case .ac3:
            return matrix.first { $0.id == "cac3_48k_0x4c" }
        case .dts:
            return matrix.first { $0.id == "dts_raw_48k" }
        case .eac3:
            return matrix.first { $0.id == "cec3_192k" }
        case .eac3Atmos:
            return matrix.first { $0.id == "ccplus3_192k" }
        case .trueHD:
            return matrix.first { $0.id == "mtct_768k" }
        case .trueHDAtmos, .dtsHDMA, .dtsX:
            return nil
        }
    }

    private func skippedOutcome(
        id: String,
        codec: TargetBitstreamCodec,
        backend: String,
        routeBefore: String,
        reason: String
    ) -> ExperimentOutcome {
        let routeAfter = AudioRouteInspector.currentSnapshot().oneLineSummary
        return ExperimentOutcome(
            id: id,
            backend: backend,
            codec: codec.displayName,
            requestedFormat: ASBDSnapshot(AudioStreamBasicDescription()),
            openStatus: kAudio_ParamError,
            routeBefore: routeBefore,
            routeAfter: routeAfter,
            softwarePlaybackSucceeded: false,
            abortReason: reason,
            notes: ["SKIPPED: \(reason)"]
        )
    }

    private func pcmCarrierGeometry(for codec: TargetBitstreamCodec) -> (Double, UInt32) {
        switch codec {
        case .ac3, .dts:
            return (48_000, 2)       // 1.536 Mbps
        case .eac3, .eac3Atmos:
            return (192_000, 2)      // 6.144 Mbps
        case .trueHD, .trueHDAtmos, .dtsHDMA, .dtsX:
            return (192_000, 8)      // 24.576 Mbps (HBR equivalent to 768kHz 2ch)
        }
    }

    private func emitReportSummary(_ report: FullProbeReport) {
        fputs("HDMI_PROBE initial_route \(report.capabilityAudit.initialRoute.oneLineSummary)\n", stderr)
        if let reason = report.discoverySkipReason {
            fputs("HDMI_PROBE discovery_skipped reason=\(reason)\n", stderr)
        }
        for r in report.capabilityAudit.sampleRateMatrix {
            fputs("HDMI_PROBE sr req=\(Int(r.requestedHz)) actual=\(Int(r.actualHz)) accepted=\(r.accepted) mode=\(r.renderingMode) err=\(r.errorDescription ?? "none")\n", stderr)
        }
        for c in report.capabilityAudit.channelCountMatrix {
            fputs("HDMI_PROBE ch req=\(c.requestedChannels) actual=\(c.actualChannels) max=\(c.maxChannels) accepted=\(c.accepted) sr=\(Int(c.sampleRateHz)) err=\(c.errorDescription ?? "none")\n", stderr)
        }
        for u in report.capabilityAudit.outputAudioUnits {
            fputs("HDMI_PROBE au_unit \(u.name) (\(u.subtypeFourCC)) available=\(u.available)\n", stderr)
        }
        fputs("HDMI_PROBE decode_ids \(report.capabilityAudit.allDecodeFormatIDs.joined(separator: ","))\n", stderr)
        fputs("HDMI_PROBE layouts \(report.capabilityAudit.initialRoute.supportedOutputChannelLayoutTags.joined(separator: ","))\n", stderr)
        for hw in report.remoteIOHardwareFormats {
            fputs("HDMI_PROBE hw_fmt req=\(Int(hw.requestedSessionSampleRate))Hz/\(hw.requestedSessionChannels)ch hw=\(hw.hardwareScopeOutputASBD?.compactDescription ?? "nil") client=\(hw.clientScopeInputASBD?.compactDescription ?? "nil") status=\(hw.statusDescription)\n", stderr)
        }
        for fp in report.capabilityAudit.formatPropertyMatrix {
            fputs("HDMI_PROBE fmt_prop \(fp.formatIDFourCC) info=\(fp.formatInfoStatusText) dec=\(fp.inDecodeFormatIDs) enc=\(fp.inEncodeFormatIDs)\n", stderr)
        }
        for o in report.audioQueueNegotiation {
            fputs("HDMI_PROBE aq_open \(o.id) req=\(o.requestedFormat.compactDescription) status=\(o.openStatusDescription) neg=\(o.negotiatedFormat?.compactDescription ?? "nil")\n", stderr)
        }
        for o in report.sampleBufferRendererNegotiation {
            let noteSummary = o.notes.joined(separator: "; ")
            fputs("HDMI_PROBE sbr_open \(o.id) req=\(o.requestedFormat.compactDescription) open=\(o.openStatusDescription) start=\(o.startStatusDescription ?? "nil") err=\(o.rendererError ?? "none") notes=[\(noteSummary)]\n", stderr)
        }
        for o in report.remoteIOCompressedNegotiation {
            fputs("HDMI_PROBE rio_fmt \(o.id) req=\(o.requestedFormat.compactDescription) set=\(o.openStatusDescription) init=\(o.startStatusDescription ?? "n/a")\n", stderr)
        }
    }

    @discardableResult
    public func saveReportJSON(_ report: FullProbeReport) -> URL? {
        #if os(tvOS)
        let dirKind: FileManager.SearchPathDirectory = .cachesDirectory
        #else
        let dirKind: FileManager.SearchPathDirectory = .documentDirectory
        #endif
        guard let dir = FileManager.default.urls(for: dirKind, in: .userDomainMask).first else {
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let url = dir.appendingPathComponent("hdmi-bitstream-probe-report.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(report) else { return nil }
        try? data.write(to: url, options: .atomic)
        return url
    }

    // MARK: - One-Tap Guided AVR Test (Tester-Friendly Diagnostic Card)

    public struct GuidedStepSummary: Identifiable, Codable, Sendable {
        public let id: String
        public let stepTitle: String
        public let expectedAVRDisplay: String
        public let fourCC: String
        public let statusLine: String
        public let detailLine: String
        public let passedSoftwareGate: Bool
        public let source: String?
        public let requestedFormat: ASBDSnapshot
        public let actualFormat: ASBDSnapshot?
        public let outcome: ExperimentOutcome?
        public let routeBefore: RouteSnapshot
        public let routeAfter: RouteSnapshot
        public let skipReason: String?
        /// Software cannot observe the receiver front panel; false means no external evidence is recorded.
        public let hardwareAVRVerified: Bool
        /// Nil means the tester has not entered an external receiver observation.
        public let externalAVRObservation: String?

        public var photoSummaryLine: String {
            guard let outcome else {
                let reason = String((skipReason ?? "not run").prefix(58))
                return "SKIP code=\(fourCC) \(reason)"
            }
            let localResult = outcome.softwarePlaybackSucceeded ? "LOCAL ACCEPTED" : (outcome.abortReason == nil ? "FAILED" : "ABORTED")
            let error: String
            if let abortReason = outcome.abortReason {
                error = abortReason
            } else if let rendererError = outcome.rendererError {
                error = rendererError
            } else if outcome.openStatus != noErr {
                error = outcome.openStatusDescription
            } else if outcome.startStatus != noErr {
                error = outcome.startStatusDescription ?? "start status unknown"
            } else if outcome.softwarePlaybackSucceeded {
                error = "none"
            } else {
                error = "renderer or clock progress not confirmed"
            }
            let clock = outcome.syncTimeSeconds.map { String(format: "%.1fs", $0) } ?? "n/a"
            return "\(localResult) code=\(outcome.requestedFormat.formatIDFourCC) err=\(String(error.prefix(42))) pkts=\(outcome.packetsSubmitted) t=\(clock) flush=\(outcome.automaticFlushCount) AVR=unknown"
        }
    }

    public struct GuidedTestReport: Codable, Sendable {
        public let deviceOS: String
        public let routeHeader: String
        public let acceptedSampleRates: String
        public let acceptedChannels: String
        public let acceptedAudioQueueFourCCs: String
        public let acceptedSBRFourCCs: String
        public let audibleToneMode: Bool
        public let discovery: FullProbeReport
        public let steps: [GuidedStepSummary]
        public let avrConfirmation: String
        public let savedReportLocation: String?
        public let reportSaveError: String?
    }

    /// Runs one guarded guided suite. Discovery and every playback step share one guard, and no
    /// step is reported as receiver-verified from software-only observations.
    public func runGuidedAVRTest(
        audibleTone: Bool,
        stepDurationSeconds: Double = 5.0,
        onStatusChange: @Sendable (String, String) -> Void
    ) -> GuidedTestReport {
        let routeBeforeActivation = AudioRouteInspector.currentSnapshot()
        let routeIdentityBeforeActivation = AudioRouteInspector.currentOutputRouteIdentity()
        if isHDMIOutput(routeBeforeActivation) {
            _ = AudioRouteInspector.configurePlaybackSession(longFormAudio: false, supportsMultichannel: true)
        }
        let activatedRoute = AudioRouteInspector.currentSnapshot()
        let runGuard = ProbeRunGuard()
        let activationFailure: String?
        if !isHDMIOutput(routeBeforeActivation) {
            activationFailure = "Active output route is not HDMI."
        } else if !isHDMIOutput(activatedRoute) {
            activationFailure = "Active output route is not HDMI after default session activation."
        } else if AudioRouteInspector.currentOutputRouteIdentity() != routeIdentityBeforeActivation {
            activationFailure = "Output route changed during default session activation."
        } else {
            activationFailure = nil
        }
        onStatusChange("Step 1/8 — Inspecting the active audio route", "No audio yet — checking the active route and CoreAudio format negotiations.")
        let discovery = activationFailure.map {
            makeSkippedDiscoveryReport(initialRoute: activatedRoute, reason: $0)
        } ?? performDiscovery(runGuard: runGuard)

        let acceptedSR = discovery.capabilityAudit.sampleRateMatrix
            .filter(\.accepted).map { "\(Int($0.requestedHz))" }.joined(separator: ",")
        let acceptedCh = discovery.capabilityAudit.channelCountMatrix
            .filter(\.accepted).map { "\($0.requestedChannels)" }.joined(separator: ",")
        let aqAccepted = discovery.audioQueueNegotiation
            .filter { $0.openStatus == noErr }.map(\.requestedFormat.formatIDFourCC)
        let sbrAccepted = discovery.sampleBufferRendererNegotiation
            .filter { $0.softwarePlaybackSucceeded && $0.startStatus == noErr && $0.abortReason == nil }
            .map(\.requestedFormat.formatIDFourCC)

        let policy = ProbeSafetyPolicy(
            allowPCMCarrierIEC61937: false,
            maxPlaybackSeconds: max(6.0, stepDurationSeconds + 1.0),
            requireSilentFixturesInAutomatedTests: !audibleTone
        )

        var steps: [GuidedStepSummary] = []

        func runStep(
            id: String,
            stepBanner: String,
            expectedAVR: String,
            codec: TargetBitstreamCodec,
            asbd: AudioStreamBasicDescription,
            useRawElementary: Bool
        ) {
            onStatusChange(stepBanner, "Software status is measured here. Receiver display confirmation is external and optional.")
            let before = AudioRouteInspector.currentSnapshot()

            func appendSkipped(_ reason: String, source: String? = nil) {
                let after = AudioRouteInspector.currentSnapshot()
                steps.append(GuidedStepSummary(
                    id: id,
                    stepTitle: stepBanner,
                    expectedAVRDisplay: expectedAVR,
                    fourCC: FourCC.string(asbd.mFormatID),
                    statusLine: "SKIPPED: \(reason)",
                    detailLine: "source=\(source ?? "unavailable") requested=\(ASBDSnapshot(asbd).compactDescription) AVR=unknown",
                    passedSoftwareGate: false,
                    source: source,
                    requestedFormat: ASBDSnapshot(asbd),
                    actualFormat: nil,
                    outcome: nil,
                    routeBefore: before,
                    routeAfter: after,
                    skipReason: reason,
                    hardwareAVRVerified: false,
                    externalAVRObservation: nil
                ))
            }

            if let activationFailure {
                appendSkipped(activationFailure)
                return
            }

            guard runGuard.checkHDMI() else {
                appendSkipped(runGuard.stopReason ?? "Active output route is not HDMI.")
                return
            }

            guard let sample = SampleCatalog.loadSample(
                for: codec,
                preferAudibleTone: audibleTone,
                bundledOnly: true,
                requireSilentFixture: !audibleTone
            ) else {
                appendSkipped("No matching bundled \(audibleTone ? "tone" : "silent") fixture for \(codec.displayName).")
                return
            }

            let payloads: [Data]
            do {
                if useRawElementary {
                    switch codec {
                    case .ac3:
                        let frames = try ElementaryFrameParser.splitAC3(sample.data)
                        guard frames.allSatisfy({ $0.sampleRate == Int(asbd.mSampleRate) && $0.samplesPerFrame == Int(asbd.mFramesPerPacket) }) else {
                            throw IEC61937Error.invalidFrame("AC-3 frames do not match the requested decoder-control ASBD.")
                        }
                        payloads = frames.map(\.data)
                    case .eac3, .eac3Atmos:
                        let frames = try ElementaryFrameParser.splitEAC3(sample.data)
                        guard frames.allSatisfy({ $0.sampleRate == Int(asbd.mSampleRate) && $0.samplesPerFrame == Int(asbd.mFramesPerPacket) }) else {
                            throw IEC61937Error.invalidFrame("E-AC-3 frames do not match the requested decoder-control ASBD.")
                        }
                        payloads = frames.map(\.data)
                    default:
                        throw IEC61937Error.invalidFrame("No raw decoder-control packetizer is available for this codec.")
                    }
                } else {
                    let bursts = try buildIEC61937Bursts(for: codec, elementaryData: sample.data)
                    guard !bursts.isEmpty,
                          bursts.allSatisfy({
                              $0.carrierSampleRate == asbd.mSampleRate &&
                              $0.periodBytes == Int(asbd.mBytesPerPacket) &&
                              $0.data.count == Int(asbd.mBytesPerPacket)
                          }) else {
                        throw IEC61937Error.invalidFrame("Packet data does not match the requested rate and packet size.")
                    }
                    payloads = bursts.map(\.data)
                }
            } catch {
                appendSkipped("Payload validation failed: \(error.localizedDescription)", source: "\(sample.source)/\(sample.fileName)")
                return
            }

            guard !payloads.isEmpty else {
                appendSkipped("The validated fixture contains no packets.", source: "\(sample.source)/\(sample.fileName)")
                return
            }

            let out = sbrExp.runSubmission(
                id: id,
                codecLabel: "\(codec.displayName) — \(useRawElementary ? "raw decoder control" : "IEC 61937 carrier")",
                asbd: asbd,
                packets: payloads,
                framesPerPacket: max(1, Int(asbd.mFramesPerPacket)),
                compressedPacket: true,
                disableSpatialization: false,
                playbackSeconds: stepDurationSeconds,
                policy: policy,
                runGuard: runGuard
            )

            let after = AudioRouteInspector.currentSnapshot()
            let status: String
            if let reason = out.abortReason {
                status = "ABORTED: \(reason)"
            } else if out.softwarePlaybackSucceeded {
                let sync = out.syncTimeSeconds.map { String(format: "%.2fs", $0) } ?? "unavailable"
                status = "LOCAL SOFTWARE ACCEPTED; clock=\(sync); renderer=\(out.rendererStatus ?? "unknown")"
            } else {
                status = "SOFTWARE NOT CONFIRMED; open=\(out.openStatusDescription); renderer=\(out.rendererStatus ?? out.rendererError ?? "unknown")"
            }
            let detail = "source=\(sample.source)/\(sample.fileName) requested=\(out.requestedFormat.compactDescription) localActual=\(out.negotiatedFormat?.compactDescription ?? "unavailable") packets=\(out.packetsSubmitted) flushes=\(out.automaticFlushCount) AVR=unknown"
            steps.append(GuidedStepSummary(
                id: id,
                stepTitle: stepBanner,
                expectedAVRDisplay: expectedAVR,
                fourCC: FourCC.string(asbd.mFormatID),
                statusLine: status,
                detailLine: detail,
                passedSoftwareGate: out.softwarePlaybackSucceeded,
                source: "\(sample.source)/\(sample.fileName)",
                requestedFormat: out.requestedFormat,
                actualFormat: out.negotiatedFormat,
                outcome: out,
                routeBefore: before,
                routeAfter: after,
                skipReason: out.abortReason,
                hardwareAVRVerified: false,
                externalAVRObservation: nil
            ))
        }

        func appendStaticSkip(
            id: String,
            title: String,
            codec: TargetBitstreamCodec,
            asbd: AudioStreamBasicDescription,
            reason: String
        ) {
            let route = AudioRouteInspector.currentSnapshot()
            steps.append(GuidedStepSummary(
                id: id,
                stepTitle: title,
                expectedAVRDisplay: "No receiver claim is available for this skipped step.",
                fourCC: FourCC.string(asbd.mFormatID),
                statusLine: "SKIPPED: \(reason)",
                detailLine: "source=unavailable requested=\(ASBDSnapshot(asbd).compactDescription) actual=unavailable AVR=unknown",
                passedSoftwareGate: false,
                source: nil,
                requestedFormat: ASBDSnapshot(asbd),
                actualFormat: nil,
                outcome: nil,
                routeBefore: route,
                routeAfter: route,
                skipReason: reason,
                hardwareAVRVerified: false,
                externalAVRObservation: nil
            ))
        }

        let mtcPlusASBD = ProbedFormatCandidate.negotiationMatrix.first { $0.id == "mtcplus_768k" }!.asbd
        appendStaticSkip(
            id: "guided_truehd_mtcplus",
            title: "Step 2/8 — TrueHD via mtc+ (skipped)",
            codec: .trueHD,
            asbd: mtcPlusASBD,
            reason: "The mtc+ path is disabled after reported media-services resets; the bundled fixture is TrueHD/mtct, not MAT+Atmos. No playback submitted."
        )
        appendStaticSkip(
            id: "guided_dts_mtcplus",
            title: "Step 3/8 — DTS-HD via mtc+ (skipped)",
            codec: .dtsHDMA,
            asbd: mtcPlusASBD,
            reason: "The mtc+ path is disabled after reported media-services resets; no DTS-HD MA or DTS:X fixture is bundled. A DTS core frame cannot validate it. No playback submitted."
        )

        let ac3CarrierASBD = ProbedFormatCandidate.negotiationMatrix.first { $0.id == "cac3_48k_0x4c" }!.asbd
        runStep(
            id: "guided_ac3_carrier",
            stepBanner: "Step 4/8 — AC-3 IEC 61937 carrier (cac3)",
            expectedAVR: "Receiver display observation is external and unverified by software.",
            codec: .ac3,
            asbd: ac3CarrierASBD,
            useRawElementary: false
        )

        let ac3DecoderASBD = ProbedFormatCandidate.negotiationMatrix.first { $0.id == "ac3_48k_6ch" }!.asbd
        runStep(
            id: "guided_ac3_decoder_control",
            stepBanner: "Step 5/8 — AC-3 raw decoder control (ac-3)",
            expectedAVR: "Software decoder control only; receiver bitstream output is not implied.",
            codec: .ac3,
            asbd: ac3DecoderASBD,
            useRawElementary: true
        )

        let eac3CarrierASBD = ProbedFormatCandidate.negotiationMatrix.first { $0.id == "cec3_192k" }!.asbd
        runStep(
            id: "guided_eac3_carrier",
            stepBanner: "Step 6/8 — E-AC-3 IEC 61937 carrier (cec3)",
            expectedAVR: "Receiver display observation is external and unverified by software.",
            codec: .eac3,
            asbd: eac3CarrierASBD,
            useRawElementary: false
        )

        let eac3DecoderASBD = ProbedFormatCandidate.negotiationMatrix.first { $0.id == "ec3_48k_6ch" }!.asbd
        runStep(
            id: "guided_eac3_decoder_control",
            stepBanner: "Step 7/8 — E-AC-3 raw decoder control (ec-3)",
            expectedAVR: "Software decoder control only; receiver bitstream output is not implied.",
            codec: .eac3,
            asbd: eac3DecoderASBD,
            useRawElementary: true
        )

        let eac3AtmosASBD = ProbedFormatCandidate.negotiationMatrix.first { $0.id == "ccplus3_192k" }!.asbd
        runStep(
            id: "guided_eac3_joc_carrier",
            stepBanner: "Step 8/8 — E-AC-3 JOC IEC 61937 carrier (cc+3)",
            expectedAVR: "JOC input is bundled; receiver Atmos decoding still requires external confirmation.",
            codec: .eac3Atmos,
            asbd: eac3AtmosASBD,
            useRawElementary: false
        )

        let initRoute = discovery.capabilityAudit.initialRoute
        let reportURL = guidedReportURL()
        var guided = GuidedTestReport(
            deviceOS: "\(initRoute.platform) | \(initRoute.osVersion)",
            routeHeader: initRoute.oneLineSummary,
            acceptedSampleRates: acceptedSR.isEmpty ? "none" : acceptedSR,
            acceptedChannels: acceptedCh.isEmpty ? "none" : acceptedCh,
            acceptedAudioQueueFourCCs: aqAccepted.isEmpty ? "none" : aqAccepted.joined(separator: ","),
            acceptedSBRFourCCs: sbrAccepted.isEmpty ? "none" : sbrAccepted.joined(separator: ","),
            audibleToneMode: audibleTone,
            discovery: discovery,
            steps: steps,
            avrConfirmation: "unknown — no external AVR observation was entered",
            savedReportLocation: reportURL.map { guidedReportLocationLabel(for: $0) },
            reportSaveError: nil
        )
        if let reportURL, saveGuidedReportJSON(guided, to: reportURL) == nil {
            guided = GuidedTestReport(
                deviceOS: guided.deviceOS,
                routeHeader: guided.routeHeader,
                acceptedSampleRates: guided.acceptedSampleRates,
                acceptedChannels: guided.acceptedChannels,
                acceptedAudioQueueFourCCs: guided.acceptedAudioQueueFourCCs,
                acceptedSBRFourCCs: guided.acceptedSBRFourCCs,
                audibleToneMode: guided.audibleToneMode,
                discovery: guided.discovery,
                steps: guided.steps,
                avrConfirmation: guided.avrConfirmation,
                savedReportLocation: nil,
                reportSaveError: "Could not save the guided JSON."
            )
        } else if reportURL == nil {
            guided = GuidedTestReport(
                deviceOS: guided.deviceOS,
                routeHeader: guided.routeHeader,
                acceptedSampleRates: guided.acceptedSampleRates,
                acceptedChannels: guided.acceptedChannels,
                acceptedAudioQueueFourCCs: guided.acceptedAudioQueueFourCCs,
                acceptedSBRFourCCs: guided.acceptedSBRFourCCs,
                audibleToneMode: guided.audibleToneMode,
                discovery: guided.discovery,
                steps: guided.steps,
                avrConfirmation: guided.avrConfirmation,
                savedReportLocation: nil,
                reportSaveError: "The report directory is unavailable."
            )
        }
        let completion = guided.savedReportLocation.map { "JSON saved at \($0)." } ?? (guided.reportSaveError ?? "JSON save status unavailable.")
        onStatusChange("Done — Summary ready", "\(completion) Receiver confirmation remains unknown until observed externally.")
        return guided
    }

    private func guidedReportURL() -> URL? {
        #if os(tvOS)
        let directoryKind: FileManager.SearchPathDirectory = .cachesDirectory
        #else
        let directoryKind: FileManager.SearchPathDirectory = .documentDirectory
        #endif
        guard let base = FileManager.default.urls(for: directoryKind, in: .userDomainMask).first else { return nil }
        let directory = base.appendingPathComponent("HDMIBitstreamProbe", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return directory.appendingPathComponent("hdmi-bitstream-probe-guided-report.json")
    }

    private func guidedReportLocationLabel(for url: URL) -> String {
        #if os(tvOS)
        return "App Caches/HDMIBitstreamProbe/\(url.lastPathComponent)"
        #else
        return "Documents/HDMIBitstreamProbe/\(url.lastPathComponent)"
        #endif
    }

    @discardableResult
    public func saveGuidedReportJSON(_ report: GuidedTestReport, to url: URL? = nil) -> URL? {
        guard let destination = url ?? guidedReportURL() else { return nil }
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            return nil
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(report),
              (try? data.write(to: destination, options: .atomic)) != nil else {
            return nil
        }
        fputs("HDMI_PROBE guided_report \(destination.path)\n", stderr)
        return destination
    }
}
