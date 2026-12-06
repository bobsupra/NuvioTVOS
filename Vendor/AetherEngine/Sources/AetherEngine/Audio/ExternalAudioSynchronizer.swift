import AVFAudio
import Foundation
import AetherLibavformat
import AetherLibavutil

/// Result of probing a candidate secondary audio URL.
public struct ExternalAudioProbeResult: Sendable, Equatable {
    public let tracks: [TrackInfo]
    public let durationSeconds: Double?

    public init(tracks: [TrackInfo], durationSeconds: Double?) {
        self.tracks = tracks
        self.durationSeconds = durationSeconds
    }
}

public enum ExternalAudioSynchronizerError: Error, LocalizedError {
    case noAudioStream(URL)
    case insufficientAudio(String)

    public var errorDescription: String? {
        switch self {
        case .noAudioStream(let url):
            return "No audio stream found in \(url.lastPathComponent)"
        case .insufficientAudio(let reason):
            return "Could not extract enough audio to synchronize (\(reason))"
        }
    }
}

/// Probes secondary audio sources and aligns them against the primary video's audio via FFmpeg
/// window extraction + `ExternalAudioSyncMatcher`.
public enum ExternalAudioSynchronizer {

    /// Open `url` long enough to list its audio tracks and duration.
    public static func probeAudioTracks(
        url: URL,
        httpHeaders: [String: String] = [:]
    ) async throws -> ExternalAudioProbeResult {
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let demuxer = Demuxer()
            defer { demuxer.close() }
            try demuxer.open(
                url: url,
                extraHeaders: httpHeaders,
                profile: DemuxerOpenProfile.playback.skippingAttachments(),
                isLive: false
            )
            let tracks = demuxer.audioTrackInfos()
            let dur = demuxer.duration
            return ExternalAudioProbeResult(
                tracks: tracks,
                durationSeconds: dur.isFinite && dur > 0 ? dur : nil
            )
        }.value
    }

    /// Estimate the presentation offset (`ExternalAudioSource.offsetSeconds`) that aligns `secondaryURL`
    /// onto `primaryURL` around `anchorSeconds`.
    ///
    /// When `preCapturedPrimary` is provided (from `AetherEngine`'s live audio tap), the primary source
    /// is not fetched at all. Otherwise, a bounded 25 s window is extracted from `primaryURL` in parallel
    /// with the search window on `secondaryURL`.
    public static func synchronize(
        primaryURL: URL,
        primaryHeaders: [String: String] = [:],
        primaryTrackIndex: Int? = nil,
        preCapturedPrimary: ExternalAudioBandFeatures? = nil,
        secondaryURL: URL,
        secondaryHeaders: [String: String] = [:],
        secondaryTrackIndex: Int? = nil,
        anchorSeconds: Double,
        durationSeconds: Double? = nil,
        windowSeconds: Double = 25.0,
        maxShiftSeconds: Double = ExternalAudioSyncMatcher.defaultMaxShiftSeconds
    ) async throws -> ExternalAudioSyncEstimate {
        try Task.checkCancellation()

        // If we are right at the beginning of a feature, prefer ~2 minutes in (or 20% in) so
        // differing studio logos / cold-open bumpers do not confuse the initial offset.
        let primaryAnchor: Double = {
            if let preCapturedPrimary {
                return max(0, preCapturedPrimary.startTimeSeconds)
            }
            if anchorSeconds < 45, let dur = durationSeconds, dur > 180 {
                return min(120.0, dur * 0.20)
            }
            return max(0, anchorSeconds - 5.0)
        }()

        let attempt = try await runWindowAttempt(
            primaryURL: primaryURL,
            primaryHeaders: primaryHeaders,
            primaryTrackIndex: primaryTrackIndex,
            preCapturedPrimary: preCapturedPrimary,
            secondaryURL: secondaryURL,
            secondaryHeaders: secondaryHeaders,
            secondaryTrackIndex: secondaryTrackIndex,
            anchor: primaryAnchor,
            windowSeconds: windowSeconds,
            maxShiftSeconds: maxShiftSeconds
        )
        if let estimate = attempt, estimate.isReliable {
            return estimate
        }

        // One fallback probe deeper into the file if we started near 0 without a pre-captured tap
        // and the initial window hit silence/music-only intro.
        if preCapturedPrimary == nil,
           anchorSeconds < 45,
           let dur = durationSeconds,
           dur > 300 {
            let fallbackAnchor = dur * 0.45
            if abs(fallbackAnchor - primaryAnchor) > 30 {
                if let retry = try await runWindowAttempt(
                    primaryURL: primaryURL,
                    primaryHeaders: primaryHeaders,
                    primaryTrackIndex: primaryTrackIndex,
                    preCapturedPrimary: nil,
                    secondaryURL: secondaryURL,
                    secondaryHeaders: secondaryHeaders,
                    secondaryTrackIndex: secondaryTrackIndex,
                    anchor: fallbackAnchor,
                    windowSeconds: windowSeconds,
                    maxShiftSeconds: maxShiftSeconds
                ) {
                    if retry.isReliable { return retry }
                    if let first = attempt {
                        return retry.standout >= first.standout ? retry : first
                    }
                    return retry
                }
            }
        }

        if let attempt {
            return attempt
        }
        throw ExternalAudioSynchronizerError.insufficientAudio("no matching correlation window")
    }

    private static func runWindowAttempt(
        primaryURL: URL,
        primaryHeaders: [String: String],
        primaryTrackIndex: Int?,
        preCapturedPrimary: ExternalAudioBandFeatures?,
        secondaryURL: URL,
        secondaryHeaders: [String: String],
        secondaryTrackIndex: Int?,
        anchor: Double,
        windowSeconds: Double,
        maxShiftSeconds: Double
    ) async throws -> ExternalAudioSyncEstimate? {
        try Task.checkCancellation()

        let secStart = max(0, anchor - maxShiftSeconds)
        let secEnd = anchor + windowSeconds + maxShiftSeconds

        async let primaryFeaturesTask: ExternalAudioBandFeatures = {
            if let preCapturedPrimary {
                return preCapturedPrimary
            }
            return try await extractWindowFeatures(
                url: primaryURL,
                httpHeaders: primaryHeaders,
                trackIndex: primaryTrackIndex,
                windowStart: anchor,
                windowEnd: anchor + windowSeconds
            )
        }()

        async let secondaryFeaturesTask: ExternalAudioBandFeatures = extractWindowFeatures(
            url: secondaryURL,
            httpHeaders: secondaryHeaders,
            trackIndex: secondaryTrackIndex,
            windowStart: secStart,
            windowEnd: secEnd
        )

        let (primaryFeatures, secondaryFeatures) = try await (primaryFeaturesTask, secondaryFeaturesTask)
        return ExternalAudioSyncMatcher.estimate(
            primary: primaryFeatures,
            secondary: secondaryFeatures,
            maxShiftSeconds: maxShiftSeconds
        )
    }

    /// Extract a bounded mono 48 kHz window `[windowStart, windowEnd]` (media-relative seconds)
    /// from `url` and return its 50 fps multi-band features.
    static func extractWindowFeatures(
        url: URL,
        httpHeaders: [String: String],
        trackIndex: Int?,
        windowStart: Double,
        windowEnd: Double
    ) async throws -> ExternalAudioBandFeatures {
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let demuxer = Demuxer()
            defer { demuxer.close() }

            let profile = DemuxerOpenProfile.playback.skippingAttachments()
            try demuxer.open(
                url: url,
                extraHeaders: httpHeaders,
                profile: profile,
                isLive: false
            )

            let resolvedTrackIndex: Int32 = {
                if let trackIndex {
                    let candidate = Int32(trackIndex)
                    if demuxer.isAudioStream(candidate) {
                        return candidate
                    }
                }
                let best = demuxer.audioStreamIndex
                if best >= 0 { return best }
                return demuxer.firstAudioStreamIndexByType
            }()

            guard resolvedTrackIndex >= 0,
                  let stream = demuxer.stream(at: resolvedTrackIndex) else {
                throw ExternalAudioSynchronizerError.noAudioStream(url)
            }

            let decoder = AudioTapDecoder(channels: .downmix)
            defer { decoder.close() }
            try decoder.open(stream: stream)

            let originSeconds: Double = {
                let st = stream.pointee.start_time
                let tb = stream.pointee.time_base
                if st != Int64.min, st >= 0, tb.num > 0, tb.den > 0 {
                    return Double(st) * Double(tb.num) / Double(tb.den)
                }
                return demuxer.resolvedSourceStartOrigin
            }()

            demuxer.discardAllStreamsExcept([resolvedTrackIndex])

            let clampedStart = max(0, windowStart)
            let clampedEnd = max(clampedStart + 1.0, windowEnd)
            var didSeek = false
            var seekTargetSeconds = originSeconds
            if clampedStart > 0.5 {
                let target = max(0, originSeconds + clampedStart - 0.5)
                didSeek = demuxer.seek(to: target)
                if didSeek { seekTargetSeconds = target }
            }

            let streamTimeBase = stream.pointee.time_base
            var didDetectFlushedSeekClock = false
            var seekClockBiasSeconds = 0.0
            var nextSynthesizedPts: Int64? = nil
            let fallbackPacketDurationPts: Int64 = {
                guard streamTimeBase.num > 0, streamTimeBase.den > 0 else { return 1 }
                let acp = stream.pointee.codecpar.pointee
                let rate = max(1, Int64(acp.sample_rate > 0 ? acp.sample_rate : 48_000))
                let frameSamples = Int64(acp.frame_size > 0 ? acp.frame_size : 1024)
                return max(1, frameSamples * Int64(streamTimeBase.den) / (rate * Int64(streamTimeBase.num)))
            }()

            let sampleRate = AudioTapDefaults.sampleRate
            let totalSamples = Int(((clampedEnd - clampedStart) * sampleRate).rounded(.up))
            guard totalSamples > 0 else {
                throw ExternalAudioSynchronizerError.insufficientAudio("empty window")
            }

            var pcm = [Float](repeating: 0, count: totalSamples)
            var populatedSamples = 0
            let deadline = Date().addingTimeInterval(25.0)
            let maxBytesRead: Int64 = 256 * 1024 * 1024
            let earlyStopSamples = Int(sampleRate * 14.0)
            var bytesRead: Int64 = 0
            var reachedWindowEnd = false

            func ingest(_ chunks: [AudioTapChunk]) {
                for chunk in chunks {
                    guard let channelData = chunk.buffer.floatChannelData?[0],
                          chunk.buffer.frameLength > 0 else { continue }
                    let relStart = (chunk.ptsSeconds + seekClockBiasSeconds) - originSeconds
                    let relEnd = relStart + Double(chunk.buffer.frameLength) / sampleRate
                    if relStart >= clampedEnd + 0.25 {
                        reachedWindowEnd = true
                        continue
                    }
                    if relEnd <= clampedStart { continue }

                    let frameCount = Int(chunk.buffer.frameLength)
                    let dstStart = Int(((relStart - clampedStart) * sampleRate).rounded())
                    for i in 0..<frameCount {
                        let dst = dstStart + i
                        if dst >= 0 && dst < totalSamples {
                            pcm[dst] = channelData[i]
                            populatedSamples += 1
                        }
                    }
                }
            }

            while !reachedWindowEnd, Date() < deadline, bytesRead < maxBytesRead {
                if populatedSamples >= earlyStopSamples && bytesRead >= 128 * 1024 * 1024 {
                    break
                }
                if Task.isCancelled {
                    demuxer.markClosed()
                    throw CancellationError()
                }
                guard let pkt = try demuxer.readPacket(isCurrent: { !Task.isCancelled }) else {
                    break
                }
                bytesRead += Int64(max(0, Int(pkt.pointee.size)))
                let isTarget = pkt.pointee.stream_index == resolvedTrackIndex
                if isTarget {
                    if !didDetectFlushedSeekClock {
                        didDetectFlushedSeekClock = true
                        if didSeek, seekTargetSeconds > originSeconds + 1.0,
                           streamTimeBase.num > 0, streamTimeBase.den > 0 {
                            let rawTs = pkt.pointee.pts != Int64.min ? pkt.pointee.pts : pkt.pointee.dts
                            if rawTs != Int64.min {
                                let rawSec = Double(rawTs) * Double(streamTimeBase.num) / Double(streamTimeBase.den)
                                if rawSec < seekTargetSeconds - 1.5 && rawSec < originSeconds + 0.5 {
                                    seekClockBiasSeconds = seekTargetSeconds - rawSec
                                }
                            }
                        }
                    }
                    if pkt.pointee.pts == Int64.min {
                        if pkt.pointee.dts != Int64.min {
                            pkt.pointee.pts = pkt.pointee.dts
                        } else if didSeek, streamTimeBase.num > 0, streamTimeBase.den > 0 {
                            let synth = nextSynthesizedPts ?? Int64(
                                (seekTargetSeconds * Double(streamTimeBase.den) / Double(streamTimeBase.num)).rounded()
                            )
                            pkt.pointee.pts = synth
                            pkt.pointee.dts = synth
                            nextSynthesizedPts = synth &+ (pkt.pointee.duration > 0 ? pkt.pointee.duration : fallbackPacketDurationPts)
                        }
                    } else {
                        nextSynthesizedPts = nil
                    }
                    ingest(decoder.decode(packet: pkt))
                }
                var p: UnsafeMutablePointer<AVPacket>? = pkt
                av_packet_free(&p)
            }

            ingest(decoder.drain())

            let minimumRequired = Int(sampleRate * 10.0)
            guard populatedSamples >= minimumRequired else {
                throw ExternalAudioSynchronizerError.insufficientAudio(
                    "decoded \(String(format: "%.1fs", Double(populatedSamples) / sampleRate)) of audio"
                )
            }

            return ExternalAudioSyncMatcher.extractFeatures(
                monoPCM: pcm,
                sampleRate: sampleRate,
                startTimeSeconds: clampedStart
            )
        }.value
    }
}
