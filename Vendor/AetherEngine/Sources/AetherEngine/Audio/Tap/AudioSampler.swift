import Foundation
import AVFAudio
import AetherLibavcodec
import AetherLibavformat
import AetherLibavutil

/// Short pieces of a source's sound from anywhere in it, in the audio tap's format (Nuvio host patch).
/// A second demuxer reads them, so playback's own position never moves, and it stands back whenever
/// playback needs the link. Vended by `AetherEngine.makeAudioSampler()`.
public final class AudioSampler: @unchecked Sendable {
    public enum Outcome: Sendable {
        /// The sound in order. Its first buffer is a discontinuity.
        case sound([AudioTapBuffer])
        /// Playback needed the link. Worth asking again.
        case yielded
        /// No sound there, the source can't be read a second time, or the sampler is closed.
        case unavailable
    }

    /// Blocking reads, so not on the cooperative pool.
    private let queue = DispatchQueue(label: "com.aetherengine.audiosampler", qos: .utility)
    private let streamIndex: Int32
    private let openSource: @Sendable (Demuxer) throws -> Void
    private let yieldWhile: @Sendable () -> Bool

    private let lock = NSLock()
    private var closed = false
    private var demuxer: Demuxer?
    /// Queue only.
    private var isOpen = false

    init(streamIndex: Int32, yieldWhile: @escaping @Sendable () -> Bool, openSource: @escaping @Sendable (Demuxer) throws -> Void) {
        self.streamIndex = streamIndex
        self.yieldWhile = yieldWhile
        self.openSource = openSource
    }

    deinit { close() }

    /// About `length` seconds of sound from the keyframe before `seconds` (source time, the axis of
    /// `AetherEngine.sourceTime`), so it can begin up to a GOP earlier. One call at a time.
    public func sample(at seconds: Double, length: Double) async -> Outcome {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: read(at: seconds, length: length)) }
        }
    }

    /// Ends a read that is under way. The sampler can't be used again.
    public func close() {
        lock.lock()
        let demuxer = closed ? nil : self.demuxer
        closed = true
        self.demuxer = nil
        lock.unlock()
        guard let demuxer else { return }
        demuxer.markClosed()
        queue.async { demuxer.close() }
    }

    private var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    private func read(at seconds: Double, length: Double) -> Outcome {
        guard !isClosed, seconds.isFinite, length > 0 else { return .unavailable }
        guard !yieldWhile() else { return .yielded }
        guard let demuxer = openedDemuxer(), let stream = demuxer.stream(at: streamIndex),
              demuxer.seek(to: max(0, seconds)) else { return .unavailable }
        let decoder = AudioTapDecoder()
        guard (try? decoder.open(stream: stream)) != nil else { return .unavailable }
        defer { decoder.close() }

        var sound: [AudioTapBuffer] = []
        var got = 0.0
        while got < length, !isClosed {
            guard !yieldWhile() else { return .yielded }
            guard let packet = (try? demuxer.readPacket()) ?? nil else { break }
            var held: UnsafeMutablePointer<AVPacket>? = packet
            defer { trackedPacketFree(&held) }
            guard packet.pointee.stream_index == streamIndex else { continue }
            for chunk in decoder.decode(packet: packet) {
                sound.append(AudioTapBuffer(buffer: chunk.buffer, sourceTime: chunk.ptsSeconds,
                                            discontinuity: sound.isEmpty, channels: chunk.channels))
                got += Double(chunk.buffer.frameLength) / AudioTapDefaults.sampleRate
            }
        }
        return sound.isEmpty || isClosed ? .unavailable : .sound(sound)
    }

    private func openedDemuxer() -> Demuxer? {
        lock.lock()
        let existing = demuxer, wasClosed = closed
        lock.unlock()
        if wasClosed { return nil }
        if let existing { return isOpen ? existing : nil }
        let new = Demuxer()
        lock.lock()
        demuxer = new
        lock.unlock()
        guard (try? openSource(new)) != nil, let stream = new.stream(at: streamIndex),
              stream.pointee.codecpar?.pointee.codec_type == AVMEDIA_TYPE_AUDIO else { return nil }
        // Video keyframes stay in: Matroska indexes only those, and a seek has nothing else to go by.
        new.discardAllStreamsExcept([streamIndex], pacing: new.videoStreamIndex)
        isOpen = true
        return new
    }
}

extension AetherEngine {
    /// A sampler for the playing source's active audio track. Without a `reader` the engine reads the
    /// loaded source a second time; that is nil when the origin takes one request
    /// (`heldSourceConnection`, `sequentialOrigin`), so for such a source the host hands in a reader of
    /// the same file over a connection of its own. Also nil when nothing is loaded, for live, on the
    /// remote HLS route, for an external audio track, and when a custom source can't be cloned.
    /// Like `makeFrameExtractor()`, it reads only while playback has enough of its own. The caller
    /// closes it, and makes a new one after an audio track switch.
    public func makeAudioSampler(reader: IOReader? = nil) -> AudioSampler? {
        guard !isLive, !loadedOptions.nativeRemoteHLS, loadedOptions.externalAudio == nil,
              let url = loadedURL, let track = activeAudioTrackIndex.map(Int32.init) else { return nil }
        let profile = DemuxerOpenProfile.stillExtraction.asSideReader(label: "audiosample")
            .withDecryption(loadedOptions.decryption)
        let titleID = activeDiscTitleID, state = extractorYieldState
        let mustYield: @Sendable () -> Bool = { state.shouldYieldNow() }
        if let reader = reader ?? (isCustomSource ? customReader?.makeIndependentReader() : nil) {
            let hint = customFormatHint
            return AudioSampler(streamIndex: track, yieldWhile: mustYield) {
                try $0.open(reader: reader, formatHint: hint, profile: profile, selectTitleID: titleID)
            }
        }
        guard !isCustomSource, sourceByteStore?.sideFetchesAllowed != false else { return nil }
        let headers = sessionRequestHeaders
        let sharing = profile.withRequestHeaders(headers).withDiscImageHint(loadedOptions.discImageHint)
            .withSourceByteStore(sourceByteStore)
        return AudioSampler(streamIndex: track, yieldWhile: mustYield) {
            try $0.open(url: url, extraHeaders: headers.current, profile: sharing, selectTitleID: titleID)
        }
    }
}
