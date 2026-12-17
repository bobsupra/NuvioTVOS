import Foundation
import AudioToolbox
import CoreAudioTypes

/// Hardware ASBD snapshot read directly from the output AudioUnit (`RemoteIO` on tvOS/iOS,
/// `DefaultOutput` on macOS).
public struct OutputUnitHardwareProbe: Codable, Sendable {
    public let unitSubType: String
    public let requestedSessionSampleRate: Double
    public let requestedSessionChannels: Int
    public let hardwareScopeOutputASBD: ASBDSnapshot?
    public let clientScopeInputASBD: ASBDSnapshot?
    public let status: Int32
    public let statusDescription: String
    public let routeSummary: String
}

/// Probes public `AudioUnit` (`kAudioUnitSubType_RemoteIO` on tvOS/iOS) hardware stream formats,
/// compressed format acceptance, and (strictly opt-in) bit-exact Int16 PCM carrier IEC 61937 output.
public final class RemoteIOExperiment: @unchecked Sendable {

    public init() {}

    /// Arm 3A (Safe, zero audio output): Instantiates the platform output AudioUnit across multiple
    /// `AVAudioSession` sample-rate / channel configurations and records the actual hardware Bus 0
    /// Output Scope ASBD and Client Bus 0 Input Scope ASBD.
    public func probeHardwareStreamFormats(runGuard: ProbeRunGuard? = nil) -> [OutputUnitHardwareProbe] {
        let activeRunGuard = runGuard ?? ProbeRunGuard()
        let configs: [(rate: Double, channels: Int)] = [
            (48_000, 2),
            (48_000, 6),
            (48_000, 8),
            (48_000, 32),
            (192_000, 2),
            (192_000, 8),
        ]
        var results: [OutputUnitHardwareProbe] = []

        for cfg in configs {
            guard activeRunGuard.checkHDMI() else {
                results.append(OutputUnitHardwareProbe(
                    unitSubType: "not started",
                    requestedSessionSampleRate: cfg.rate,
                    requestedSessionChannels: cfg.channels,
                    hardwareScopeOutputASBD: nil,
                    clientScopeInputASBD: nil,
                    status: kAudio_ParamError,
                    statusDescription: "SKIPPED: \(activeRunGuard.stopReason ?? "HDMI route guard stopped negotiation.")",
                    routeSummary: AudioRouteInspector.currentSnapshot().oneLineSummary
                ))
                continue
            }
            _ = AudioRouteInspector.configurePlaybackPreferences(
                preferredSampleRate: cfg.rate,
                preferredChannels: cfg.channels
            )
            guard activeRunGuard.checkHDMI() else {
                results.append(OutputUnitHardwareProbe(
                    unitSubType: "not started",
                    requestedSessionSampleRate: cfg.rate,
                    requestedSessionChannels: cfg.channels,
                    hardwareScopeOutputASBD: nil,
                    clientScopeInputASBD: nil,
                    status: kAudio_ParamError,
                    statusDescription: "SKIPPED: \(activeRunGuard.stopReason ?? "HDMI route guard stopped negotiation.")",
                    routeSummary: AudioRouteInspector.currentSnapshot().oneLineSummary
                ))
                continue
            }
            let route = AudioRouteInspector.currentSnapshot().oneLineSummary
            let (unitSubType, unit, createStatus) = createOutputAudioUnit()
            guard createStatus == noErr, let au = unit else {
                results.append(OutputUnitHardwareProbe(
                    unitSubType: unitSubType,
                    requestedSessionSampleRate: cfg.rate,
                    requestedSessionChannels: cfg.channels,
                    hardwareScopeOutputASBD: nil,
                    clientScopeInputASBD: nil,
                    status: createStatus,
                    statusDescription: FourCC.formatOSStatus(createStatus),
                    routeSummary: route
                ))
                continue
            }
            defer { AudioComponentInstanceDispose(au) }

            let initStatus = AudioUnitInitialize(au)
            var hwASBD = AudioStreamBasicDescription()
            var hwSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            let hwStatus = AudioUnitGetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &hwASBD, &hwSize)

            var clientASBD = AudioStreamBasicDescription()
            var clientSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            let clientStatus = AudioUnitGetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &clientASBD, &clientSize)

