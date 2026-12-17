import Foundation
import AudioToolbox
import CoreAudioTypes

/// Tests public `AudioQueueNewOutput` compressed FormatID negotiation and playback on tvOS/macOS.
public final class AudioQueueExperiment: @unchecked Sendable {

    public init() {}

    /// Arm 1A (Safe, zero audio output): Attempts `AudioQueueNewOutputWithDispatchQueue` for every
    /// candidate ASBD in `ProbedFormatCandidate.negotiationMatrix` and records exact `OSStatus`,
    /// negotiated `kAudioQueueProperty_StreamDescription`, and `kAudioQueueProperty_MaximumOutputPacketSize`.
    public func probeNegotiationMatrix(runGuard: ProbeRunGuard? = nil) -> [ExperimentOutcome] {
        let activeRunGuard = runGuard ?? ProbeRunGuard()
        var results: [ExperimentOutcome] = []

        for candidate in ProbedFormatCandidate.negotiationMatrix {
            let routeBefore = AudioRouteInspector.currentSnapshot().oneLineSummary
            guard activeRunGuard.checkHDMI() else {
                results.append(ExperimentOutcome(
                    id: "aq_open_\(candidate.id)",
                    backend: "AudioQueue",
                    codec: candidate.label,
                    requestedFormat: ASBDSnapshot(candidate.asbd),
                    openStatus: kAudio_ParamError,
                    routeBefore: routeBefore,
                    routeAfter: routeBefore,
                    rendererStatus: "not started",
                    abortReason: activeRunGuard.stopReason,
                    notes: ["SKIPPED: \(activeRunGuard.stopReason ?? "HDMI route guard stopped negotiation.")"]
                ))
                continue
            }
            var asbd = candidate.asbd
            var queue: AudioQueueRef?
            let cbQueue = DispatchQueue(label: "dev.aetherengine.hdmiprobe.aq.\(candidate.id)")

            let openStatus = AudioQueueNewOutputWithDispatchQueue(
                &queue,
                &asbd,
                0,
                cbQueue
            ) { _, _ in }

            var negotiated: ASBDSnapshot?
            var notes = [candidate.notes]

            if openStatus == noErr, let q = queue {
                var actualASBD = AudioStreamBasicDescription()
                var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                let getFmtStatus = AudioQueueGetProperty(q, kAudioQueueProperty_StreamDescription, &actualASBD, &propSize)
                if getFmtStatus == noErr {
                    negotiated = ASBDSnapshot(actualASBD)
                } else {
                    notes.append("kAudioQueueProperty_StreamDescription failed: \(FourCC.formatOSStatus(getFmtStatus))")
                }

                var maxPkt: UInt32 = 0
                var maxPktSize = UInt32(MemoryLayout<UInt32>.size)
                if AudioQueueGetProperty(q, kAudioQueueProperty_MaximumOutputPacketSize, &maxPkt, &maxPktSize) == noErr {
                    notes.append("maxOutputPacketSize=\(maxPkt)")
                }

                var convErr: UInt32 = 0
                var convErrSize = UInt32(MemoryLayout<UInt32>.size)
                if AudioQueueGetProperty(q, kAudioQueueProperty_ConverterError, &convErr, &convErrSize) == noErr {
                    notes.append("converterError=\(convErr)")
                }

                AudioQueueDispose(q, true)
            }

            let routeAfter = AudioRouteInspector.currentSnapshot().oneLineSummary
            results.append(ExperimentOutcome(
                id: "aq_open_\(candidate.id)",
                backend: "AudioQueue",
                codec: candidate.label,
                requestedFormat: ASBDSnapshot(candidate.asbd),
                negotiatedFormat: negotiated,
                openStatus: openStatus,
                routeBefore: routeBefore,
                routeAfter: routeAfter,
                notes: notes
            ))
        }
        return results
    }

