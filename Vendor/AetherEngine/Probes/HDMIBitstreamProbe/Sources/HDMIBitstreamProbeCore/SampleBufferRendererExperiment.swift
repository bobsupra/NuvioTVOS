import Foundation
import AVFoundation
import CoreMedia
import CoreAudioTypes

/// Tests public `AVSampleBufferAudioRenderer` + `AVSampleBufferRenderSynchronizer` with supplied,
/// validated compressed packets. Dolby MAT + Atmos (`'mtc+'`) is intentionally blocked.
public final class SampleBufferRendererExperiment: @unchecked Sendable {

    public init() {}

    /// Arm 2A (Safe): Creates `CMAudioFormatDescription` + 1 sample buffer and tests whether
    /// `AVSampleBufferAudioRenderer` accepts or rejects each compressed FormatID on this OS/route.
    ///
    /// Uses only the real payload supplied for the exact FormatID. Missing or malformed samples are
    /// reported as skipped; negotiation never substitutes zero-filled data.
    public func probeNegotiationMatrix(
        sampleBurstsByFormatID: [UInt32: Data] = [:],
        runGuard: ProbeRunGuard? = nil
    ) -> [ExperimentOutcome] {
        let activeRunGuard = runGuard ?? ProbeRunGuard()
        var results: [ExperimentOutcome] = []

        for candidate in ProbedFormatCandidate.negotiationMatrix {
            if candidate.formatID == FourCC.make("mtc+") {
                results.append(skippedOutcome(
                    id: "sbr_probe_\(candidate.id)",
                    codecLabel: candidate.label,
                    asbd: candidate.asbd,
                    reason: "BLOCKED: Dolby MAT + Atmos ('mtc+') is excluded from this probe."
                ))
                continue
            }

            guard activeRunGuard.checkHDMI() else {
                results.append(skippedOutcome(
                    id: "sbr_probe_\(candidate.id)",
                    codecLabel: candidate.label,
                    asbd: candidate.asbd,
                    reason: "SKIPPED: \(activeRunGuard.stopReason ?? "HDMI route guard stopped the probe.")",
                    abortReason: activeRunGuard.stopReason
                ))
                continue
            }

            guard let payload = sampleBurstsByFormatID[candidate.formatID], !payload.isEmpty else {
                results.append(skippedOutcome(
                    id: "sbr_probe_\(candidate.id)",
                    codecLabel: candidate.label,
                    asbd: candidate.asbd,
                    reason: "SKIPPED: No nonempty packet supplied for this exact FormatID."
                ))
                continue
            }
            guard Self.isValidPacket(payload, for: candidate) else {
                results.append(skippedOutcome(
                    id: "sbr_probe_\(candidate.id)",
                    codecLabel: candidate.label,
                    asbd: candidate.asbd,
                    reason: "SKIPPED: Supplied packet does not match the candidate format framing."
                ))
                continue
            }

            let outcome = runSubmission(
                id: "sbr_probe_\(candidate.id)",
                codecLabel: candidate.label,
                asbd: candidate.asbd,
                packets: [payload],
                framesPerPacket: max(Int(candidate.framesPerPacket), 1),
                compressedPacket: true,
                magicCookie: nil,
                disableSpatialization: true,
                playbackSeconds: 0.35,
                policy: .safeDefault,
                repeatPacketsDuringPlayback: false,
                runGuard: activeRunGuard
            )
            results.append(outcome)
        }
        return results
    }

