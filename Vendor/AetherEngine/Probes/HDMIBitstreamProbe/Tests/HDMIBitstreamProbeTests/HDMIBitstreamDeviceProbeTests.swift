import Foundation
import AVFoundation
import AudioToolbox
import CoreAudioTypes
import XCTest
@testable import HDMIBitstreamProbeCore

/// Safety regressions and one silent, guided HDMI diagnostic.
final class HDMIBitstreamDeviceProbeTests: XCTestCase {
    func testSafePolicyBlocksPCMCarrierIEC61937ByDefault() {
        let asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: ProbedFormatCandidate.signedInt16PackedFlags,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        let outcome = SampleBufferRendererExperiment().runSubmission(
            id: "test_pcm_carrier_blocked",
            codecLabel: "PCM-carried IEC 61937",
            asbd: asbd,
            packets: [Data(count: 6_144)],
            framesPerPacket: 1,
            compressedPacket: false,
            policy: .safeDefault
        )
        XCTAssertNotEqual(outcome.openStatus, noErr)
        XCTAssertTrue(outcome.notes.contains { $0.contains("BLOCKED by ProbeSafetyPolicy") })
        XCTAssertFalse(outcome.hardwareAVRVerified)
    }

    func testSafeDiscoveryMatrixSkipsWithoutHDMI() throws {
        let routeGuard = ProbeRunGuard()
        guard !routeGuard.checkHDMI() else {
            throw XCTSkip("Discovery tests are restricted to a non-HDMI simulator route.")
        }

        let report = ProbeRunner().runSafeDiscoveryMatrix()
        XCTAssertNotNil(report.discoverySkipReason)
        XCTAssertTrue(report.discoverySkipReason?.localizedCaseInsensitiveContains("HDMI") == true)
        XCTAssertFalse(report.capabilityAudit.initialRoute.oneLineSummary.isEmpty)
        XCTAssertTrue(report.capabilityAudit.sampleRateMatrix.isEmpty)
        XCTAssertTrue(report.capabilityAudit.channelCountMatrix.isEmpty)
        XCTAssertTrue(report.capabilityAudit.formatPropertyMatrix.isEmpty)
        XCTAssertTrue(report.capabilityAudit.outputAudioUnits.isEmpty)
        XCTAssertTrue(report.remoteIOHardwareFormats.isEmpty)
        XCTAssertTrue(report.audioQueueNegotiation.isEmpty)
        XCTAssertTrue(report.sampleBufferRendererNegotiation.isEmpty)
        XCTAssertTrue(report.remoteIOCompressedNegotiation.isEmpty)
        XCTAssertTrue(report.playbackExperiments.isEmpty)
        XCTAssertFalse(ProbedFormatCandidate.negotiationMatrix.isEmpty)
        let encodedReport = try JSONEncoder().encode(report)
        XCTAssertFalse(encodedReport.isEmpty)
    }

    func testMTCPlusSubmissionIsBlockedBeforeRendererCreation() throws {
        let candidate = try XCTUnwrap(
            ProbedFormatCandidate.negotiationMatrix.first { $0.formatIDFourCC == "mtc+" }
        )
        let outcome = SampleBufferRendererExperiment().runSubmission(
            id: "test_blocked_mtc_plus",
            codecLabel: "TrueHD MAT 2.0",
            asbd: candidate.asbd,
            packets: [Data(count: Int(candidate.bytesPerPacket))],
            framesPerPacket: Int(candidate.framesPerPacket),
            compressedPacket: true,
            policy: .safeDefault
        )

        XCTAssertNotEqual(outcome.openStatus, noErr)
        XCTAssertEqual(outcome.rendererStatus, "not started")
        XCTAssertEqual(outcome.packetsSubmitted, 0)
        XCTAssertNil(outcome.startStatus)
        XCTAssertTrue(outcome.notes.contains { $0.localizedCaseInsensitiveContains("blocked") })
        XCTAssertTrue(outcome.notes.contains { $0.contains("mtc+") })
        XCTAssertFalse(outcome.hardwareAVRVerified)
    }