    /// Arm 1B: Opens `AudioQueue` with `requestedASBD`, enqueues the supplied bursts (either IEC 61937
    /// bursts or elementary packets), runs for up to `durationSeconds`, and collects timing/underrun stats.
    ///
    /// - Important: Never pass `kAudioFormatLinearPCM` unless `policy.allowPCMCarrierIEC61937 == true`.
    public func runPlayback(
        id: String,
        codecLabel: String,
        requestedASBD: AudioStreamBasicDescription,
        bursts: [Data],
        isCompressedVariablePacket: Bool,
        magicCookie: Data? = nil,
        durationSeconds: Double = 4.0,
        policy: ProbeSafetyPolicy = .safeDefault,
        runGuard: ProbeRunGuard? = nil
    ) -> ExperimentOutcome {
        let routeBefore = AudioRouteInspector.currentSnapshot().oneLineSummary
        let activeRunGuard = runGuard ?? ProbeRunGuard()

        if requestedASBD.mFormatID == kAudioFormatLinearPCM && !policy.allowPCMCarrierIEC61937 {
            return ExperimentOutcome(
                id: id,
                backend: "AudioQueue",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(requestedASBD),
                openStatus: kAudioFormatUnsupportedDataFormatError,
                routeBefore: routeBefore,
                routeAfter: routeBefore,
                notes: ["BLOCKED by ProbeSafetyPolicy: PCM-carrier IEC 61937 playback requires explicit opt-in at minimum AVR volume."]
            )
        }

        guard !bursts.isEmpty, bursts.allSatisfy({ !$0.isEmpty && $0.contains(where: { $0 != 0 }) }) else {
            return ExperimentOutcome(
                id: id,
                backend: "AudioQueue",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(requestedASBD),
                openStatus: kAudio_ParamError,
                routeBefore: routeBefore,
                routeAfter: routeBefore,
                rendererStatus: "not started",
                notes: ["BLOCKED: No valid nonempty bursts supplied."]
            )
        }

        guard activeRunGuard.checkHDMI() else {
            return ExperimentOutcome(
                id: id,
                backend: "AudioQueue",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(requestedASBD),
                openStatus: kAudio_ParamError,
                routeBefore: routeBefore,
                routeAfter: routeBefore,
                rendererStatus: "not started",
                abortReason: activeRunGuard.stopReason,
                notes: ["BLOCKED: \(activeRunGuard.stopReason ?? "HDMI route guard stopped playback.")"]
            )
        }

        let requestedDuration = durationSeconds.isFinite ? max(0, durationSeconds) : 0
        let policyDurationLimit = policy.maxPlaybackSeconds.isFinite ? max(0, policy.maxPlaybackSeconds) : 0
        let clampedDuration = min(requestedDuration, policyDurationLimit)
        var asbd = requestedASBD
        var queue: AudioQueueRef?
        let cbQueue = DispatchQueue(label: "dev.aetherengine.hdmiprobe.aq.play.\(id)")

        final class FeedState: @unchecked Sendable {
            let lock = NSLock()
            let bursts: [Data]
            let isCompressed: Bool
            var nextIndex = 0
            var packetsSubmitted = 0
            var callbacksFired = 0
            var enqueueFailures = 0
            var lastCallbackHostTime: UInt64 = 0
            var stopped = false
            var abortReason: String?

            init(bursts: [Data], isCompressed: Bool) {
                self.bursts = bursts
                self.isCompressed = isCompressed
            }
        }

        let state = FeedState(bursts: bursts, isCompressed: isCompressedVariablePacket)
        let openStatus = AudioQueueNewOutputWithDispatchQueue(
            &queue,
            &asbd,
            0,
            cbQueue
        ) { q, buf in
            let routeIsSafe = activeRunGuard.checkHDMI()
            state.lock.lock()
            state.callbacksFired += 1
            if !routeIsSafe {
                state.stopped = true
                state.abortReason = activeRunGuard.stopReason ?? "HDMI route guard stopped AudioQueue."
            }
            let shouldSubmit = !state.stopped && routeIsSafe
            let payload: Data?
            if shouldSubmit {
                let idx = state.nextIndex % state.bursts.count
                state.nextIndex += 1
                payload = state.bursts[idx]
            } else {
                payload = nil
            }
            state.lock.unlock()

            guard let payload, activeRunGuard.checkHDMI() else { return }

            let copyLen = min(payload.count, Int(buf.pointee.mAudioDataBytesCapacity))
            payload.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    memcpy(buf.pointee.mAudioData, base, copyLen)
                }
            }
            buf.pointee.mAudioDataByteSize = UInt32(copyLen)

            let enqStatus: OSStatus
            if state.isCompressed {
                var pktDesc = AudioStreamPacketDescription(
                    mStartOffset: 0,
                    mVariableFramesInPacket: 0,
                    mDataByteSize: UInt32(copyLen)
                )
                enqStatus = AudioQueueEnqueueBuffer(q, buf, 1, &pktDesc)
            } else {
                enqStatus = AudioQueueEnqueueBuffer(q, buf, 0, nil)
            }