    /// Arm 2B: Enqueues real compressed or IEC 61937 packets onto `AVSampleBufferAudioRenderer`
    /// driven by `AVSampleBufferRenderSynchronizer` and records exact status, errors, automatic
    /// flushes, and route/renderingMode transitions.
    public func runSubmission(
        id: String,
        codecLabel: String,
        asbd: AudioStreamBasicDescription,
        packets: [Data],
        framesPerPacket: Int,
        compressedPacket: Bool,
        magicCookie: Data? = nil,
        disableSpatialization: Bool = true,
        playbackSeconds: Double = 3.0,
        policy: ProbeSafetyPolicy = .safeDefault,
        repeatPacketsDuringPlayback: Bool = true,
        runGuard: ProbeRunGuard? = nil
    ) -> ExperimentOutcome {
        let routeBefore = AudioRouteInspector.currentSnapshot().oneLineSummary
        let activeRunGuard = runGuard ?? ProbeRunGuard()

        if asbd.mFormatID == FourCC.make("mtc+") && !policy.allowMTCPlusSubmission {
            return skippedOutcome(
                id: id,
                codecLabel: codecLabel,
                asbd: asbd,
                reason: "BLOCKED: Dolby MAT + Atmos ('mtc+') is disabled in \(policy.tier.rawValue) mode; use explicit opt-in Experimental AVR Test."
            )
        }

        if asbd.mFormatID == kAudioFormatLinearPCM && !policy.allowPCMCarrierIEC61937 {
            return ExperimentOutcome(
                id: id,
                backend: "AVSampleBufferAudioRenderer",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(asbd),
                openStatus: kAudioFormatUnsupportedDataFormatError,
                routeBefore: routeBefore,
                routeAfter: routeBefore,
                notes: ["BLOCKED by ProbeSafetyPolicy: PCM-carrier IEC 61937 requires explicit opt-in at minimum AVR volume."]
            )
        }

        guard !packets.isEmpty, packets.allSatisfy({ !$0.isEmpty }) else {
            return skippedOutcome(
                id: id,
                codecLabel: codecLabel,
                asbd: asbd,
                reason: "BLOCKED: No nonempty packets were supplied.",
                openStatus: kAudio_ParamError
            )
        }

        guard packets.allSatisfy({ Self.isValidPacket($0, asbd: asbd, policy: policy) }) else {
            return skippedOutcome(
                id: id,
                codecLabel: codecLabel,
                asbd: asbd,
                reason: "BLOCKED: Packet data is empty, all-zero, malformed, or does not match the requested format."
            )
        }

        guard activeRunGuard.checkHDMI() else {
            return skippedOutcome(
                id: id,
                codecLabel: codecLabel,
                asbd: asbd,
                reason: "BLOCKED: \(activeRunGuard.stopReason ?? "HDMI route guard stopped playback.")",
                abortReason: activeRunGuard.stopReason
            )
        }

        var localASBD = asbd
        var formatDesc: CMAudioFormatDescription?
        let cookieLen = magicCookie?.count ?? 0
        let fmtStatus: OSStatus
        if let cookie = magicCookie, !cookie.isEmpty {
            fmtStatus = cookie.withUnsafeBytes { raw in
                CMAudioFormatDescriptionCreate(
                    allocator: kCFAllocatorDefault,
                    asbd: &localASBD,
                    layoutSize: 0,
                    layout: nil,
                    magicCookieSize: cookieLen,
                    magicCookie: raw.baseAddress,
                    extensions: nil,
                    formatDescriptionOut: &formatDesc
                )
            }
        } else {
            fmtStatus = CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &localASBD,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &formatDesc
            )
        }

        guard fmtStatus == noErr, let desc = formatDesc else {
            return ExperimentOutcome(
                id: id,
                backend: "AVSampleBufferAudioRenderer",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(asbd),
                openStatus: fmtStatus,
                routeBefore: routeBefore,
                routeAfter: AudioRouteInspector.currentSnapshot().oneLineSummary,
                notes: ["CMAudioFormatDescriptionCreate failed: \(FourCC.formatOSStatus(fmtStatus))"]
            )
        }

        let renderer = AVSampleBufferAudioRenderer()
        let synchronizer = AVSampleBufferRenderSynchronizer()
        renderer.volume = 1.0
        renderer.isMuted = false
        if disableSpatialization {
            renderer.allowedAudioSpatializationFormats = []
        } else {
            renderer.allowedAudioSpatializationFormats = .multichannel
        }
        synchronizer.addRenderer(renderer)

