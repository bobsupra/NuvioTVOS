import Foundation
import CoreAudioTypes
import AudioToolbox
import AVFoundation

/// Cancels a probe run when the output route or audio session becomes unsafe.
/// The route is observed only; this type never activates or reconfigures the session.
public final class ProbeRunGuard: @unchecked Sendable {
    private let lock = NSLock()
    private let startingRouteIdentity: String
    private var latchedStopReason: String?
    private var observers: [NSObjectProtocol] = []

    public init() {
        startingRouteIdentity = AudioRouteInspector.currentOutputRouteIdentity()

        #if os(tvOS) || os(iOS)
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            // Route notifications can be caused by harmless format preference changes during
            // capability discovery. Only a changed physical output identity cancels the run.
            _ = self?.checkHDMI()
        })
        let stopEvents: [(Notification.Name, String)] = [
            (AVAudioSession.interruptionNotification, "Audio session was interrupted."),
            (AVAudioSession.mediaServicesWereLostNotification, "Audio media services were lost."),
            (AVAudioSession.mediaServicesWereResetNotification, "Audio media services were reset.")
        ]
        observers.append(contentsOf: stopEvents.map { name, reason in
            center.addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                self?.latchStop(reason)
            }
        })
        #endif
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    public var stopReason: String? {
        lock.lock()
        defer { lock.unlock() }
        return latchedStopReason
    }

    public var mediaServicesInterruptedOrReset: Bool {
        guard let reason = stopReason else { return false }
        return reason.localizedCaseInsensitiveContains("media services")
    }

    /// Returns true only while the original active output remains HDMI and no stop event occurred.
    @discardableResult
    public func checkHDMI() -> Bool {
        lock.lock()
        let alreadyStopped = latchedStopReason != nil
        lock.unlock()
        guard !alreadyStopped else { return false }

        let snapshot = AudioRouteInspector.currentSnapshot()
        guard !snapshot.ports.isEmpty, snapshot.ports.allSatisfy({ Self.isHDMIPort($0.portType) }) else {
            latchStop("Active output route is not HDMI.")
            return false
        }
        guard AudioRouteInspector.currentOutputRouteIdentity() == startingRouteIdentity else {
            latchStop("Audio route changed during the probe.")
            return false
        }
        return stopReason == nil
    }

    private func latchStop(_ reason: String) {
        lock.lock()
        if latchedStopReason == nil { latchedStopReason = reason }
        lock.unlock()
    }

    private static func isHDMIPort(_ portType: String) -> Bool {
        return portType.caseInsensitiveCompare("HDMI") == .orderedSame
            || portType.caseInsensitiveCompare("HDMIOutput") == .orderedSame
    }
}

/// FourCC helpers and CoreAudio compressed/IEC 61937 format descriptors.
public enum FourCC {
    public static func make(_ string: String) -> UInt32 {
        precondition(string.utf8.count == 4, "FourCC must be 4 ASCII bytes")
        return string.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    public static func string(_ code: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]
        if bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) {
            return String(decoding: bytes, as: UTF8.self)
        }
        return String(format: "0x%08X", code)
    }

    public static func formatOSStatus(_ status: OSStatus) -> String {
        if status == noErr {
            return "0 (noErr)"
        }
        let u = UInt32(bitPattern: status)
        let bytes: [UInt8] = [
            UInt8((u >> 24) & 0xFF),
            UInt8((u >> 16) & 0xFF),
            UInt8((u >> 8) & 0xFF),
            UInt8(u & 0xFF),
        ]
        if bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) {
            let text = String(decoding: bytes, as: UTF8.self)
            return "\(status) ('\(text)')"
        }
        return "\(status)"
    }
}

/// Target bitstream codecs evaluated by HDMIBitstreamProbe, in the recommended test progression.
public enum TargetBitstreamCodec: String, CaseIterable, Codable, Sendable {
    case ac3 = "ac3"
    case dts = "dts"
    case eac3 = "eac3"
    case eac3Atmos = "eac3_atmos"
    case trueHD = "truehd"
    case trueHDAtmos = "truehd_atmos"
    case dtsHDMA = "dtshd_ma"
    case dtsX = "dtsx"