    func testEmptyPacketListIsRejectedBeforeRendererCreation() throws {
        let candidate = try XCTUnwrap(
            ProbedFormatCandidate.negotiationMatrix.first { $0.id == "ac3_48k_6ch" }
        )
        let outcome = SampleBufferRendererExperiment().runSubmission(
            id: "test_empty_packets",
            codecLabel: "AC-3",
            asbd: candidate.asbd,
            packets: [],
            framesPerPacket: Int(candidate.framesPerPacket),
            compressedPacket: true,
            policy: .safeDefault
        )

        XCTAssertEqual(outcome.openStatus, kAudio_ParamError)
        XCTAssertEqual(outcome.rendererStatus, "not started")
        XCTAssertEqual(outcome.packetsSubmitted, 0)
        XCTAssertTrue(outcome.notes.contains { $0.contains("No nonempty packets") })
        XCTAssertFalse(outcome.hardwareAVRVerified)
    }

    func testProbeRunGuardStopsBeforeSubmittingOnNonHDMIRoute() throws {
        let runGuard = ProbeRunGuard()
        guard !runGuard.checkHDMI() else {
            throw XCTSkip("This guard regression must run on a non-HDMI simulator route.")
        }
        XCTAssertNotNil(runGuard.stopReason)

        let candidate = try XCTUnwrap(
            ProbedFormatCandidate.negotiationMatrix.first { $0.id == "ac3_48k_6ch" }
        )
        let sample = try XCTUnwrap(SampleCatalog.loadSample(
            for: .ac3,
            preferAudibleTone: false,
            bundledOnly: true,
            requireSilentFixture: true
        ))
        let frame = try XCTUnwrap(try ElementaryFrameParser.splitAC3(sample.data).first)
        let outcome = SampleBufferRendererExperiment().runSubmission(
            id: "test_non_hdmi_guard",
            codecLabel: "AC-3 silent fixture",
            asbd: candidate.asbd,
            packets: [frame.data],
            framesPerPacket: Int(candidate.framesPerPacket),
            compressedPacket: true,
            policy: .safeDefault,
            runGuard: runGuard
        )

        XCTAssertNotEqual(outcome.openStatus, noErr)
        XCTAssertEqual(outcome.rendererStatus, "not started")
        XCTAssertEqual(outcome.packetsSubmitted, 0)
        XCTAssertNotNil(outcome.abortReason)
        XCTAssertTrue(outcome.notes.contains { $0.localizedCaseInsensitiveContains("blocked") })
        XCTAssertFalse(outcome.softwarePlaybackSucceeded)
        XCTAssertFalse(outcome.hardwareAVRVerified)
    }

    func testBundledAutomatedFixturesAreExactAndSilent() throws {
        for codec in [TargetBitstreamCodec.ac3, .dts, .eac3, .eac3Atmos, .trueHD] {
            let sample = try XCTUnwrap(SampleCatalog.loadSample(
                for: codec,
                preferAudibleTone: false,
                bundledOnly: true,
                requireSilentFixture: true
            ), "Expected an exact bundled silent fixture for \(codec.rawValue)")
            XCTAssertTrue(sample.isDigitalSilenceFixture, "\(codec.rawValue) must be silent")
            XCTAssertEqual(sample.source, "bundled silent fixture")
            XCTAssertFalse(sample.data.isEmpty)
        }

        for codec in [TargetBitstreamCodec.trueHDAtmos, .dtsHDMA, .dtsX] {
            XCTAssertNil(SampleCatalog.loadSample(
                for: codec,
                preferAudibleTone: false,
                bundledOnly: true,
                requireSilentFixture: true
            ), "A related codec fixture must not substitute for \(codec.rawValue)")
        }
    }