        final class FlushState: @unchecked Sendable {
            let lock = NSLock()
            var flushCount = 0
            var didFlush = false
        }
        let flushState = FlushState()
        let flushObserver = NotificationCenter.default.addObserver(
            forName: .AVSampleBufferAudioRendererWasFlushedAutomatically,
            object: renderer,
            queue: nil
        ) { _ in
            flushState.lock.lock()
            flushState.flushCount += 1
            flushState.didFlush = true
            flushState.lock.unlock()
        }

        defer {
            NotificationCenter.default.removeObserver(flushObserver)
            synchronizer.rate = 0
            renderer.flush()
            synchronizer.removeRenderer(renderer, at: .invalid)
        }

        let timescale = CMTimeScale(max(1, Int(asbd.mSampleRate)))
        var notes: [String] = []
        var submitted = 0
        var packetIndex = 0
        var sampleCursor: Int64 = 0
        var firstBufError: OSStatus = noErr
        var abortReason: String?

        let requestedDuration = playbackSeconds.isFinite ? max(0, playbackSeconds) : 0
        let policyDurationLimit = policy.maxPlaybackSeconds.isFinite ? max(0, policy.maxPlaybackSeconds) : 0
        let clampedDuration = min(requestedDuration, policyDurationLimit)
        let burstDurationSeconds = Double(max(1, framesPerPacket)) / max(1.0, asbd.mSampleRate)
        let prerollCount = max(1, min(packets.count, Int(ceil(0.5 / max(0.005, burstDurationSeconds)))))

        func enqueueBatch(count: Int) {
            for _ in 0..<count {
                guard activeRunGuard.checkHDMI() else {
                    abortReason = activeRunGuard.stopReason ?? "HDMI route guard stopped playback."
                    break
                }
                flushState.lock.lock()
                let didFlush = flushState.didFlush
                flushState.lock.unlock()
                guard !didFlush else {
                    abortReason = "Renderer automatically flushed; recovery submissions were stopped."
                    break
                }
                if renderer.status == .failed { break }
                guard repeatPacketsDuringPlayback || packetIndex < packets.count else { break }
                let payload = packets[repeatPacketsDuringPlayback ? packetIndex % packets.count : packetIndex]
                packetIndex += 1
                let pts = CMTime(value: sampleCursor, timescale: timescale)
                let sampleCount = compressedPacket ? 1 : framesPerPacket
                let (buf, status) = makeSampleBuffer(
                    payload: payload,
                    formatDescription: desc,
                    pts: pts,
                    sampleCount: sampleCount,
                    compressedPacket: compressedPacket
                )
                guard status == noErr, let sb = buf else {
                    if firstBufError == noErr { firstBufError = status }
                    notes.append("CMAudioSampleBufferCreate failed at pkt \(submitted): \(FourCC.formatOSStatus(status))")
                    break
                }
                renderer.enqueue(sb)
                submitted += 1
                sampleCursor += Int64(framesPerPacket)
            }
        }

        // Initial preroll before starting synchronizer clock
        enqueueBatch(count: prerollCount)
        let syncStartTimeSeconds = synchronizer.currentTime().seconds
        if abortReason == nil && activeRunGuard.checkHDMI() {
            synchronizer.setRate(1.0, time: .zero)
        } else {
            abortReason = activeRunGuard.stopReason ?? "HDMI route guard stopped playback before startup."
        }