    public var displayName: String {
        switch self {
        case .ac3: return "Dolby Digital (AC-3)"
        case .dts: return "DTS Core"
        case .eac3: return "Dolby Digital Plus (E-AC-3)"
        case .eac3Atmos: return "Dolby Digital Plus / Atmos (E-AC-3 JOC)"
        case .trueHD: return "Dolby TrueHD"
        case .trueHDAtmos: return "Dolby TrueHD / Atmos (MAT 2.0)"
        case .dtsHDMA: return "DTS-HD Master Audio"
        case .dtsX: return "DTS:X"
        }
    }

    /// Expected IEC 60958 frame rate on the HDMI link for IEC 61937 transport.
    public var iec60958SampleRate: Double {
        switch self {
        case .ac3, .dts:
            return 48_000
        case .eac3, .eac3Atmos:
            return 192_000
        case .trueHD, .trueHDAtmos, .dtsHDMA, .dtsX:
            return 768_000
        }
    }

    /// True if HDMI High Bit Rate (HBR, 24.576 Mbps) packet transport is required for full bitrate.
    public var requiresHDMIHBR: Bool {
        switch self {
        case .trueHD, .trueHDAtmos, .dtsHDMA, .dtsX:
            return true
        case .ac3, .dts, .eac3, .eac3Atmos:
            return false
        }
    }
}

/// CoreAudio format descriptors probed across AudioQueue, AVSampleBufferAudioRenderer, and RemoteIO.
///
/// Explicitly distinguishes public CoreAudioTypes SDK constants from experimental HDMI physical
/// format IDs observed on Apple Silicon macOS (mpv-player/mpv#18783).
public struct ProbedFormatCandidate: Identifiable, Codable, Sendable {
    public let id: String
    public let label: String
    public let formatID: UInt32
    public let formatIDFourCC: String
    public let isPublicSDKConstant: Bool
    public let sampleRate: Double
    public let channelsPerFrame: UInt32
    public let bitsPerChannel: UInt32
    public let bytesPerFrame: UInt32
    public let framesPerPacket: UInt32
    public let bytesPerPacket: UInt32
    public let formatFlags: UInt32
    public let expectsIEC61937Burst: Bool
    public let notes: String

    public init(
        id: String,
        label: String,
        formatID: UInt32,
        isPublicSDKConstant: Bool,
        sampleRate: Double,
        channelsPerFrame: UInt32,
        bitsPerChannel: UInt32,
        bytesPerFrame: UInt32,
        framesPerPacket: UInt32,
        bytesPerPacket: UInt32,
        formatFlags: UInt32,
        expectsIEC61937Burst: Bool,
        notes: String
    ) {
        self.id = id
        self.label = label
        self.formatID = formatID
        self.formatIDFourCC = FourCC.string(formatID)
        self.isPublicSDKConstant = isPublicSDKConstant
        self.sampleRate = sampleRate
        self.channelsPerFrame = channelsPerFrame
        self.bitsPerChannel = bitsPerChannel
        self.bytesPerFrame = bytesPerFrame
        self.framesPerPacket = framesPerPacket
        self.bytesPerPacket = bytesPerPacket
        self.formatFlags = formatFlags
        self.expectsIEC61937Burst = expectsIEC61937Burst
        self.notes = notes
    }