            AudioUnitUninitialize(au)

            results.append(OutputUnitHardwareProbe(
                unitSubType: unitSubType,
                requestedSessionSampleRate: cfg.rate,
                requestedSessionChannels: cfg.channels,
                hardwareScopeOutputASBD: hwStatus == noErr ? ASBDSnapshot(hwASBD) : nil,
                clientScopeInputASBD: clientStatus == noErr ? ASBDSnapshot(clientASBD) : nil,
                status: initStatus,
                statusDescription: FourCC.formatOSStatus(initStatus),
                routeSummary: route
            ))
        }

        // Restore session preferences only while the original HDMI output is still active.
        if activeRunGuard.checkHDMI() {
            _ = AudioRouteInspector.configurePlaybackPreferences(
                preferredSampleRate: 48_000,
                preferredChannels: 0
            )
        }
        return results
    }

    /// Arm 3B (Safe, zero audio output): Tests whether setting each compressed FormatID on
    /// Bus 0 Input Scope of `RemoteIO` is accepted or rejected by CoreAudio.
    public func probeCompressedFormatAcceptance(runGuard: ProbeRunGuard? = nil) -> [ExperimentOutcome] {
        let activeRunGuard = runGuard ?? ProbeRunGuard()
        var outcomes: [ExperimentOutcome] = []

        for candidate in ProbedFormatCandidate.negotiationMatrix {
            let routeBefore = AudioRouteInspector.currentSnapshot().oneLineSummary
            guard activeRunGuard.checkHDMI() else {
                outcomes.append(ExperimentOutcome(
                    id: "au_fmt_\(candidate.id)",
                    backend: "AudioUnit(RemoteIO)",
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
            let (subType, unit, createStatus) = createOutputAudioUnit()
            guard createStatus == noErr, let au = unit else {
                outcomes.append(ExperimentOutcome(
                    id: "au_fmt_\(candidate.id)",
                    backend: "AudioUnit(\(subType))",
                    codec: candidate.label,
                    requestedFormat: ASBDSnapshot(candidate.asbd),
                    openStatus: createStatus,
                    routeBefore: routeBefore,
                    routeAfter: routeBefore,
                    notes: ["AudioComponentInstanceNew failed"]
                ))
                continue
            }
            defer { AudioComponentInstanceDispose(au) }

            var asbd = candidate.asbd
            let setStatus = AudioUnitSetProperty(
                au,
                kAudioUnitProperty_StreamFormat,
                kAudioUnitScope_Input,
                0,
                &asbd,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            )

            var negotiated: ASBDSnapshot?
            var initStatus: OSStatus?
            var notes = [candidate.notes]
            if setStatus == noErr {
                let st = AudioUnitInitialize(au)
                initStatus = st
                if st == noErr {
                    var readBack = AudioStreamBasicDescription()
                    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                    if AudioUnitGetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &readBack, &size) == noErr {
                        negotiated = ASBDSnapshot(readBack)
                    }
                    AudioUnitUninitialize(au)
                } else {
                    notes.append("SetProperty returned noErr but AudioUnitInitialize rejected format: \(FourCC.formatOSStatus(st))")
                }
            }

            outcomes.append(ExperimentOutcome(
                id: "au_fmt_\(candidate.id)",
                backend: "AudioUnit(\(subType))",
                codec: candidate.label,
                requestedFormat: ASBDSnapshot(candidate.asbd),
                negotiatedFormat: negotiated,
                openStatus: setStatus,
                startStatus: initStatus,
                routeBefore: routeBefore,
                routeAfter: AudioRouteInspector.currentSnapshot().oneLineSummary,
                notes: notes
            ))
        }
        return outcomes
    }

    /// Arm 3C (SAFETY-GATED): Sends IEC 61937 bursts packed into bit-exact Int16 interleaved
    /// `kAudioFormatLinearPCM` via `RemoteIO` at the specified sample rate and channel count.
    ///
    /// - Important: Blocked unless `policy.allowPCMCarrierIEC61937 == true`. Keep AVR volume at
    ///   minimum before enabling. If tvOS resamples, mixes, or applies DSP, the receiver will not
    ///   lock on and will output digital static as PCM.
    public func runBitExactPCMCarrierExperiment(
        id: String,
        codecLabel: String,
        sampleRate: Double,
        channels: UInt32,
        nonMixableFlag: Bool,
        bursts: [Data],
        durationSeconds: Double = 4.0,
        policy: ProbeSafetyPolicy,
        runGuard: ProbeRunGuard? = nil
    ) -> ExperimentOutcome {
        let flags = ProbedFormatCandidate.signedInt16PackedFlags
            | (nonMixableFlag ? kAudioFormatFlagIsNonMixable : 0)
        let bytesPerFrame = channels * 2
        let requestedASBD = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: flags,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 16,
            mReserved: 0
        )

        let routeBefore = AudioRouteInspector.currentSnapshot().oneLineSummary
        let activeRunGuard = runGuard ?? ProbeRunGuard()
        guard policy.allowPCMCarrierIEC61937 else {
            return ExperimentOutcome(
                id: id,
                backend: "AudioUnit(RemoteIO-PCMCarrier)",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(requestedASBD),
                openStatus: kAudioFormatUnsupportedDataFormatError,
                routeBefore: routeBefore,
                routeAfter: routeBefore,
                notes: ["BLOCKED by ProbeSafetyPolicy: enable allowPCMCarrierIEC61937 only after lowering AVR volume to minimum."]
            )
        }

        guard !bursts.isEmpty, bursts.allSatisfy({ !$0.isEmpty && $0.contains(where: { $0 != 0 }) }) else {
            return ExperimentOutcome(
                id: id,
                backend: "AudioUnit(RemoteIO-PCMCarrier)",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(requestedASBD),
                openStatus: kAudio_ParamError,
                routeBefore: routeBefore,
                routeAfter: routeBefore,
                rendererStatus: "not started",
                notes: ["BLOCKED: No valid nonempty IEC 61937 bursts supplied."]
            )
        }
        guard activeRunGuard.checkHDMI() else {
            return ExperimentOutcome(
                id: id,
                backend: "AudioUnit(RemoteIO-PCMCarrier)",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(requestedASBD),
                openStatus: kAudio_ParamError,
                routeBefore: routeBefore,
                routeAfter: routeBefore,
                rendererStatus: "not started",
                abortReason: activeRunGuard.stopReason,
                notes: ["BLOCKED: \(activeRunGuard.stopReason ?? "HDMI route guard stopped PCM carrier playback.")"]
            )
        }

        let (subType, unit, createStatus) = createOutputAudioUnit()
        guard createStatus == noErr, let au = unit else {
            return ExperimentOutcome(
                id: id,
                backend: "AudioUnit(\(subType)-PCMCarrier)",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(requestedASBD),
                openStatus: createStatus,
                routeBefore: routeBefore,
                routeAfter: AudioRouteInspector.currentSnapshot().oneLineSummary,
                notes: ["Failed to instantiate \(subType)"]
            )
        }
        defer { AudioComponentInstanceDispose(au) }

        // Concatenate bursts into one contiguous ring buffer for lock-free render callback reads.
        var ringBytes = Data()
        for b in bursts { ringBytes.append(b) }
        guard !ringBytes.isEmpty else {
            return ExperimentOutcome(
                id: id,
                backend: "AudioUnit(\(subType)-PCMCarrier)",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(requestedASBD),
                openStatus: kAudio_ParamError,
                routeBefore: routeBefore,
                routeAfter: AudioRouteInspector.currentSnapshot().oneLineSummary,
                notes: ["Empty burst ring"]
            )
        }

        final class RenderContext {
            let ring: [UInt8]
            let runGuard: ProbeRunGuard
            var readOffset: Int = 0
            var callbacks: Int = 0
            var bytesWritten: Int = 0
            var underruns: Int = 0
            var aborted = false

            init(data: Data, runGuard: ProbeRunGuard) {
                self.ring = [UInt8](data)
                self.runGuard = runGuard
            }
        }

        let ctx = RenderContext(data: ringBytes, runGuard: activeRunGuard)
        let unmanagedCtx = Unmanaged.passRetained(ctx)
        defer { unmanagedCtx.release() }

        var clientASBD = requestedASBD
        let setFmtStatus = AudioUnitSetProperty(
            au,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            0,
            &clientASBD,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        guard setFmtStatus == noErr else {
            return ExperimentOutcome(
                id: id,
                backend: "AudioUnit(\(subType)-PCMCarrier)",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(requestedASBD),
                openStatus: setFmtStatus,
                routeBefore: routeBefore,
                routeAfter: AudioRouteInspector.currentSnapshot().oneLineSummary,
                notes: ["kAudioUnitProperty_StreamFormat rejected: \(FourCC.formatOSStatus(setFmtStatus))"]
            )
        }

        let renderCallback: AURenderCallback = { inRefCon, _, _, _, _, ioData in
            guard let ioData else { return noErr }
            let context = Unmanaged<RenderContext>.fromOpaque(inRefCon).takeUnretainedValue()
            context.callbacks += 1
            if context.runGuard.stopReason != nil {
                context.aborted = true
                let first = ioData.pointee.mBuffers
                if let data = first.mData {
                    memset(data, 0, Int(first.mDataByteSize))
                }
                return noErr
            }
            let first = ioData.pointee.mBuffers
            guard let dstRaw = first.mData else {
                context.underruns += 1
                return noErr
            }
            let byteCount = Int(first.mDataByteSize)
            let dst = dstRaw.assumingMemoryBound(to: UInt8.self)
            let ringCount = context.ring.count
            var remaining = byteCount
            var dstPos = 0
            while remaining > 0 {
                let chunk = min(remaining, ringCount - context.readOffset)
                context.ring.withUnsafeBufferPointer { src in
                    if let base = src.baseAddress {
                        memcpy(dst.advanced(by: dstPos), base.advanced(by: context.readOffset), chunk)
                    }
                }
                context.readOffset = (context.readOffset + chunk) % ringCount
                dstPos += chunk
                remaining -= chunk
            }
            context.bytesWritten += byteCount
            return noErr
        }

        var cbStruct = AURenderCallbackStruct(
            inputProc: renderCallback,
            inputProcRefCon: unmanagedCtx.toOpaque()
        )
        let setCbStatus = AudioUnitSetProperty(
            au,
            kAudioUnitProperty_SetRenderCallback,
            kAudioUnitScope_Input,
            0,
            &cbStruct,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )
        guard setCbStatus == noErr else {
            return ExperimentOutcome(
                id: id,
                backend: "AudioUnit(\(subType)-PCMCarrier)",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(requestedASBD),
                openStatus: setCbStatus,
                routeBefore: routeBefore,
                routeAfter: AudioRouteInspector.currentSnapshot().oneLineSummary,
                notes: ["SetRenderCallback failed: \(FourCC.formatOSStatus(setCbStatus))"]
            )
        }

        let initStatus = AudioUnitInitialize(au)
        guard initStatus == noErr else {
            return ExperimentOutcome(
                id: id,
                backend: "AudioUnit(\(subType)-PCMCarrier)",
                codec: codecLabel,
                requestedFormat: ASBDSnapshot(requestedASBD),
                openStatus: initStatus,
                routeBefore: routeBefore,
                routeAfter: AudioRouteInspector.currentSnapshot().oneLineSummary,
                notes: ["AudioUnitInitialize failed: \(FourCC.formatOSStatus(initStatus))"]
            )
        }
        defer { AudioUnitUninitialize(au) }

        var hwASBD = AudioStreamBasicDescription()
        var hwSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let negotiated: ASBDSnapshot? =
            AudioUnitGetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &hwASBD, &hwSize) == noErr
            ? ASBDSnapshot(hwASBD) : nil

        var startStatus = kAudio_ParamError
        if activeRunGuard.checkHDMI() {
            startStatus = AudioOutputUnitStart(au)
        }
        var abortReason: String?
        if startStatus == noErr {
            let requestedDuration = durationSeconds.isFinite ? max(0, durationSeconds) : 0
            let policyDurationLimit = policy.maxPlaybackSeconds.isFinite ? max(0, policy.maxPlaybackSeconds) : 0
            let deadline = Date().addingTimeInterval(min(requestedDuration, policyDurationLimit))
            while Date() < deadline {
                guard activeRunGuard.checkHDMI() else {
                    abortReason = activeRunGuard.stopReason ?? "HDMI route guard stopped RemoteIO playback."
                    AudioOutputUnitStop(au)
                    break
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            AudioOutputUnitStop(au)
            if ctx.aborted, abortReason == nil {
                abortReason = activeRunGuard.stopReason ?? "RemoteIO callback stopped after an audio route/session event."
            }
        } else if activeRunGuard.stopReason != nil {
            abortReason = activeRunGuard.stopReason
        }

        let routeAfter = AudioRouteInspector.currentSnapshot().oneLineSummary
        let carrierMbps = (sampleRate * Double(bytesPerFrame) * 8.0) / 1_000_000.0
        var notes: [String] = [
            "callbacks=\(ctx.callbacks) bytesWritten=\(ctx.bytesWritten)",
            "softwarePlaybackSucceeded=false; RemoteIO output clock progression is not exposed here.",
            "WARNING: Verify on physical AVR whether stream locked as \(codecLabel) or played as PCM noise.",
        ]
        if let abortReason { notes.append("aborted=\(abortReason)") }
        if let neg = negotiated, abs(neg.sampleRate - sampleRate) > 1.0 {
            notes.append("SAMPLE RATE MISMATCH: requested \(Int(sampleRate))Hz, hardware negotiated \(Int(neg.sampleRate))Hz — resampling destroys IEC 61937 sync!")
        }

        return ExperimentOutcome(
            id: id,
            backend: "AudioUnit(\(subType)-PCMCarrier)",
            codec: codecLabel,
            requestedFormat: ASBDSnapshot(requestedASBD),
            negotiatedFormat: negotiated,
            openStatus: initStatus,
            startStatus: startStatus,
            routeBefore: routeBefore,
            routeAfter: routeAfter,
            packetsSubmitted: 0,
            burstsCompleted: 0,
            underruns: ctx.underruns,
            carrierBitrateMbps: carrierMbps,
            rendererStatus: startStatus != noErr ? "not started" : (abortReason == nil ? "running" : "aborted"),
            softwarePlaybackSucceeded: false,
            abortReason: abortReason,
            notes: notes
        )
    }

    private func createOutputAudioUnit() -> (String, AudioUnit?, OSStatus) {
        #if os(tvOS) || os(iOS)
        let subType = kAudioUnitSubType_RemoteIO
        let name = "RemoteIO"
        #else
        let subType = kAudioUnitSubType_DefaultOutput
        let name = "DefaultOutput"
        #endif
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: subType,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let comp = AudioComponentFindNext(nil, &desc) else {
            return (name, nil, kAudioUnitErr_FailedInitialization)
        }
        var unit: AudioUnit?
        let status = AudioComponentInstanceNew(comp, &unit)
        return (name, unit, status)
    }
}