        // Keep the queue ahead only during an explicit playback run. Any automatic flush or
        // route/session interruption stops the run; no recovery packets are re-enqueued.
        let deadline = Date().addingTimeInterval(clampedDuration)
        let startedAt = Date()
        while Date() < deadline {
            guard activeRunGuard.checkHDMI() else {
                abortReason = activeRunGuard.stopReason ?? "HDMI route guard stopped playback."
                break
            }
            if renderer.status == .failed { break }

            flushState.lock.lock()
            let didFlush = flushState.didFlush
            flushState.lock.unlock()
            if didFlush {
                abortReason = "Renderer automatically flushed; recovery submissions were stopped."
                break
            }

            if repeatPacketsDuringPlayback {
                let nowSec = max(0, synchronizer.currentTime().seconds)
                let queuedSec = Double(sampleCursor) / max(1.0, asbd.mSampleRate)
                if queuedSec - nowSec < 0.45 && renderer.isReadyForMoreMediaData {
                    enqueueBatch(count: max(1, prerollCount / 2))
                }
            } else if submitted >= packets.count && Date().timeIntervalSince(startedAt) >= min(0.1, clampedDuration) {
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }

        let statusName: String
        switch renderer.status {
        case .unknown: statusName = "unknown"
        case .rendering: statusName = "rendering"
        case .failed: statusName = "failed"
        @unknown default: statusName = "raw(\(renderer.status.rawValue))"
        }
        notes.append("renderer.status=\(statusName)")
        let syncTimeSeconds = synchronizer.currentTime().seconds
        notes.append("syncTime=\(String(format: "%.3f", syncTimeSeconds))s")

        var mediaServicesReset = activeRunGuard.mediaServicesInterruptedOrReset
        var errText: String?
        if let err = renderer.error as NSError? {
            let underlying = (err.userInfo[NSUnderlyingErrorKey] as? NSError)
            if err.code == -16156 || underlying?.code == -16156 {
                mediaServicesReset = true
            }
            let underlyingStr = underlying.map { " underlying=\($0.domain):\($0.code)(\(FourCC.formatOSStatus(OSStatus($0.code))))" } ?? ""
            errText = "\(err.domain):\(err.code)(\(FourCC.formatOSStatus(OSStatus(err.code)))) \(err.localizedDescription)\(underlyingStr)"
        }

        flushState.lock.lock()
        let autoFlushes = flushState.flushCount
        flushState.lock.unlock()
        if autoFlushes > 0 {
            notes.append("automaticFlushes=\(autoFlushes)")
            notes.append("recoverySubmissions=stopped")
        }
        if mediaServicesReset {
            notes.append("mediaServicesReset=true")
        }
        if let abortReason { notes.append("aborted=\(abortReason)") }

        let routeAfter = AudioRouteInspector.currentSnapshot().oneLineSummary
        let carrierMbps = (asbd.mSampleRate * Double(max(1, asbd.mBytesPerFrame)) * 8.0) / 1_000_000.0
        let startStatus: OSStatus = firstBufError != noErr
            ? firstBufError
            : (renderer.status == .rendering
                ? noErr
                : OSStatus((renderer.error as NSError?)?.code ?? Int(kAudio_ParamError)))
        let softwarePlaybackSucceeded = ExperimentOutcome.isSoftwarePlaybackSuccess(
            packetsSubmitted: submitted,
            startStatus: startStatus,
            rendererStatus: statusName,
            syncStartTimeSeconds: syncStartTimeSeconds,
            syncTimeSeconds: syncTimeSeconds,
            rendererError: errText,
            abortReason: abortReason,
            automaticFlushCount: autoFlushes,
            mediaServicesResetDetected: mediaServicesReset
        )

        return ExperimentOutcome(
            id: id,
            backend: "AVSampleBufferAudioRenderer",
            codec: codecLabel,
            requestedFormat: ASBDSnapshot(asbd),
            openStatus: firstBufError == noErr ? fmtStatus : firstBufError,
            startStatus: startStatus,
            rendererError: errText,
            routeBefore: routeBefore,
            routeAfter: routeAfter,
            packetsSubmitted: submitted,
            burstsCompleted: 0,
            underruns: 0,
            carrierBitrateMbps: carrierMbps,
            rendererStatus: statusName,
            syncTimeSeconds: syncTimeSeconds.isFinite ? syncTimeSeconds : nil,
            automaticFlushCount: autoFlushes,
            mediaServicesResetDetected: mediaServicesReset,
            softwarePlaybackSucceeded: softwarePlaybackSucceeded,
            abortReason: abortReason,
            notes: notes
        )
    }