    public var asbd: AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: formatID,
            mFormatFlags: formatFlags,
            mBytesPerPacket: bytesPerPacket,
            mFramesPerPacket: framesPerPacket,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channelsPerFrame,
            mBitsPerChannel: bitsPerChannel,
            mReserved: 0
        )
    }

    /// Standard non-mixable 16-bit integer packed flags reported by macOS CoreAudio HDMI drivers (`0x4C`).
    public static let nonMixableInt16Flags: UInt32 =
        kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonMixable

    public static let signedInt16PackedFlags: UInt32 =
        kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked

    /// Complete negotiation matrix covering public SDK compressed formats and mpv#18783 HDMI FourCCs.
    public static let negotiationMatrix: [ProbedFormatCandidate] = [
        // 48 kHz IEC 61937 (1.536 Mbps) — AC-3 & DTS Core
        ProbedFormatCandidate(
            id: "cac3_48k_0x4c",
            label: "60958 AC-3 ('cac3') 48kHz 2ch flags=0x4C",
            formatID: kAudioFormat60958AC3,
            isPublicSDKConstant: true,
            sampleRate: 48_000,
            channelsPerFrame: 2,
            bitsPerChannel: 16,
            bytesPerFrame: 4,
            framesPerPacket: 1536,
            bytesPerPacket: 6144,
            formatFlags: nonMixableInt16Flags,
            expectsIEC61937Burst: true,
            notes: "Public kAudioFormat60958AC3 with macOS HDMI physical flags (0x4C)"
        ),
        ProbedFormatCandidate(
            id: "cac3_48k_0x0",
            label: "60958 AC-3 ('cac3') 48kHz 2ch flags=0",
            formatID: kAudioFormat60958AC3,
            isPublicSDKConstant: true,
            sampleRate: 48_000,
            channelsPerFrame: 2,
            bitsPerChannel: 16,
            bytesPerFrame: 4,
            framesPerPacket: 1536,
            bytesPerPacket: 6144,
            formatFlags: 0,
            expectsIEC61937Burst: true,
            notes: "Public kAudioFormat60958AC3 with zero flags"
        ),
        ProbedFormatCandidate(
            id: "ac3_48k_6ch",
            label: "Raw AC-3 ('ac-3') 48kHz 6ch",
            formatID: kAudioFormatAC3,
            isPublicSDKConstant: true,
            sampleRate: 48_000,
            channelsPerFrame: 6,
            bitsPerChannel: 0,
            bytesPerFrame: 0,
            framesPerPacket: 1536,
            bytesPerPacket: 0,
            formatFlags: 0,
            expectsIEC61937Burst: false,
            notes: "Public kAudioFormatAC3 elementary frames (system typically decodes to LPCM unless sink forces Dolby Digital)"
        ),
        ProbedFormatCandidate(
            id: "aes3_48k",
            label: "AES3 ('aes3') 48kHz 2ch",
            formatID: kAudioFormatAES3,
            isPublicSDKConstant: true,
            sampleRate: 48_000,
            channelsPerFrame: 2,
            bitsPerChannel: 16,
            bytesPerFrame: 4,
            framesPerPacket: 1,
            bytesPerPacket: 4,
            formatFlags: nonMixableInt16Flags,
            expectsIEC61937Burst: true,
            notes: "Public kAudioFormatAES3 @ 48 kHz"
        ),
        ProbedFormatCandidate(
            id: "aes3_192k",
            label: "AES3 ('aes3') 192kHz 2ch",
            formatID: kAudioFormatAES3,
            isPublicSDKConstant: true,
            sampleRate: 192_000,
            channelsPerFrame: 2,
            bitsPerChannel: 16,
            bytesPerFrame: 4,
            framesPerPacket: 1,
            bytesPerPacket: 4,
            formatFlags: nonMixableInt16Flags,
            expectsIEC61937Burst: true,
            notes: "Public kAudioFormatAES3 @ 192 kHz"
        ),
        ProbedFormatCandidate(
            id: "aes3_768k",
            label: "AES3 ('aes3') 768kHz 2ch",
            formatID: kAudioFormatAES3,
            isPublicSDKConstant: true,
            sampleRate: 768_000,
            channelsPerFrame: 2,
            bitsPerChannel: 16,
            bytesPerFrame: 4,
            framesPerPacket: 1,
            bytesPerPacket: 4,
            formatFlags: nonMixableInt16Flags,
            expectsIEC61937Burst: true,
            notes: "Public kAudioFormatAES3 @ 768 kHz HBR"
        ),

        // 192 kHz IEC 61937 (6.144 Mbps) — E-AC-3 / E-AC-3 Atmos / 192kHz DTS-HD
        ProbedFormatCandidate(
            id: "ec3_48k_6ch",
            label: "Raw E-AC-3 ('ec-3') 48kHz 6ch",
            formatID: kAudioFormatEnhancedAC3,
            isPublicSDKConstant: true,
            sampleRate: 48_000,
            channelsPerFrame: 6,
            bitsPerChannel: 0,
            bytesPerFrame: 0,
            framesPerPacket: 1536,
            bytesPerPacket: 0,
            formatFlags: 0,
            expectsIEC61937Burst: false,
            notes: "Public kAudioFormatEnhancedAC3 elementary frames"
        ),
        ProbedFormatCandidate(
            id: "cec3_192k",
            label: "IEC61937 E-AC-3 ('cec3') 192kHz 2ch",
            formatID: FourCC.make("cec3"),
            isPublicSDKConstant: false,
            sampleRate: 192_000,
            channelsPerFrame: 2,
            bitsPerChannel: 16,
            bytesPerFrame: 4,
            framesPerPacket: 6144,
            bytesPerPacket: 24_576,
            formatFlags: nonMixableInt16Flags,
            expectsIEC61937Burst: true,
            notes: "macOS Apple Silicon HDMI physical FourCC for E-AC-3 5.1/7.1 (mpv#18783)"
        ),
        ProbedFormatCandidate(
            id: "ccplus3_192k",
            label: "IEC61937 E-AC-3 Atmos ('cc+3') 192kHz 2ch",
            formatID: FourCC.make("cc+3"),
            isPublicSDKConstant: false,
            sampleRate: 192_000,
            channelsPerFrame: 2,
            bitsPerChannel: 16,
            bytesPerFrame: 4,
            framesPerPacket: 6144,
            bytesPerPacket: 24_576,
            formatFlags: nonMixableInt16Flags,
            expectsIEC61937Burst: true,
            notes: "macOS Apple Silicon HDMI physical FourCC for E-AC-3 + JOC Atmos (mpv#18783)"
        ),
        ProbedFormatCandidate(
            id: "cdplus3_192k",
            label: "IEC61937 E-AC-3 Atmos alt ('cd+3') 192kHz 2ch",
            formatID: FourCC.make("cd+3"),
            isPublicSDKConstant: false,
            sampleRate: 192_000,
            channelsPerFrame: 2,
            bitsPerChannel: 16,
            bytesPerFrame: 4,
            framesPerPacket: 6144,
            bytesPerPacket: 24_576,
            formatFlags: nonMixableInt16Flags,
            expectsIEC61937Burst: true,
            notes: "macOS Apple Silicon HDMI alt FourCC for E-AC-3 + JOC Atmos (mpv#18783)"
        ),

        // 768 kHz HDMI HBR (24.576 Mbps) — TrueHD / Dolby MAT 2.0 / DTS-HD MA / DTS:X
        ProbedFormatCandidate(
            id: "mtct_768k",
            label: "Dolby MAT / TrueHD ('mtct') 768kHz 2ch",
            formatID: FourCC.make("mtct"),
            isPublicSDKConstant: false,
            sampleRate: 768_000,
            channelsPerFrame: 2,
            bitsPerChannel: 16,
            bytesPerFrame: 4,
            framesPerPacket: 15_360,
            bytesPerPacket: 61_440,
            formatFlags: nonMixableInt16Flags,
            expectsIEC61937Burst: true,
            notes: "macOS Apple Silicon HDMI physical FourCC for 61440-byte MAT 2.0 / TrueHD HBR (mpv#18783)"
        ),
        ProbedFormatCandidate(
            id: "mtcplus_768k",
            label: "Dolby MAT + Atmos ('mtc+') 768kHz 2ch",
            formatID: FourCC.make("mtc+"),
            isPublicSDKConstant: false,
            sampleRate: 768_000,
            channelsPerFrame: 2,
            bitsPerChannel: 16,
            bytesPerFrame: 4,
            framesPerPacket: 15_360,
            bytesPerPacket: 61_440,
            formatFlags: nonMixableInt16Flags,
            expectsIEC61937Burst: true,
            notes: "macOS Apple Silicon HDMI physical FourCC for 61440-byte MAT 2.0 + Atmos HBR (mpv#18783)"
        ),

        // Raw non-Apple compressed FourCCs (expected to fail unless system registers decoders/passthrough)
        ProbedFormatCandidate(
            id: "dts_raw_48k",
            label: "Raw DTS ('dts ') 48kHz 6ch",
            formatID: FourCC.make("dts "),
            isPublicSDKConstant: false,
            sampleRate: 48_000,
            channelsPerFrame: 6,
            bitsPerChannel: 0,
            bytesPerFrame: 0,
            framesPerPacket: 512,
            bytesPerPacket: 0,
            formatFlags: 0,
            expectsIEC61937Burst: false,
            notes: "Negative-control check for raw DTS FourCC"
        ),
        ProbedFormatCandidate(
            id: "mlpa_raw_48k",
            label: "Raw TrueHD ('mlpa') 48kHz 8ch",
            formatID: FourCC.make("mlpa"),
            isPublicSDKConstant: false,
            sampleRate: 48_000,
            channelsPerFrame: 8,
            bitsPerChannel: 0,
            bytesPerFrame: 0,
            framesPerPacket: 40,
            bytesPerPacket: 0,
            formatFlags: 0,
            expectsIEC61937Burst: false,
            notes: "Negative-control check for raw TrueHD ISO BMFF FourCC"
        ),
    ]
}

