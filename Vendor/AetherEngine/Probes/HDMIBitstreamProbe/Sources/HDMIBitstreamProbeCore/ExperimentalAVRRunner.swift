import Foundation
import AudioToolbox
import CoreAudioTypes

/// Isolated experiment kinds executed only under explicit opt-in `.experimentalAVR` mode.
public enum ExperimentalAVRExperimentKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case trueHDMTCT = "truehd_mtct_768k"
    case trueHDMTCPlus768k = "truehd_mtcplus_768k"
    case trueHDMTCPlus48k = "truehd_mtcplus_48k"
    case dtsCoreCAC3 = "dts_core_cac3_48k"
    case dtsHDMAMTCPlus768k = "dtshd_mtcplus_768k"

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .trueHDMTCT:
            return "TrueHD MAT 2.0 ('mtct' 768kHz)"
        case .trueHDMTCPlus768k:
            return "TrueHD / Atmos MAT 2.0 ('mtc+' 768kHz)"
        case .trueHDMTCPlus48k:
            return "TrueHD / Atmos MAT 2.0 ('mtc+' 48kHz)"
        case .dtsCoreCAC3:
            return "DTS Core IEC 61937 ('cac3' 48kHz)"
        case .dtsHDMAMTCPlus768k:
            return "DTS-HD MA / DTS:X HBR ('mtc+' 768kHz)"
        }
    }

    public var expectedAVRHint: String {
        switch self {
        case .trueHDMTCT, .trueHDMTCPlus768k, .trueHDMTCPlus48k:
            return "Dolby TrueHD / Dolby Atmos (TrueHD) — NOT Multi Ch In / PCM"
        case .dtsCoreCAC3:
            return "DTS Digital Surround — NOT Multi Ch In / PCM"
        case .dtsHDMAMTCPlus768k:
            return "DTS-HD MSTR / DTS:X (or DTS Core if core-only fixture)"
        }
    }

    public var usesMTCPlus: Bool {
        switch self {
        case .trueHDMTCPlus768k, .trueHDMTCPlus48k, .dtsHDMAMTCPlus768k:
            return true
        case .trueHDMTCT, .dtsCoreCAC3:
            return false
        }
    }

    public var requestedASBD: AudioStreamBasicDescription {
        switch self {
        case .trueHDMTCT:
            return AudioStreamBasicDescription(
                mSampleRate: 768_000,
                mFormatID: FourCC.make("mtct"),
                mFormatFlags: ProbedFormatCandidate.nonMixableInt16Flags,
                mBytesPerPacket: 61_440,
                mFramesPerPacket: 15_360,
                mBytesPerFrame: 4,
                mChannelsPerFrame: 2,
                mBitsPerChannel: 16,
                mReserved: 0
            )
        case .trueHDMTCPlus768k:
            return AudioStreamBasicDescription(
                mSampleRate: 768_000,
                mFormatID: FourCC.make("mtc+"),
                mFormatFlags: ProbedFormatCandidate.nonMixableInt16Flags,
                mBytesPerPacket: 61_440,
                mFramesPerPacket: 15_360,
                mBytesPerFrame: 4,
                mChannelsPerFrame: 2,
                mBitsPerChannel: 16,
                mReserved: 0
            )
        case .trueHDMTCPlus48k:
            return AudioStreamBasicDescription(
                mSampleRate: 48_000,
                mFormatID: FourCC.make("mtc+"),
                mFormatFlags: ProbedFormatCandidate.nonMixableInt16Flags,
                mBytesPerPacket: 61_440,
                mFramesPerPacket: 960,
                mBytesPerFrame: 0,
                mChannelsPerFrame: 2,
                mBitsPerChannel: 16,
                mReserved: 0
            )
        case .dtsCoreCAC3:
            return AudioStreamBasicDescription(
                mSampleRate: 48_000,
                mFormatID: kAudioFormat60958AC3,
                mFormatFlags: ProbedFormatCandidate.nonMixableInt16Flags,
                mBytesPerPacket: 2_048,
                mFramesPerPacket: 512,
                mBytesPerFrame: 4,
                mChannelsPerFrame: 2,
                mBitsPerChannel: 16,
                mReserved: 0
            )
        case .dtsHDMAMTCPlus768k:
            return AudioStreamBasicDescription(
                mSampleRate: 768_000,
                mFormatID: FourCC.make("mtc+"),
                mFormatFlags: ProbedFormatCandidate.nonMixableInt16Flags,
                mBytesPerPacket: 32_768,
                mFramesPerPacket: 8_192,
                mBytesPerFrame: 4,
                mChannelsPerFrame: 2,
                mBitsPerChannel: 16,
                mReserved: 0
            )
        }
    }
}