    private func skippedOutcome(
        id: String,
        codecLabel: String,
        asbd: AudioStreamBasicDescription,
        reason: String,
        openStatus: OSStatus = kAudioFormatUnsupportedDataFormatError,
        abortReason: String? = nil
    ) -> ExperimentOutcome {
        ExperimentOutcome(
            id: id,
            backend: "AVSampleBufferAudioRenderer",
            codec: codecLabel,
            requestedFormat: ASBDSnapshot(asbd),
            openStatus: openStatus,
            routeBefore: AudioRouteInspector.currentSnapshot().oneLineSummary,
            routeAfter: AudioRouteInspector.currentSnapshot().oneLineSummary,
            rendererStatus: "not started",
            abortReason: abortReason,
            notes: [reason]
        )
    }

    private static func isValidPacket(_ data: Data, for candidate: ProbedFormatCandidate) -> Bool {
        guard data.contains(where: { $0 != 0 }) else { return false }

        if candidate.expectsIEC61937Burst {
            return isValidIEC61937Burst(
                data,
                allowedTypes: allowedIECTypes(for: candidate.formatID, policy: .safeDefault),
                expectedPeriodBytes: Int(candidate.bytesPerPacket)
            )
        }

        return isValidPacket(data, asbd: candidate.asbd, policy: .safeDefault)
    }

    private static func isValidPacket(
        _ data: Data,
        asbd: AudioStreamBasicDescription,
        policy: ProbeSafetyPolicy
    ) -> Bool {
        guard data.contains(where: { $0 != 0 }) else { return false }
        switch asbd.mFormatID {
        case kAudioFormatAC3:
            guard let frames = try? ElementaryFrameParser.splitAC3(data) else { return false }
            return frames.count == 1
                && frames[0].data.count == data.count
                && frames[0].sampleRate == Int(asbd.mSampleRate)
                && frames[0].samplesPerFrame == Int(asbd.mFramesPerPacket)
        case kAudioFormatEnhancedAC3:
            guard let frames = try? ElementaryFrameParser.splitEAC3(data) else { return false }
            return frames.count == 1
                && frames[0].data.count == data.count
                && frames[0].sampleRate == Int(asbd.mSampleRate)
                && frames[0].samplesPerFrame > 0
                && frames[0].samplesPerFrame <= Int(asbd.mFramesPerPacket)
                && data.count > 6
                && (data[data.startIndex + 5] >> 3) > 10
        case FourCC.make("dts "):
            guard let frames = try? ElementaryFrameParser.splitDTS(data) else { return false }
            return frames.count == 1
                && frames[0].data.count == data.count
                && frames[0].sampleRate == Int(asbd.mSampleRate)
                && frames[0].samplesPerFrame == Int(asbd.mFramesPerPacket)
        case FourCC.make("mlpa"):
            guard let frames = try? ElementaryFrameParser.splitTrueHD(data) else { return false }
            return frames.count == 1
                && frames[0].data.count == data.count
                && frames[0].sampleRate == Int(asbd.mSampleRate)
                && frames[0].samplesPerFrame == Int(asbd.mFramesPerPacket)
        case kAudioFormat60958AC3,
             FourCC.make("cec3"),
             FourCC.make("cc+3"),
             FourCC.make("cd+3"),
             FourCC.make("mtct"):
            return isValidIEC61937Burst(
                data,
                allowedTypes: allowedIECTypes(for: asbd.mFormatID, policy: policy),
                expectedPeriodBytes: Int(asbd.mBytesPerPacket)
            )
        case FourCC.make("mtc+"):
            guard policy.allowMTCPlusSubmission else { return false }
            return isValidIEC61937Burst(
                data,
                allowedTypes: allowedIECTypes(for: asbd.mFormatID, policy: policy),
                expectedPeriodBytes: Int(asbd.mBytesPerPacket)
            )
        case kAudioFormatAES3:
            return false
        default:
            return false
        }
    }