/// Serializable ASBD snapshot for structured probe reports.
public struct ASBDSnapshot: Codable, Sendable, Equatable {
    public let sampleRate: Double
    public let formatID: UInt32
    public let formatIDFourCC: String
    public let formatFlags: UInt32
    public let formatFlagsHex: String
    public let bytesPerPacket: UInt32
    public let framesPerPacket: UInt32
    public let bytesPerFrame: UInt32
    public let channelsPerFrame: UInt32
    public let bitsPerChannel: UInt32

    public init(_ asbd: AudioStreamBasicDescription) {
        self.sampleRate = asbd.mSampleRate
        self.formatID = asbd.mFormatID
        self.formatIDFourCC = FourCC.string(asbd.mFormatID)
        self.formatFlags = asbd.mFormatFlags
        self.formatFlagsHex = String(format: "0x%08X", asbd.mFormatFlags)
        self.bytesPerPacket = asbd.mBytesPerPacket
        self.framesPerPacket = asbd.mFramesPerPacket
        self.bytesPerFrame = asbd.mBytesPerFrame
        self.channelsPerFrame = asbd.mChannelsPerFrame
        self.bitsPerChannel = asbd.mBitsPerChannel
    }

    public var compactDescription: String {
        "\(formatIDFourCC) \(Int(sampleRate))Hz \(channelsPerFrame)ch \(bitsPerChannel)b flags=\(formatFlagsHex) bpp=\(bytesPerPacket) fpp=\(framesPerPacket) bpf=\(bytesPerFrame)"
    }
}