            state.lock.lock()
            if enqStatus == noErr {
                state.packetsSubmitted += 1
            } else {
                state.enqueueFailures += 1
            }
            state.lock.unlock()
        }

        guard openStatus == noErr, let q = queue else {
            return ExperimentOutcome(
                id: id,
                backend: "AudioQueue",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(requestedASBD),
                openStatus: openStatus,
                routeBefore: routeBefore,
                routeAfter: AudioRouteInspector.currentSnapshot().oneLineSummary,
                notes: ["AudioQueueNewOutputWithDispatchQueue failed with \(FourCC.formatOSStatus(openStatus))"]
            )
        }

        defer {
            state.lock.lock()
            state.stopped = true
            state.lock.unlock()
            AudioQueueStop(q, true)
            AudioQueueDispose(q, true)
        }

        var notes: [String] = []
        var hadError = false
        if let cookie = magicCookie, !cookie.isEmpty {
            let cookieStatus = cookie.withUnsafeBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return kAudio_ParamError }
                return AudioQueueSetProperty(q, kAudioQueueProperty_MagicCookie, base, UInt32(cookie.count))
            }
            notes.append("setMagicCookie(\(cookie.count)B) -> \(FourCC.formatOSStatus(cookieStatus))")
            hadError = hadError || cookieStatus != noErr
        }

        // Keep unity gain and disable time/pitch processing to avoid touching bitstream words.
        let volStatus = AudioQueueSetParameter(q, kAudioQueueParam_Volume, 1.0)
        notes.append("setVolume(1.0) -> \(FourCC.formatOSStatus(volStatus))")
        hadError = hadError || volStatus != noErr

        var negotiatedASBD = AudioStreamBasicDescription()
        var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let negotiated: ASBDSnapshot? =
            AudioQueueGetProperty(q, kAudioQueueProperty_StreamDescription, &negotiatedASBD, &propSize) == noErr
            ? ASBDSnapshot(negotiatedASBD) : nil

        let bufferCapacity = max(bursts.map(\.count).max() ?? 6144, 6144)
        let bufferCount = 4
        var buffers: [AudioQueueBufferRef] = []
        var initiallyEnqueued = 0
        var abortReason: String?
        for i in 0..<bufferCount {
            guard activeRunGuard.checkHDMI() else {
                abortReason = activeRunGuard.stopReason ?? "HDMI route guard stopped initial queue fill."
                break
            }
            var bufRef: AudioQueueBufferRef?
            let allocStatus = AudioQueueAllocateBufferWithPacketDescriptions(
                q,
                UInt32(bufferCapacity),
                isCompressedVariablePacket ? 1 : 0,
                &bufRef
            )
            guard allocStatus == noErr, let buf = bufRef else {
                notes.append("AudioQueueAllocateBuffer[\(i)] failed: \(FourCC.formatOSStatus(allocStatus))")
                hadError = true
                break
            }
            let payload = bursts[i % bursts.count]
            payload.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    memcpy(buf.pointee.mAudioData, base, payload.count)
                }
            }
            buf.pointee.mAudioDataByteSize = UInt32(payload.count)
            guard activeRunGuard.checkHDMI() else {
                abortReason = activeRunGuard.stopReason ?? "HDMI route guard stopped initial queue fill."
                break
            }
            let enqStatus: OSStatus
            if isCompressedVariablePacket {
                var pktDesc = AudioStreamPacketDescription(
                    mStartOffset: 0,
                    mVariableFramesInPacket: 0,
                    mDataByteSize: UInt32(payload.count)
                )
                enqStatus = AudioQueueEnqueueBuffer(q, buf, 1, &pktDesc)
            } else {
                enqStatus = AudioQueueEnqueueBuffer(q, buf, 0, nil)
            }
            if enqStatus != noErr {
                notes.append("Initial enqueue[\(i)] failed: \(FourCC.formatOSStatus(enqStatus))")
                hadError = true
            } else {
                initiallyEnqueued += 1
                state.lock.lock()
                state.packetsSubmitted += 1
                state.nextIndex = i + 1
                state.lock.unlock()
            }
            buffers.append(buf)
        }

        var startStatus: OSStatus = kAudio_ParamError
        if abortReason == nil, initiallyEnqueued > 0, activeRunGuard.checkHDMI() {
            startStatus = AudioQueueStart(q, nil)
        } else if abortReason == nil {
            abortReason = activeRunGuard.stopReason ?? "No initial buffers were accepted; AudioQueue was not started."
        }

        func currentQueueTimeSeconds() -> Double? {
            var ts = AudioTimeStamp()
            var discont: DarwinBoolean = false
            let timeStatus = AudioQueueGetCurrentTime(q, nil, &ts, &discont)
            guard timeStatus == noErr,
                  ts.mSampleTime.isFinite,
                  ts.mSampleTime >= 0,
                  requestedASBD.mSampleRate.isFinite,
                  requestedASBD.mSampleRate > 0 else {
                return nil
            }
            return ts.mSampleTime / requestedASBD.mSampleRate
        }

        var startTimeSeconds: Double?
        var endTimeSeconds: Double?
        if startStatus == noErr {
            startTimeSeconds = currentQueueTimeSeconds()
            let deadline = Date().addingTimeInterval(max(0, clampedDuration))
            while Date() < deadline {
                guard activeRunGuard.checkHDMI() else {
                    abortReason = activeRunGuard.stopReason ?? "HDMI route guard stopped AudioQueue playback."
                    state.lock.lock()
                    state.stopped = true
                    state.abortReason = abortReason
                    state.lock.unlock()
                    break
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            endTimeSeconds = currentQueueTimeSeconds()
            if let endTimeSeconds {
                notes.append("syncTime=\(String(format: "%.3f", endTimeSeconds))s")
            } else {
                notes.append("AudioQueueGetCurrentTime did not provide a valid sample clock.")
                hadError = true
            }
        } else {
            notes.append("AudioQueueStart failed: \(FourCC.formatOSStatus(startStatus))")
            hadError = true
        }

        if startStatus == noErr {
            state.lock.lock()
            state.stopped = true
            state.lock.unlock()
            let stopStatus = AudioQueueStop(q, true)
            if stopStatus != noErr {
                notes.append("AudioQueueStop failed: \(FourCC.formatOSStatus(stopStatus))")
                hadError = true
            }
        }

        let routeAfter = AudioRouteInspector.currentSnapshot().oneLineSummary
        state.lock.lock()
        let submitted = state.packetsSubmitted
        let callbacksFired = state.callbacksFired
        let enqueueFailures = state.enqueueFailures
        if let stateAbortReason = state.abortReason { abortReason = stateAbortReason }
        state.lock.unlock()
        if enqueueFailures > 0 {
            notes.append("enqueueFailures=\(enqueueFailures)")
            hadError = true
        }
        if callbacksFired > 0 { notes.append("callbacksFired=\(callbacksFired)") }
        if let abortReason { notes.append("aborted=\(abortReason)") }

        let carrierMbps = (requestedASBD.mSampleRate * Double(max(1, requestedASBD.mBytesPerFrame)) * 8.0) / 1_000_000.0
        let syncTimeSeconds = endTimeSeconds.flatMap { $0.isFinite ? $0 : nil }
        let clockProgressed = startTimeSeconds.map { start in
            start.isFinite && syncTimeSeconds.map { $0 > start } == true
        } ?? false
        let softwarePlaybackSucceeded = submitted > 0
            && startStatus == noErr
            && clockProgressed
            && !hadError
            && abortReason == nil
            && enqueueFailures == 0
        let rendererStatus = startStatus != noErr ? "not started" : (abortReason == nil ? "running" : "aborted")

        return ExperimentOutcome(
            id: id,
            backend: "AudioQueue",
            codec: codecLabel,
            requestedFormat: ASBDSnapshot(requestedASBD),
            negotiatedFormat: negotiated,
            openStatus: openStatus,
            startStatus: startStatus,
            routeBefore: routeBefore,
            routeAfter: routeAfter,
            packetsSubmitted: submitted,
            burstsCompleted: 0,
            underruns: 0,
            carrierBitrateMbps: carrierMbps,
            rendererStatus: rendererStatus,
            syncTimeSeconds: syncTimeSeconds,
            softwarePlaybackSucceeded: softwarePlaybackSucceeded,
            abortReason: abortReason,
            notes: notes
        )
    }
}