public enum ExperimentalStepState: String, Codable, Sendable {
    case pending = "pending"
    case inProgress = "in_progress"
    case completed = "completed"
    case completedClockStalled = "completed_clock_stalled"
    case stoppedOnAutomaticFlush = "stopped_on_automatic_flush"
    case stoppedOnRendererFailure = "stopped_on_renderer_failure"
    case stoppedOnMediaServicesReset = "stopped_on_media_services_reset"
    case blockedNonHDMI = "blocked_non_hdmi"
    case blockedByPolicy = "blocked_by_policy"
    case skipped = "skipped"
}

/// Persisted before AND after each experimental AVR step so diagnostics survive a renderer
/// failure, `mediaserverd` reset, or process termination.
public struct ExperimentalStepCheckpoint: Identifiable, Codable, Sendable {
    public let id: String
    public let kind: ExperimentalAVRExperimentKind
    public let title: String
    public let expectedAVRHint: String
    public var state: ExperimentalStepState
    public let startedAtISO8601: String?
    public var finishedAtISO8601: String?
    public let requestedFormat: ASBDSnapshot
    public let fixture: SampleCatalog.ExperimentalFixtureDescriptor?
    public let routeBefore: String
    public var routeAfter: String?
    public var outcome: ExperimentOutcome?
    public var stopReason: String?
    public let hardwareAVRVerified: Bool

    public var summaryLine: String {
        let code = requestedFormat.formatIDFourCC
        let srKHz = Int(requestedFormat.sampleRate / 1000.0)
        let fixtureTag = fixture.map { $0.isGenuineHDOrAtmos ? "GENUINE" : "FALLBACK(\($0.fileName))" } ?? "NO_FIXTURE"
        guard let out = outcome else {
            return "[\(state.rawValue.uppercased())] \(code)@\(srKHz)k [\(fixtureTag)] \(stopReason ?? "")"
        }
        let clock = out.syncTimeSeconds.map { String(format: "%.2fs", $0) } ?? "n/a"
        let err = out.rendererError ?? out.abortReason ?? (out.openStatus == noErr ? "none" : out.openStatusDescription)
        return "[\(state.rawValue.uppercased())] \(code)@\(srKHz)k [\(fixtureTag)] pkts=\(out.packetsSubmitted) t=\(clock) flush=\(out.automaticFlushCount) msrv=\(out.mediaServicesResetDetected) err=\(String(err.prefix(48)))"
    }
}

public struct ExperimentalAVRReport: Codable, Sendable {
    public let runID: String
    public let startedAtISO8601: String
    public var updatedAtISO8601: String
    public let deviceOS: String
    public let initialRoute: String
    public let audibleToneMode: Bool
    public let policyTier: ProbeExecutionTier
    public var haltedDueToMediaServicesReset: Bool
    public var haltReason: String?
    public var steps: [ExperimentalStepCheckpoint]
    public var checkpointFilePath: String?
    /// Software cannot verify AVR front-panel lock; remains false until externally confirmed.
    public let avrConfirmation: String
}

/// Controlled, explicit opt-in runner for TrueHD (`mtct`, `mtc+`) and DTS / DTS-HD MA / DTS:X
/// HDMI passthrough experiments.
///
/// Safety guarantees:
/// - Refuses to run unless `policy.tier == .experimentalAVR && policy.allowMTCPlusSubmission`.
/// - Enforces HDMI-only active route before session activation and before/during every step.
/// - Runs each experiment strictly once (zero automatic retries).
/// - Stops immediately on automatic flush, renderer failure, or media-services reset.
/// - Persists the full report atomically BEFORE and AFTER every step so data survives a crash/reset.
public final class ExperimentalAVRRunner: @unchecked Sendable {
    private let sbrExp = SampleBufferRendererExperiment()

    public init() {}