/// Explicit execution tier separating safe automated diagnostics, baseline guided HDMI checks,
/// and opt-in experimental TrueHD / DTS AVR passthrough research.
public enum ProbeExecutionTier: String, Codable, Sendable {
    case automatedDiagnostics = "automated_diagnostics"
    case standardGuided = "standard_guided"
    case experimentalAVR = "experimental_avr"
}

/// Safety policy preventing accidental PCM noise and isolating high-risk `'mtc+'` experiments
/// from automated and standard guided tests.
public struct ProbeSafetyPolicy: Codable, Sendable {
    public var tier: ProbeExecutionTier
    /// Whether `'mtc+'` buffer submission is permitted. MUST be `false` for automated & standard guided modes.
    public var allowMTCPlusSubmission: Bool
    /// MUST remain `false` unless operator has confirmed AVR volume is at minimum and explicitly
    /// opted into testing IEC 61937 bursts inside `kAudioFormatLinearPCM`.
    public var allowPCMCarrierIEC61937: Bool
    /// Enforce that every active output port is `HDMIOutput` before running playback experiments.
    public var requireHDMIOnly: Bool
    /// Immediately halt an experiment on `AVSampleBufferAudioRendererWasFlushedAutomatically`
    /// without flushing or resubmitting packets.
    public var stopImmediatelyOnAutomaticFlush: Bool
    /// Immediately abort an experiment (and remaining suite steps) on `mediaServicesWereReset`.
    public var stopImmediatelyOnMediaServicesReset: Bool
    /// Maximum continuous duration (seconds) of any experimental playback burst before auto-stop.
    public var maxPlaybackSeconds: Double
    /// Require digital-silence fixtures when running automated tests.
    public var requireSilentFixturesInAutomatedTests: Bool