    func testRendererAcceptanceWithoutClockProgressIsNotSoftwarePlaybackSuccess() {
        let acceptedButStalled = ExperimentOutcome.isSoftwarePlaybackSuccess(
            packetsSubmitted: 4,
            startStatus: noErr,
            rendererStatus: "rendering",
            syncStartTimeSeconds: 0.5,
            syncTimeSeconds: 0.5,
            rendererError: nil,
            abortReason: nil,
            automaticFlushCount: 0
        )
        XCTAssertFalse(acceptedButStalled)

        let progressed = ExperimentOutcome.isSoftwarePlaybackSuccess(
            packetsSubmitted: 4,
            startStatus: noErr,
            rendererStatus: "rendering",
            syncStartTimeSeconds: 0.5,
            syncTimeSeconds: 0.75,
            rendererError: nil,
            abortReason: nil,
            automaticFlushCount: 0
        )
        XCTAssertTrue(progressed)

        let flushed = ExperimentOutcome.isSoftwarePlaybackSuccess(
            packetsSubmitted: 4,
            startStatus: noErr,
            rendererStatus: "rendering",
            syncStartTimeSeconds: 0.5,
            syncTimeSeconds: 0.75,
            rendererError: nil,
            abortReason: nil,
            automaticFlushCount: 1
        )
        XCTAssertFalse(flushed)
    }

    func testSilentGuidedHDMIProbe() throws {
        let runner = ProbeRunner()
        let report = runner.runGuidedAVRTest(audibleTone: false, stepDurationSeconds: 5.0) { _, _ in }
        let data = try JSONEncoder().encode(report)
        let json = String(decoding: data, as: UTF8.self)
        fputs("HDMI_PROBE_GUIDED_JSON \(json)\n", stderr)

        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "hdmi-bitstream-guided-report.json"
        attachment.lifetime = .keepAlways
        add(attachment)

        XCTAssertFalse(report.audibleToneMode)
        XCTAssertFalse(report.steps.isEmpty)
        XCTAssertEqual(report.avrConfirmation, "unknown — no external AVR observation was entered")
        XCTAssertTrue(report.steps.allSatisfy { !$0.hardwareAVRVerified && $0.externalAVRObservation == nil })
        XCTAssertTrue(report.steps.allSatisfy { step in
            guard let source = step.source else { return true }
            return source.contains("bundled silent fixture")
        }, "Every submitted fixture must come from the bundled silent sample set")

        if report.discovery.discoverySkipReason != nil {
            XCTAssertTrue(report.steps.allSatisfy {
                $0.statusLine.localizedCaseInsensitiveHasPrefix("SKIPPED:")
            }, "A non-HDMI route must skip every step before renderer submission")
            XCTAssertTrue(report.steps.allSatisfy { ($0.outcome?.packetsSubmitted ?? 0) == 0 })
        }
    }

    // MARK: - Three-Tier Safety & Experimental AVR Isolation Regressions

    func testExperimentalAVRRunnerBlocksAutomatedAndStandardPolicies() throws {
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("exp-policy-blocked-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        for policy in [ProbeSafetyPolicy.safeDefault, ProbeSafetyPolicy.standardGuided] {
            let report = ExperimentalAVRRunner().runSuite(
                experiments: [.trueHDMTCT, .trueHDMTCPlus768k],
                audibleTone: false,
                stepDurationSeconds: 1.0,
                policy: policy,
                checkpointURL: tmpFile
            )
            XCTAssertNotNil(report.haltReason)
            XCTAssertTrue(report.steps.allSatisfy { $0.state == .blockedByPolicy })
            XCTAssertTrue(report.steps.allSatisfy { $0.outcome == nil })
            let persisted = try XCTUnwrap(ExperimentalAVRRunner.loadPersistedReport(from: tmpFile))
            XCTAssertEqual(persisted.runID, report.runID)
        }
    }

