import AVFoundation
import AetherLibavcodec
import Foundation
import Testing
@testable import AetherEngine

@Suite("External Audio Source & Synchronization")
struct ExternalAudioSyncTests {

    private struct PRNG {
        var state: UInt64
        mutating func nextUniform() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((state >> 33) & 0x7FFF_FFFF) / Double(0x8000_0000)
        }
    }

    /// Synthesize a shared non-periodic Music & Effects stem (low bass + high percussion bursts)
    /// plus a language-specific mid-band "dub" track so cross-language alignment is tested realistically.
    private func makeCrossLanguagePCM(
        durationSeconds: Double,
        shiftSeconds: Double,
        dubSeed: UInt64,
        dubFrequency: Double,
        sampleRate: Double = 48_000
    ) -> [Float] {
        let total = Int((durationSeconds * sampleRate).rounded())
        var out = [Float](repeating: 0, count: total)

        // Non-periodic M&E event times (in primary reference timeline).
        var rng = PRNG(state: 0xC0FFEE_1234)
        var eventStarts: [Double] = []
        var cursor = 1.5
        while cursor < durationSeconds + abs(shiftSeconds) + 5.0 {
            eventStarts.append(cursor)
            cursor += 0.9 + 2.8 * rng.nextUniform()
        }

        // Language-specific dialogue bursts (completely different seed/cadence/pitch per language).
        var dubRng = PRNG(state: dubSeed)
        var dubStarts: [Double] = []
        var dCursor = 0.8
        while dCursor < durationSeconds {
            dubStarts.append(dCursor)
            dCursor += 0.6 + 2.2 * dubRng.nextUniform()
        }

        // Render M&E bursts shifted by `shiftSeconds`:
        // Primary has event at `t_p = e`.
        // Secondary must be delayed by `offset` to match, so secondary's event occurs at `t_s = e - offset`.
        let burstLen = Int(0.28 * sampleRate)
        for e in eventStarts {
            let startSec = e - shiftSeconds
            let startSample = Int((startSec * sampleRate).rounded())
            for k in 0..<burstLen {
                let idx = startSample + k
                guard idx >= 0, idx < total else { continue }
                let t = Double(k) / sampleRate
                let env = Float(exp(-t * 8.0))
                let bass = Float(sin(2.0 * .pi * 110.0 * t)) * 0.45
                let high = Float(sin(2.0 * .pi * 5400.0 * t)) * 0.30
                out[idx] += env * (bass + high)
            }
        }

        // Render uncorrelated mid-band "dialogue" bursts.
        let dubLen = Int(0.55 * sampleRate)
        for d in dubStarts {
            let startSample = Int((d * sampleRate).rounded())
            for k in 0..<dubLen {
                let idx = startSample + k
                guard idx >= 0, idx < total else { continue }
                let t = Double(k) / sampleRate
                let env = Float(sin(.pi * Double(k) / Double(dubLen)))
                out[idx] += env * 0.35 * Float(sin(2.0 * .pi * dubFrequency * t))
            }
        }

        return out
    }

    private func writeWAVFile(monoPCM: [Float], sampleRate: Int = 48_000, to url: URL) throws {
        var pcm = Data(capacity: monoPCM.count * 2)
        for sample in monoPCM {
            let clamped = max(-1.0, min(1.0, sample))
            let i16 = Int16((clamped * 32_767.0).rounded())
            withUnsafeBytes(of: i16.littleEndian) { pcm.append(contentsOf: $0) }
        }
        var d = Data()
        func str(_ s: String) { d.append(s.data(using: .ascii)!) }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        str("RIFF"); u32(UInt32(36 + pcm.count)); str("WAVE")
        str("fmt "); u32(16); u16(1); u16(1); u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        str("data"); u32(UInt32(pcm.count)); d.append(pcm)
        try d.write(to: url)
    }

    @Test("ExternalAudioSource clamps offsets and formats deterministic description")
    func externalAudioSourceClampingAndDescription() {
        let u = URL(string: "https://example.com/audio.mkv")!
        #expect(ExternalAudioSource.clampOffset(999) == ExternalAudioSource.maxAbsOffsetSeconds)
        #expect(ExternalAudioSource.clampOffset(-999) == -ExternalAudioSource.maxAbsOffsetSeconds)
        #expect(ExternalAudioSource.clampOffset(.nan) == 0)
        #expect(ExternalAudioSource.clampOffset(.infinity) == 0)

        let a = ExternalAudioSource(
            url: u,
            httpHeaders: ["B": "2", "A": "1"],
            trackIndex: 3,
            offsetSeconds: 250
        )
        let b = ExternalAudioSource(
            url: u,
            httpHeaders: ["A": "1", "B": "2"],
            trackIndex: 3,
            offsetSeconds: 120
        )
        #expect(a == b)
        #expect(a.description == b.description)
        #expect(a.offsetSeconds == 120)
    }

    @Test("SessionOptionCorrection allows externalAudio edits and refuses software flip when attached")
    func sessionOptionCorrectionExternalAudioRules() {
        let base = LoadOptions()
        var proposed = base
        proposed.externalAudio = ExternalAudioSource(
            url: URL(string: "https://example.com/dub.mkv")!,
            offsetSeconds: 4.5
        )
        #expect(SessionOptionCorrection.refusedFields(from: base, to: proposed).isEmpty)
        #expect(SessionOptionCorrection.changedFields(from: base, to: proposed) == ["externalAudio"])

        let refusal = SessionOptionCorrection.decodePathRefusal(
            routedSoftware: false,
            preferred: .software,
            codecID: AV_CODEC_ID_H264,
            dvProfile: nil,
            dvBLCompatID: nil,
            opensProfile5: false,
            isLive: false,
            hasCompanionAudioReader: false,
            hasExternalAudio: true
        )
        #expect(refusal == .externalAudioIsNativeOnly)
    }

    @Test("setExternalAudio refuses remote-HLS bypass sessions with externalAudioIsNativeOnly")
    @MainActor
    func setExternalAudioRefusesRemoteBypass() async throws {
        let engine = try AetherEngine()
        engine._testSetLiveRoute(isLive: false, route: .remoteBypass)
        let source = ExternalAudioSource(url: URL(string: "https://example.com/dub.mkv")!)
        do {
            try await engine.setExternalAudio(source)
            Issue.record("Expected setExternalAudio to throw sessionNotReloadable(.externalAudioIsNativeOnly)")
        } catch let error as AetherEngineError {
            guard case .sessionNotReloadable(.externalAudioIsNativeOnly) = error else {
                Issue.record("Unexpected AetherEngineError: \(error)")
                return
            }
        }
    }

    @Test("Matcher recovers positive, negative, and zero cross-language shifts")
    func matcherRecoversCrossLanguageShifts() {
        let primaryPCM = makeCrossLanguagePCM(
            durationSeconds: 32, shiftSeconds: 0, dubSeed: 101, dubFrequency: 780)
        // Window from 4 s ..< 29 s (25 s)
        let pStart = 4 * 48_000
        let pEnd = 29 * 48_000
        let primaryFeat = ExternalAudioSyncMatcher.extractFeatures(
            monoPCM: Array(primaryPCM[pStart..<pEnd]),
            sampleRate: 48_000,
            startTimeSeconds: 4.0
        )

        for targetShift in [4.32, -12.75, 0.0] {
            let secPCM = makeCrossLanguagePCM(
                durationSeconds: 70, shiftSeconds: targetShift, dubSeed: 909, dubFrequency: 1350)
            let secFeat = ExternalAudioSyncMatcher.extractFeatures(
                monoPCM: secPCM,
                sampleRate: 48_000,
                startTimeSeconds: 0.0
            )
            let estimate = ExternalAudioSyncMatcher.estimate(
                primary: primaryFeat,
                secondary: secFeat,
                maxShiftSeconds: 35.0
            )
            #expect(estimate != nil, "expected estimate for shift \(targetShift)")
            if let estimate {
                #expect(estimate.isReliable, "expected reliable estimate for \(targetShift), standout=\(estimate.standout) rival=\(estimate.rival) halves=\(estimate.halvesApart)")
                #expect(abs(estimate.offsetSeconds - targetShift) <= 0.06,
                        "expected \(targetShift)s, got \(estimate.offsetSeconds)s")
            }
        }
    }

    @Test("Matcher rejects uncorrelated noise")
    func matcherRejectsUncorrelatedNoise() {
        var rng1 = PRNG(state: 11)
        var rng2 = PRNG(state: 97)
        let n1 = (0..<(48_000 * 24)).map { _ in Float(rng1.nextUniform() * 0.4 - 0.2) }
        let n2 = (0..<(48_000 * 60)).map { _ in Float(rng2.nextUniform() * 0.4 - 0.2) }

        let f1 = ExternalAudioSyncMatcher.extractFeatures(monoPCM: n1, sampleRate: 48_000, startTimeSeconds: 10)
        let f2 = ExternalAudioSyncMatcher.extractFeatures(monoPCM: n2, sampleRate: 48_000, startTimeSeconds: 0)
        let est = ExternalAudioSyncMatcher.estimate(primary: f1, secondary: f2, maxShiftSeconds: 20)
        #expect(est == nil || est?.isReliable == false)
    }

    @Test("ExternalAudioSynchronizer probes and aligns shifted audio files end-to-end")
    func synchronizerRecoversShiftFromFiles() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ext-audio-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let primaryURL = dir.appendingPathComponent("primary.wav")
        let secondaryURL = dir.appendingPathComponent("secondary.wav")

        let expectedOffset = 3.40
        let pPCM = makeCrossLanguagePCM(durationSeconds: 36, shiftSeconds: 0, dubSeed: 222, dubFrequency: 720)
        let sPCM = makeCrossLanguagePCM(durationSeconds: 42, shiftSeconds: expectedOffset, dubSeed: 777, dubFrequency: 1480)
        try writeWAVFile(monoPCM: pPCM, to: primaryURL)
        try writeWAVFile(monoPCM: sPCM, to: secondaryURL)

        let probe = try await ExternalAudioSynchronizer.probeAudioTracks(url: secondaryURL)
        #expect(probe.tracks.count == 1)

        let est = try await ExternalAudioSynchronizer.synchronize(
            primaryURL: primaryURL,
            secondaryURL: secondaryURL,
            anchorSeconds: 8.0,
            durationSeconds: 36.0,
            windowSeconds: 22.0,
            maxShiftSeconds: 15.0
        )
        #expect(est.isReliable)
        #expect(abs(est.offsetSeconds - expectedOffset) <= 0.12,
                "expected ~\(expectedOffset)s, got \(est.offsetSeconds)s")
    }

    @Test("HLSVideoEngine mounts and cuts segments with VOD externalAudioSource")
    @MainActor
    func hlsVideoEngineMountsExternalVODAudio() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ext-audio-hls-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let videoURL = dir.appendingPathComponent("video.mp4")
        let sideURL = dir.appendingPathComponent("dub.wav")

        // Write a tiny 6 s H.264 + AAC primary MP4 via AVAssetWriter.
        let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mp4)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 128,
            AVVideoHeightKey: 72,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 128,
                kCVPixelBufferHeightKey as String: 72,
            ]
        )
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
        ])
        writer.add(videoInput)
        writer.add(audioInput)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var fmtDesc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fmtDesc
        )
        let audioFormat = try #require(fmtDesc)

        let totalVideoFrames = 144 // 6 s @ 24 fps
        let chunkFrames = 4800
        let totalAudioChunks = 60 // 6 s
        var vFrame = 0
        var aChunk = 0
        var videoDone = false
        var audioDone = false
        var lastProgress = ContinuousClock.now

        while !(videoDone && audioDone), writer.status == .writing,
              ContinuousClock.now - lastProgress < .seconds(15) {
            if !videoDone, videoInput.isReadyForMoreMediaData {
                var pixelBufferOut: CVPixelBuffer?
                CVPixelBufferCreate(nil, 128, 72, kCVPixelFormatType_32BGRA, nil, &pixelBufferOut)
                if let px = pixelBufferOut {
                    let pts = CMTime(value: Int64(vFrame), timescale: 24)
                    if adaptor.append(px, withPresentationTime: pts) {
                        vFrame += 1
                        lastProgress = ContinuousClock.now
                    }
                }
                if vFrame >= totalVideoFrames {
                    videoInput.markAsFinished()
                    videoDone = true
                }
            } else if !audioDone, audioInput.isReadyForMoreMediaData {
                var block: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: nil, memoryBlock: nil, blockLength: chunkFrames * 2,
                    blockAllocator: nil, customBlockSource: nil,
                    offsetToData: 0, dataLength: chunkFrames * 2,
                    flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
                )
                if let block {
                    CMBlockBufferFillDataBytes(
                        with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: chunkFrames * 2
                    )
                    var sbuf: CMSampleBuffer?
                    let pts = CMTime(value: Int64(aChunk * chunkFrames), timescale: 48_000)
                    CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                        allocator: nil, dataBuffer: block, formatDescription: audioFormat,
                        sampleCount: chunkFrames, presentationTimeStamp: pts,
                        packetDescriptions: nil, sampleBufferOut: &sbuf
                    )
                    if let sbuf, audioInput.append(sbuf) {
                        aChunk += 1
                        lastProgress = ContinuousClock.now
                    }
                }
                if aChunk >= totalAudioChunks {
                    audioInput.markAsFinished()
                    audioDone = true
                }
            } else {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        if !videoDone { videoInput.markAsFinished() }
        if !audioDone { audioInput.markAsFinished() }
        await writer.finishWriting()
        #expect(writer.status == .completed)

        let dubPCM = makeCrossLanguagePCM(durationSeconds: 7.0, shiftSeconds: 0.5, dubSeed: 333, dubFrequency: 880)
        try writeWAVFile(monoPCM: dubPCM, to: sideURL)

        let ext = ExternalAudioSource(url: sideURL, trackIndex: 0, offsetSeconds: 0.5)
        let session = HLSVideoEngine(url: videoURL, externalAudioSource: ext)
        defer { session.stop(reason: .sessionStopped) }
        try await Task.detached(priority: .userInitiated) {
            try session.prepare()
        }.value
        let playlistURL = try session.serve(panelIsInHDRMode: false)

        #expect(playlistURL.isFileURL == false)
        #expect(session.externalAudioTracks.count == 1)
        #expect(session.activeExternalAudioTrackIndex == 0)
        #expect(session.sideAudioDemuxer != nil)
    }
}