    public static let safeDefault = ProbeSafetyPolicy(
        tier: .automatedDiagnostics,
        allowMTCPlusSubmission: false,
        allowPCMCarrierIEC61937: false,
        requireHDMIOnly: false,
        stopImmediatelyOnAutomaticFlush: true,
        stopImmediatelyOnMediaServicesReset: true,
        maxPlaybackSeconds: 6.0,
        requireSilentFixturesInAutomatedTests: true
    )

    public static let standardGuided = ProbeSafetyPolicy(
        tier: .standardGuided,
        allowMTCPlusSubmission: false,
        allowPCMCarrierIEC61937: false,
        requireHDMIOnly: false,
        stopImmediatelyOnAutomaticFlush: true,
        stopImmediatelyOnMediaServicesReset: true,
        maxPlaybackSeconds: 6.0,
        requireSilentFixturesInAutomatedTests: false
    )

    public static let experimentalAVR = ProbeSafetyPolicy(
        tier: .experimentalAVR,
        allowMTCPlusSubmission: true,
        allowPCMCarrierIEC61937: false,
        requireHDMIOnly: true,
        stopImmediatelyOnAutomaticFlush: true,
        stopImmediatelyOnMediaServicesReset: true,
        maxPlaybackSeconds: 6.0,
        requireSilentFixturesInAutomatedTests: false
    )

    public init(
        tier: ProbeExecutionTier = .automatedDiagnostics,
        allowMTCPlusSubmission: Bool = false,
        allowPCMCarrierIEC61937: Bool,
        requireHDMIOnly: Bool = false,
        stopImmediatelyOnAutomaticFlush: Bool = true,
        stopImmediatelyOnMediaServicesReset: Bool = true,
        maxPlaybackSeconds: Double = 6.0,
        requireSilentFixturesInAutomatedTests: Bool = true
    ) {
        self.tier = tier
        self.allowMTCPlusSubmission = allowMTCPlusSubmission
        self.allowPCMCarrierIEC61937 = allowPCMCarrierIEC61937
        self.requireHDMIOnly = requireHDMIOnly
        self.stopImmediatelyOnAutomaticFlush = stopImmediatelyOnAutomaticFlush
        self.stopImmediatelyOnMediaServicesReset = stopImmediatelyOnMediaServicesReset
        self.maxPlaybackSeconds = maxPlaybackSeconds
        self.requireSilentFixturesInAutomatedTests = requireSilentFixturesInAutomatedTests
    }
}

/// Reason an individual experiment terminated.
public enum ExperimentStopReason: String, Codable, Sendable {
    case completedDuration = "completed_duration"
    case blockedByPolicy = "blocked_by_policy"
    case blockedNonHDMIRoute = "blocked_non_hdmi_route"
    case openFailed = "open_failed"
    case automaticFlush = "automatic_flush"
    case rendererFailed = "renderer_failed"
    case mediaServicesReset = "media_services_reset"
    case missingOrInvalidSample = "missing_or_invalid_sample"
}