    func testExperimentalAVRRunnerEnforcesHDMIOnlyAndPersistsCheckpoint() throws {
        let routeGuard = ProbeRunGuard()
        guard !routeGuard.checkHDMI() else {
            throw XCTSkip("Non-HDMI guard check applies only on non-HDMI simulator/host routes.")
        }

        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("exp-non-hdmi-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let report = ExperimentalAVRRunner().runSuite(
            experiments: ExperimentalAVRExperimentKind.allCases,
            audibleTone: false,
            stepDurationSeconds: 1.0,
            policy: .experimentalAVR,
            checkpointURL: tmpFile
        )
        XCTAssertTrue(report.steps.allSatisfy { $0.state == .blockedNonHDMI })
        XCTAssertTrue(report.steps.allSatisfy { $0.outcome == nil })
        let persisted = try XCTUnwrap(ExperimentalAVRRunner.loadPersistedReport(from: tmpFile))
        XCTAssertEqual(persisted.steps.count, ExperimentalAVRExperimentKind.allCases.count)
        XCTAssertTrue(persisted.steps.allSatisfy { $0.state == .blockedNonHDMI })
    }

    func testExperimentalFixtureInspectionDistinguishesCoreFromHD() throws {
        let thd = try XCTUnwrap(SampleCatalog.loadExperimentalTrueHD(preferAudibleTone: false))
        XCTAssertFalse(thd.descriptor.isGenuineHDOrAtmos, "Bundled TrueHD 5.1 fixture must not be labeled genuine Atmos")
        XCTAssertTrue(thd.descriptor.bitstreamSummary.contains("TrueHD"))

        let dts = try XCTUnwrap(SampleCatalog.loadExperimentalDTS(preferHDExtension: true, preferAudibleTone: false))
        XCTAssertFalse(dts.descriptor.isGenuineHDOrAtmos, "Bundled DTS Core fixture must not be labeled genuine DTS-HD/DTS:X")
        XCTAssertTrue(dts.descriptor.bitstreamSummary.contains("DTS Core only"))

        // Synthetic DTS Core + ExSS (0x64582025) must be detected as genuine HD extension.
        let coreFrame = try XCTUnwrap(try ElementaryFrameParser.splitDTS(dts.data).first)
        var syntheticHD = coreFrame.data
        syntheticHD.append(contentsOf: [0x64, 0x58, 0x20, 0x25, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0xAA, 0xBB])
        let (isHD, summary) = SampleCatalog.inspectDTSBitstream(syntheticHD)
        XCTAssertTrue(isHD)
        XCTAssertTrue(summary.contains("ExSS"))
    }
}

/// Intentional, opt-in hardware AVR experiment suite.
/// Excluded from default `HDMIBitstreamProbe.xcscheme` automated test runs via `<SkippedTests>`;
/// invoke explicitly with `-only-testing:HDMIBitstreamProbeTests/ExperimentalAVRDeviceTest` on an
/// Apple TV 4K connected via HDMI with receiver volume set low.
final class ExperimentalAVRDeviceTest: XCTestCase {
    func testControlledExperimentalAVRSuiteOnHDMI() throws {
        let snap = AudioRouteInspector.currentSnapshot()
        guard ExperimentalAVRRunner.isHDMIOnly(snap) else {
            throw XCTSkip("Experimental AVR suite requires an active HDMI route (current: \(snap.oneLineSummary)).")
        }

        let runner = ExperimentalAVRRunner()
        let report = runner.runSuite(
            experiments: ExperimentalAVRExperimentKind.allCases,
            audibleTone: false,
            stepDurationSeconds: 3.0,
            policy: .experimentalAVR
        )

        let data = try JSONEncoder().encode(report)
        let json = String(decoding: data, as: UTF8.self)
        fputs("HDMI_PROBE_EXP_AVR_JSON \(json)\n", stderr)

        // Verify persisted checkpoint survived the run intact.
        let persisted = try XCTUnwrap(ExperimentalAVRRunner.loadPersistedReport())
        XCTAssertEqual(persisted.runID, report.runID)
        XCTAssertEqual(persisted.steps.count, ExperimentalAVRExperimentKind.allCases.count)
        XCTAssertTrue(persisted.steps.allSatisfy { !$0.hardwareAVRVerified })
    }
}

private extension String {
    func localizedCaseInsensitiveHasPrefix(_ prefix: String) -> Bool {
        range(of: prefix, options: [.anchored, .caseInsensitive]) != nil
    }
}