    private static func isValidIEC61937Burst(
        _ data: Data,
        allowedTypes: Set<UInt16>,
        expectedPeriodBytes: Int
    ) -> Bool {
        guard !allowedTypes.isEmpty,
              expectedPeriodBytes >= IEC61937Packetizer.burstHeaderSize,
              data.count == expectedPeriodBytes,
              data.count >= IEC61937Packetizer.burstHeaderSize else { return false }
        let bytes = [UInt8](data.prefix(IEC61937Packetizer.burstHeaderSize))
        guard bytes[0] == 0x72 && bytes[1] == 0xF8 && bytes[2] == 0x1F && bytes[3] == 0x4E else { return false }
        let dataTypeWord = UInt16(bytes[4]) | (UInt16(bytes[5]) << 8)
        let burstType = dataTypeWord & 0x1F
        guard allowedTypes.contains(burstType) else { return false }
        let lengthCode = UInt16(bytes[6]) | (UInt16(bytes[7]) << 8)
        guard lengthCode > 0 else { return false }
        let usesBitLength = burstType == IEC61937DataType.ac3.rawValue
            || burstType == IEC61937DataType.dts1.rawValue
            || burstType == IEC61937DataType.dts2.rawValue
            || burstType == IEC61937DataType.dts3.rawValue
        let byteLength = usesBitLength ? (Int(lengthCode) + 7) / 8 : Int(lengthCode)
        return byteLength > 0 && byteLength <= data.count - IEC61937Packetizer.burstHeaderSize
    }

    private static func allowedIECTypes(for formatID: UInt32, policy: ProbeSafetyPolicy) -> Set<UInt16> {
        switch formatID {
        case kAudioFormat60958AC3:
            return [
                IEC61937DataType.ac3.rawValue,
                IEC61937DataType.dts1.rawValue,
                IEC61937DataType.dts2.rawValue,
                IEC61937DataType.dts3.rawValue,
            ]
        case FourCC.make("cec3"), FourCC.make("cc+3"), FourCC.make("cd+3"):
            return [IEC61937DataType.eac3.rawValue]
        case FourCC.make("mtct"):
            return [IEC61937DataType.trueHD.rawValue]
        case FourCC.make("mtc+"):
            guard policy.allowMTCPlusSubmission else { return [] }
            return [IEC61937DataType.trueHD.rawValue, IEC61937DataType.dtsHD.rawValue]
        default:
            return []
        }
    }

    private func makeSampleBuffer(
        payload: Data,
        formatDescription: CMAudioFormatDescription,
        pts: CMTime,
        sampleCount: Int,
        compressedPacket: Bool
    ) -> (CMSampleBuffer?, OSStatus) {
        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: payload.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: payload.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == noErr, let block = blockBuffer else {
            return (nil, createStatus)
        }

        let replaceStatus = payload.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kAudio_ParamError }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: payload.count
            )
        }
        guard replaceStatus == noErr else {
            return (nil, replaceStatus)
        }

        var sampleBuffer: CMSampleBuffer?
        let status: OSStatus
        if compressedPacket {
            var pktDesc = AudioStreamPacketDescription(
                mStartOffset: 0,
                mVariableFramesInPacket: 0,
                mDataByteSize: UInt32(payload.count)
            )
            status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                formatDescription: formatDescription,
                sampleCount: sampleCount,
                presentationTimeStamp: pts,
                packetDescriptions: &pktDesc,
                sampleBufferOut: &sampleBuffer
            )
        } else {
            status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                formatDescription: formatDescription,
                sampleCount: sampleCount,
                presentationTimeStamp: pts,
                packetDescriptions: nil,
                sampleBufferOut: &sampleBuffer
            )
        }
        return (sampleBuffer, status)
    }
}