/// Result of a single negotiation or playback experiment step.
public struct ExperimentOutcome: Codable, Sendable, Identifiable {
    public let id: String
    public let backend: String
    public let codec: String
    public let requestedFormat: ASBDSnapshot
    public let negotiatedFormat: ASBDSnapshot?
    public let openStatus: Int32
    public let openStatusDescription: String
    public let startStatus: Int32?
    public let startStatusDescription: String?
    public let rendererError: String?
    public let routeBefore: String
    public let routeAfter: String
    public let packetsSubmitted: Int
    public let burstsCompleted: Int
    public let underruns: Int
    public let peakBurstOccupancyPercent: Double
    public let carrierBitrateMbps: Double
    public let dtsCoreFallbackCount: Int
    public let rendererStatus: String?
    public let syncTimeSeconds: Double?
    public let automaticFlushCount: Int
    public let mediaServicesResetDetected: Bool
    public let softwarePlaybackSucceeded: Bool
    public let abortReason: String?
    public let notes: [String]
    /// Explicitly never set to true by software alone; requires physical AVR / HDMI analyzer confirmation.
    public let hardwareAVRVerified: Bool

    /// Software evidence only: accepted startup is insufficient unless rendering and the
    /// synchronizer clock both progress without errors, automatic flushes, or an abort.
    public static func isSoftwarePlaybackSuccess(
        packetsSubmitted: Int,
        startStatus: OSStatus?,
        rendererStatus: String?,
        syncStartTimeSeconds: Double,
        syncTimeSeconds: Double,
        rendererError: String?,
        abortReason: String?,
        automaticFlushCount: Int,
        mediaServicesResetDetected: Bool = false
    ) -> Bool {
        packetsSubmitted > 0
            && startStatus == noErr
            && rendererStatus?.caseInsensitiveCompare("rendering") == .orderedSame
            && syncStartTimeSeconds.isFinite
            && syncTimeSeconds.isFinite
            && syncTimeSeconds > syncStartTimeSeconds
            && rendererError == nil
            && abortReason == nil
            && automaticFlushCount == 0
            && !mediaServicesResetDetected
    }

    public init(
        id: String,
        backend: String,
        codec: String,
        requestedFormat: ASBDSnapshot,
        negotiatedFormat: ASBDSnapshot? = nil,
        openStatus: OSStatus,
        startStatus: OSStatus? = nil,
        rendererError: String? = nil,
        routeBefore: String,
        routeAfter: String,
        packetsSubmitted: Int = 0,
        burstsCompleted: Int = 0,
        underruns: Int = 0,
        peakBurstOccupancyPercent: Double = 0,
        carrierBitrateMbps: Double = 0,
        dtsCoreFallbackCount: Int = 0,
        rendererStatus: String? = nil,
        syncTimeSeconds: Double? = nil,
        automaticFlushCount: Int = 0,
        mediaServicesResetDetected: Bool = false,
        softwarePlaybackSucceeded: Bool = false,
        abortReason: String? = nil,
        notes: [String] = []
    ) {
        self.id = id
        self.backend = backend
        self.codec = codec
        self.requestedFormat = requestedFormat
        self.negotiatedFormat = negotiatedFormat
        self.openStatus = openStatus
        self.openStatusDescription = FourCC.formatOSStatus(openStatus)
        self.startStatus = startStatus
        self.startStatusDescription = startStatus.map(FourCC.formatOSStatus)
        self.rendererError = rendererError
        self.routeBefore = routeBefore
        self.routeAfter = routeAfter
        self.packetsSubmitted = packetsSubmitted
        self.burstsCompleted = burstsCompleted
        self.underruns = underruns
        self.peakBurstOccupancyPercent = peakBurstOccupancyPercent
        self.carrierBitrateMbps = carrierBitrateMbps
        self.dtsCoreFallbackCount = dtsCoreFallbackCount
        self.rendererStatus = rendererStatus
        self.syncTimeSeconds = syncTimeSeconds
        self.automaticFlushCount = automaticFlushCount
        self.mediaServicesResetDetected = mediaServicesResetDetected
        self.softwarePlaybackSucceeded = softwarePlaybackSucceeded
        self.abortReason = abortReason
        self.notes = notes
        self.hardwareAVRVerified = false
    }
}