    public static func checkpointURL() -> URL? {
        #if os(tvOS)
        let dirKind: FileManager.SearchPathDirectory = .cachesDirectory
        #else
        let dirKind: FileManager.SearchPathDirectory = .documentDirectory
        #endif
        guard let base = FileManager.default.urls(for: dirKind, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("HDMIBitstreamProbe", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("hdmi-experimental-avr-checkpoint.json")
    }

    public static func loadPersistedReport(from url: URL? = nil) -> ExperimentalAVRReport? {
        guard let fileURL = url ?? checkpointURL(),
              let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(ExperimentalAVRReport.self, from: data)
    }

    @discardableResult
    public static func persistReport(_ report: ExperimentalAVRReport, to url: URL? = nil) -> URL? {
        guard let fileURL = url ?? checkpointURL() else { return nil }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(report) else { return nil }
        do {
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }

    /// Runs the selected experimental AVR experiments sequentially with pre-step checkpointing,
    /// HDMI-only enforcement, zero automatic retries, and immediate abort on media-services reset.
    public func runSuite(
        experiments: [ExperimentalAVRExperimentKind] = ExperimentalAVRExperimentKind.allCases,
        audibleTone: Bool = false,
        stepDurationSeconds: Double = 4.0,
        policy: ProbeSafetyPolicy,
        checkpointURL overrideURL: URL? = nil,
        onStatusChange: @Sendable (String, String, ExperimentalAVRReport) -> Void = { _, _, _ in }
    ) -> ExperimentalAVRReport {
        let now = ISO8601DateFormatter().string(from: Date())
        let routeBeforeActivation = AudioRouteInspector.currentSnapshot()
        let destURL = overrideURL ?? Self.checkpointURL()

        var report = ExperimentalAVRReport(
            runID: UUID().uuidString,
            startedAtISO8601: now,
            updatedAtISO8601: now,
            deviceOS: "\(routeBeforeActivation.platform) | \(routeBeforeActivation.osVersion)",
            initialRoute: routeBeforeActivation.oneLineSummary,
            audibleToneMode: audibleTone,
            policyTier: policy.tier,
            haltedDueToMediaServicesReset: false,
            haltReason: nil,
            steps: experiments.map { kind in
                ExperimentalStepCheckpoint(
                    id: kind.rawValue,
                    kind: kind,
                    title: kind.displayTitle,
                    expectedAVRHint: kind.expectedAVRHint,
                    state: .pending,
                    startedAtISO8601: nil,
                    finishedAtISO8601: nil,
                    requestedFormat: ASBDSnapshot(kind.requestedASBD),
                    fixture: nil,
                    routeBefore: routeBeforeActivation.oneLineSummary,
                    routeAfter: nil,
                    outcome: nil,
                    stopReason: nil,
                    hardwareAVRVerified: false
                )
            },
            checkpointFilePath: destURL?.path,
            avrConfirmation: "unknown — requires physical AVR front-panel or HDMI analyzer verification"
        )

        func saveCheckpoint() {
            report.updatedAtISO8601 = ISO8601DateFormatter().string(from: Date())
            if let saved = Self.persistReport(report, to: destURL) {
                report.checkpointFilePath = saved.path
            }
        }

        // Gate 1: Must explicitly opt into `.experimentalAVR` policy.
        guard policy.tier == .experimentalAVR && policy.allowMTCPlusSubmission else {
            let reason = "BLOCKED: Experimental AVR test requires explicit ProbeSafetyPolicy.experimentalAVR opt-in."
            report.haltReason = reason
            for i in report.steps.indices {
                report.steps[i].state = .blockedByPolicy
                report.steps[i].stopReason = reason
            }
            saveCheckpoint()
            onStatusChange("Blocked by Safety Policy", reason, report)
            return report
        }

        // Gate 2: Strict HDMI-only enforcement BEFORE touching AVAudioSession.
        guard Self.isHDMIOnly(routeBeforeActivation) else {
            let reason = "BLOCKED: Active output route is not HDMI (\(routeBeforeActivation.oneLineSummary)). Switch Apple TV audio output to HDMI first."
            report.haltReason = reason
            for i in report.steps.indices {
                report.steps[i].state = .blockedNonHDMI
                report.steps[i].stopReason = reason
            }
            saveCheckpoint()
            onStatusChange("Blocked — HDMI Route Required", reason, report)
            return report
        }

        let routeIdentityBefore = AudioRouteInspector.currentOutputRouteIdentity()
        _ = AudioRouteInspector.configurePlaybackSession(longFormAudio: false, supportsMultichannel: true)
        let routeAfterActivation = AudioRouteInspector.currentSnapshot()
        let runGuard = ProbeRunGuard()

        guard Self.isHDMIOnly(routeAfterActivation),
              AudioRouteInspector.currentOutputRouteIdentity() == routeIdentityBefore,
              runGuard.checkHDMI() else {
            let reason = runGuard.stopReason ?? "BLOCKED: Output route changed or left HDMI during session activation."
            report.haltReason = reason
            for i in report.steps.indices {
                report.steps[i].state = .blockedNonHDMI
                report.steps[i].stopReason = reason
            }
            saveCheckpoint()
            onStatusChange("Blocked — Route Changed", reason, report)
            return report
        }

        // Persist initial suite plan before any experiment runs.
        saveCheckpoint()

        for index in experiments.indices {
            let kind = experiments[index]

            // If an earlier step triggered media-services reset or lost HDMI, abort all remaining steps immediately.
            if report.haltedDueToMediaServicesReset || !runGuard.checkHDMI() {
                let reason = report.haltReason ?? runGuard.stopReason ?? "Aborted after earlier failure or route loss."
                report.steps[index].state = runGuard.mediaServicesInterruptedOrReset ? .stoppedOnMediaServicesReset : .skipped
                report.steps[index].stopReason = reason
                report.steps[index].finishedAtISO8601 = ISO8601DateFormatter().string(from: Date())
                saveCheckpoint()
                continue
            }

            let stepRouteBefore = AudioRouteInspector.currentSnapshot()
            guard Self.isHDMIOnly(stepRouteBefore) else {
                let reason = "Stopped: route is no longer HDMI (\(stepRouteBefore.oneLineSummary))."
                report.haltReason = reason
                report.steps[index].state = .blockedNonHDMI
                report.steps[index].stopReason = reason
                report.steps[index].finishedAtISO8601 = ISO8601DateFormatter().string(from: Date())
                saveCheckpoint()
                continue
            }

            // Load fixture & build bursts before marking step inProgress.
            let loadedFixture = loadFixture(for: kind, preferAudibleTone: audibleTone)
            guard let loadedFixture else {
                let reason = "No fixture available for \(kind.displayTitle)."
                report.steps[index].state = .skipped
                report.steps[index].stopReason = reason
                report.steps[index].finishedAtISO8601 = ISO8601DateFormatter().string(from: Date())
                saveCheckpoint()
                continue
            }

            let bursts: [Data]
            let stepASBD: AudioStreamBasicDescription
            do {
                let built = try buildBurstsAndASBD(for: kind, fixtureData: loadedFixture.data)
                bursts = built.bursts
                stepASBD = built.asbd
            } catch {
                let reason = "Packetization failed: \(error.localizedDescription)"
                report.steps[index] = ExperimentalStepCheckpoint(
                    id: kind.rawValue,
                    kind: kind,
                    title: kind.displayTitle,
                    expectedAVRHint: kind.expectedAVRHint,
                    state: .skipped,
                    startedAtISO8601: ISO8601DateFormatter().string(from: Date()),
                    finishedAtISO8601: ISO8601DateFormatter().string(from: Date()),
                    requestedFormat: ASBDSnapshot(kind.requestedASBD),
                    fixture: loadedFixture.descriptor,
                    routeBefore: stepRouteBefore.oneLineSummary,
                    routeAfter: stepRouteBefore.oneLineSummary,
                    outcome: nil,
                    stopReason: reason,
                    hardwareAVRVerified: false
                )
                saveCheckpoint()
                continue
            }

            // CRITICAL: Persist `.inProgress` checkpoint synchronously to disk BEFORE submitting any buffer!
            let stepStartTime = ISO8601DateFormatter().string(from: Date())
            report.steps[index] = ExperimentalStepCheckpoint(
                id: kind.rawValue,
                kind: kind,
                title: kind.displayTitle,
                expectedAVRHint: kind.expectedAVRHint,
                state: .inProgress,
                startedAtISO8601: stepStartTime,
                finishedAtISO8601: nil,
                requestedFormat: ASBDSnapshot(stepASBD),
                fixture: loadedFixture.descriptor,
                routeBefore: stepRouteBefore.oneLineSummary,
                routeAfter: nil,
                outcome: nil,
                stopReason: nil,
                hardwareAVRVerified: false
            )
            saveCheckpoint()
            fputs("HDMI_PROBE_EXP_AVR START [\(index + 1)/\(experiments.count)] \(kind.rawValue) fixture=\(loadedFixture.descriptor.fileName) genuine=\(loadedFixture.descriptor.isGenuineHDOrAtmos) asbd=\(ASBDSnapshot(stepASBD).compactDescription)\n", stderr)
            onStatusChange(
                "Experimental \(index + 1)/\(experiments.count) — \(kind.displayTitle)",
                "Watch AVR display now (Expected: \(kind.expectedAVRHint)). Stops immediately on flush/error/reset.",
                report
            )

            // Execute strictly ONCE (zero automatic retries; immediate stop on flush/error/reset).
            let outcome = sbrExp.runSubmission(
                id: "exp_avr_\(kind.rawValue)",
                codecLabel: "\(kind.displayTitle) [\(loadedFixture.descriptor.sourceLabel)/\(loadedFixture.descriptor.fileName)]",
                asbd: stepASBD,
                packets: bursts,
                framesPerPacket: max(1, Int(stepASBD.mFramesPerPacket)),
                compressedPacket: true,
                disableSpatialization: !kind.usesMTCPlus,
                playbackSeconds: min(stepDurationSeconds, policy.maxPlaybackSeconds),
                policy: policy,
                repeatPacketsDuringPlayback: true,
                runGuard: runGuard
            )

            let stepRouteAfter = AudioRouteInspector.currentSnapshot()
            let finalState: ExperimentalStepState
            let finalStopReason: String?

            if outcome.mediaServicesResetDetected || runGuard.mediaServicesInterruptedOrReset {
                finalState = .stoppedOnMediaServicesReset
                finalStopReason = outcome.abortReason ?? outcome.rendererError ?? runGuard.stopReason ?? "Media services reset detected."
                report.haltedDueToMediaServicesReset = true
                report.haltReason = "Halted suite after \(kind.displayTitle): \(finalStopReason ?? "media services reset")"
            } else if outcome.automaticFlushCount > 0 {
                finalState = .stoppedOnAutomaticFlush
                finalStopReason = outcome.abortReason ?? "Stopped immediately on automatic flush (no resubmission)."
            } else if outcome.rendererError != nil || outcome.rendererStatus == "failed" || outcome.openStatus != noErr {
                finalState = .stoppedOnRendererFailure
                finalStopReason = outcome.rendererError ?? outcome.abortReason ?? outcome.openStatusDescription
            } else if let abort = outcome.abortReason {
                finalState = .stoppedOnRendererFailure
                finalStopReason = abort
            } else if outcome.softwarePlaybackSucceeded {
                finalState = .completed
                finalStopReason = nil
            } else {
                finalState = .completedClockStalled
                finalStopReason = "Renderer accepted packets without error, but synchronizer clock did not advance (t=\(outcome.syncTimeSeconds.map { String(format: "%.2fs", $0) } ?? "n/a"))."
            }

            report.steps[index].state = finalState
            report.steps[index].finishedAtISO8601 = ISO8601DateFormatter().string(from: Date())
            report.steps[index].routeAfter = stepRouteAfter.oneLineSummary
            report.steps[index].outcome = outcome
            report.steps[index].stopReason = finalStopReason

            // Persist immediately after step completes or halts.
            saveCheckpoint()
            fputs("HDMI_PROBE_EXP_AVR DONE  [\(index + 1)/\(experiments.count)] \(report.steps[index].summaryLine)\n", stderr)
            onStatusChange(
                "Finished \(index + 1)/\(experiments.count) — \(kind.displayTitle)",
                report.steps[index].summaryLine,
                report
            )

            // Brief quiet gap between independent experiments (unless halted on media-services reset).
            if !report.haltedDueToMediaServicesReset && index + 1 < experiments.count {
                Thread.sleep(forTimeInterval: 0.4)
            }
        }

        saveCheckpoint()
        let finalHeadline = report.haltedDueToMediaServicesReset
            ? "Experimental AVR Test Halted (Media Services Reset)"
            : "Experimental AVR Test Complete"
        let finalDetail = report.haltReason ?? "Checkpoints saved to disk. Report what your AVR display showed for each step."
        onStatusChange(finalHeadline, finalDetail, report)
        return report
    }

    private func loadFixture(
        for kind: ExperimentalAVRExperimentKind,
        preferAudibleTone: Bool
    ) -> SampleCatalog.LoadedExperimentalFixture? {
        switch kind {
        case .trueHDMTCT, .trueHDMTCPlus768k, .trueHDMTCPlus48k:
            return SampleCatalog.loadExperimentalTrueHD(preferAudibleTone: preferAudibleTone)
        case .dtsCoreCAC3:
            return SampleCatalog.loadExperimentalDTS(preferHDExtension: false, preferAudibleTone: preferAudibleTone)
        case .dtsHDMAMTCPlus768k:
            return SampleCatalog.loadExperimentalDTS(preferHDExtension: true, preferAudibleTone: preferAudibleTone)
        }
    }

    private func buildBurstsAndASBD(
        for kind: ExperimentalAVRExperimentKind,
        fixtureData: Data
    ) throws -> (bursts: [Data], asbd: AudioStreamBasicDescription) {
        let packetizer = IEC61937Packetizer(bigEndian: false)
        switch kind {
        case .trueHDMTCT, .trueHDMTCPlus768k, .trueHDMTCPlus48k:
            let frames = try ElementaryFrameParser.splitTrueHD(fixtureData)
            var bursts: [Data] = []
            for f in frames {
                bursts.append(contentsOf: try packetizer.packetizeTrueHD(f.data).map(\.data))
            }
            guard !bursts.isEmpty else {
                throw IEC61937Error.invalidFrame("TrueHD MAT 2.0 packetizer produced zero bursts.")
            }
            return (bursts, kind.requestedASBD)

        case .dtsCoreCAC3:
            let frames = try ElementaryFrameParser.splitDTS(fixtureData)
            let bursts = try frames.map { try packetizer.packetizeDTS($0.data, dtsHDRate: 0) }
            guard let first = bursts.first else {
                throw IEC61937Error.invalidFrame("DTS core packetizer produced zero bursts.")
            }
            let periodBytes = UInt32(first.periodBytes)
            let fpp = periodBytes / 4
            let asbd = AudioStreamBasicDescription(
                mSampleRate: first.carrierSampleRate,
                mFormatID: kAudioFormat60958AC3,
                mFormatFlags: ProbedFormatCandidate.nonMixableInt16Flags,
                mBytesPerPacket: periodBytes,
                mFramesPerPacket: fpp,
                mBytesPerFrame: 4,
                mChannelsPerFrame: 2,
                mBitsPerChannel: 16,
                mReserved: 0
            )
            return (bursts.map(\.data), asbd)

        case .dtsHDMAMTCPlus768k:
            let frames = try ElementaryFrameParser.splitDTS(fixtureData)
            let bursts = try frames.map { try packetizer.packetizeDTS($0.data, dtsHDRate: 768_000) }
            guard let first = bursts.first else {
                throw IEC61937Error.invalidFrame("DTS-HD Type IV HBR packetizer produced zero bursts.")
            }
            let periodBytes = UInt32(first.periodBytes)
            let fpp = periodBytes / 4
            let asbd = AudioStreamBasicDescription(
                mSampleRate: 768_000,
                mFormatID: FourCC.make("mtc+"),
                mFormatFlags: ProbedFormatCandidate.nonMixableInt16Flags,
                mBytesPerPacket: periodBytes,
                mFramesPerPacket: fpp,
                mBytesPerFrame: 4,
                mChannelsPerFrame: 2,
                mBitsPerChannel: 16,
                mReserved: 0
            )
            return (bursts.map(\.data), asbd)
        }
    }

    public static func isHDMIOnly(_ route: RouteSnapshot) -> Bool {
        !route.ports.isEmpty && route.ports.allSatisfy {
            $0.portType.caseInsensitiveCompare("HDMI") == .orderedSame
                || $0.portType.caseInsensitiveCompare("HDMIOutput") == .orderedSame
        }
    }
}
