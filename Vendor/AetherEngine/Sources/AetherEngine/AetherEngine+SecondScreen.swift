import AVFoundation
import AetherLibavcodec

/// The session's own picture and sound for a second screen on the same network, for example the host's page on a phone.
extension AetherEngine {
    /// A playlist served by the engine's local server on `port`. The path holds the session's token: whoever has it can
    /// watch, so hand it only to a device the user has let in.
    public struct SecondScreen: Sendable, Equatable {
        public let port: UInt16
        public let path: String
    }

    /// Nil on every path that cuts no segments (software, remote HLS, audio only), and before a session exists. Another
    /// session has another address. Append `?at=<seconds>` of `secondScreenClock` to start there. A live source starts at
    /// its live edge, and `secondScreenClock` is no place of its playlist: each player counts from where it joined.
    public var secondScreen: SecondScreen? {
        guard let address = nativeVideoSession?.secondScreenAddress else { return nil }
        return SecondScreen(port: address.port, path: "/\(address.token)\(HLSLocalServer.secondScreenPrefix)media.m3u8")
    }

    /// Where the player stands on the axis of that playlist, and how fast it runs right now (0 while it is paused or waiting).
    public var secondScreenClock: (seconds: Double, rate: Double)? {
        guard let player = nativeHost?.avPlayer else { return nil }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return nil }
        return (seconds, player.timeControlStatus == .playing ? Double(player.rate) : 0)
    }

    /// What to take from `sourceTime` and the times of `subtitleCues` to get a time of that playlist.
    public var secondScreenSourceShift: Double { displayAxisIsItemAxis ? 0 : playlistShiftSeconds }

    /// `secondScreenSourceShift` on the axis of the copy.
    public func secondScreenSourceShift(in copy: SecondScreenCopy) -> Double { copy.session.planShiftSeconds }

    /// The title for a second screen while this session cuts no segments itself, for example while the upscaler keeps it on
    /// the software path. Nil where it has them (`secondScreen`), and for a source that must not be read twice.
    /// - Parameter aside: another address of the same bytes, which the host lets be read beside the playback. For a source that
    ///   takes one reader; without it there is no copy of such a one.
    public func makeSecondScreenCopy(from aside: (URL) -> URL? = { _ in nil }) -> SecondScreenCopy? {
        guard playbackBackend == .software, !isLive, !isCustomSource, let loaded = loadedURL, loadedOptions.externalAudio == nil else { return nil }
        let other = aside(loaded), url = other ?? loaded
        guard other != nil || (!Self.sideReadersReadStoreOnly(loadedOptions) && sourceByteStore?.sideFetchesAllowed != false) else { return nil }
        let audio = chosenAudioTrackIndex, options = loadedOptions, headers = sessionRequestHeaders, bytes = other == nil ? sourceByteStore : nil, start = currentTime
        return SecondScreenCopy(of: loaded, generation: loadGeneration, audio: audio) { transcode in
            let session = HLSVideoEngine(
                url: url, dvModeAvailable: false, audioSourceStreamIndexOverride: audio.map(Int32.init),
                sourceOpenPolicy: options.sourceOpenPolicy, decryption: options.decryption,
                probesize: options.probesize, maxAnalyzeDuration: options.maxAnalyzeDuration,
                discImageHint: options.discImageHint, declaredDurationSeconds: options.declaredDurationSeconds,
                // The other screen plays from the network at home: a little ahead is enough, and it costs a connection of its own.
                forwardBufferSegments: 4, vodSegmentDuration: options.vodSegmentDuration, sessionCacheByteBudget: 96 << 20, videoTranscode: transcode)
            session.requestHeaders = headers
            session.installSourceByteStore(bytes)
            session.initialStartSeconds = start
            session.secondScreenDrives = true
            return session
        }
    }

    /// A title of its own for a second screen, with nothing of what plays here in common. That screen drives it: it reads
    /// only where that one plays. Whoever asked for it stops it.
    /// - Parameter audioTrack: the `TrackInfo.id` of the sound, nil for the one the source prefers.
    public nonisolated static func openForSecondScreen(url: URL, headers: [String: String] = [:], startSeconds: Double = 0,
                                                       audioTrack: Int? = nil, audioLanguages: [String] = []) -> SecondScreenCopy {
        SecondScreenCopy(generation: 0, audio: audioTrack, readsText: true) { transcode in
            let session = HLSVideoEngine(
                url: url, dvModeAvailable: false, audioSourceStreamIndexOverride: audioTrack.map(Int32.init),
                forwardBufferSegments: 4, sessionCacheByteBudget: 96 << 20, videoTranscode: transcode)
            session.requestHeaders = RequestHeaderStore(headers)
            session.initialStartSeconds = startSeconds
            session.secondScreenDrives = true
            session.secondScreenLanguages = audioLanguages
            session.preserveASSMarkupForSubtitleTap = true
            return session
        }
    }

    /// A live source of its own for a second screen, for example another channel. Nothing else reads it, so it takes a
    /// connection to the origin of its own. Whoever asked for it stops it.
    /// - Parameter audioTrack: the `TrackInfo.id` of the sound, nil for the one the source prefers.
    public nonisolated static func openLiveForSecondScreen(url: URL, headers: [String: String] = [:], audioTrack: Int? = nil,
                                                           audioLanguages: [String] = []) -> SecondScreenCopy {
        SecondScreenCopy(liveURL: url, headers: headers, audioTrack: audioTrack, audioLanguages: audioLanguages)
    }

    /// The lines of a subtitle file, for a second screen that draws them itself.
    /// - Returns: with `isStyled` when they are lines of an ASS script, with its marks.
    public nonisolated static func subtitleCues(in url: URL, headers: [String: String] = [:]) async throws -> (cues: [SubtitleCue], isStyled: Bool) {
        let made = try await SubtitleDecoder.decodeFile(url: url, httpHeaders: headers, preserveASSMarkup: true)
        return (made.cues, made.assHeader != nil)
    }

    /// Short pieces of the sound of a source that this engine doesn't play, over a connection of their own.
    /// - Parameter audioTrack: the `TrackInfo.id` of the sound.
    public nonisolated static func makeAudioSampler(url: URL, headers: [String: String] = [:], audioTrack: Int) -> AudioSampler {
        AudioSampler(streamIndex: Int32(audioTrack), yieldWhile: { false }) {
            try $0.open(url: url, extraHeaders: headers, profile: DemuxerOpenProfile.stillExtraction.asSideReader(label: "audiosample"))
        }
    }

    /// Whether the copy still shows what plays here. Another title, a rebuilt session or another audio track takes a new one.
    public func plays(_ copy: SecondScreenCopy) -> Bool {
        // Another engine counts its loads from the start again, so the generation alone doesn't tell two titles apart.
        playbackBackend == .software && copy.generation == loadGeneration && copy.source == loadedURL && copy.audio == chosenAudioTrackIndex
    }

    /// `secondScreenClock` on the axis of the copy.
    public func secondScreenClock(in copy: SecondScreenCopy) -> (seconds: Double, rate: Double)? {
        guard plays(copy), let clock = softwareHost?.clockNow, clock.seconds.isFinite else { return nil }
        copy.playerIsAt(clock.seconds, rate: clock.rate)
        return (max(0, clock.seconds - copy.session.planShiftSeconds), clock.rate)
    }
}

/// A session beside the playback that cuts the source as it is, for a second screen. That screen drives it, so it reads
/// only where that one plays, out of the bytes the playback still holds or over a connection of its own. Whoever made it
/// stops it.
public final class SecondScreenCopy: @unchecked Sendable {
    private var held_: HLSVideoEngine
    var session: HLSVideoEngine { lock.withLock { held_ } }
    /// What it was made of. The count alone starts again with every player.
    private(set) var source: URL?
    let generation: UInt64
    let audio: Int?
    /// No end, and no way back further than what is still held.
    public let isLive: Bool
    private var again: (@Sendable (VideoTranscodeCodec?) -> HLSVideoEngine)?
    /// Closed when it is stopped while it still opens.
    private var opening: Demuxer?
    private enum Phase { case opening, serving(AetherEngine.SecondScreen), failed, stopped }
    private let lock = NSLock()
    private var phase = Phase.opening

    /// What the source holds, known once it is ready.
    public struct Contents: Sendable {
        public let durationSeconds: Double
        public let audioTracks: [TrackInfo]
        /// The one that is in the copy.
        public let audioTrack: Int?
        public let subtitleTracks: [TrackInfo]
        /// By the time of the source.
        public let chapters: [ChapterInfo]
        public let sizeBytes: Int64?
    }
    private var held: Contents?
    public var contents: Contents? { lock.withLock { held } }

    /// - Parameter readsText: whether the subtitles of the source are collected on the way (`subtitleCues`).
    /// - Parameter make: the session, as the source is or converted to a codec that browsers play.
    init(of source: URL? = nil, generation: UInt64, audio: Int?, readsText: Bool = false, make: @escaping @Sendable (VideoTranscodeCodec?) -> HLSVideoEngine) {
        held_ = make(nil)
        isLive = false
        self.source = source
        self.generation = generation
        self.audio = audio
        again = make
        let session = held_
        open(readsText: readsText) { session }
    }

    init(liveURL url: URL, headers: [String: String], audioTrack: Int?, audioLanguages: [String]) {
        held_ = HLSVideoEngine(url: url, isLiveSession: true, liveJoinProfile: .fastZap)
        isLive = true
        generation = 0
        audio = audioTrack
        open(readsText: true) { [self] in
            let session = try openLive(url, headers, audioTrack.map(Int32.init))
            session.secondScreenDrives = true
            session.secondScreenLanguages = audioLanguages
            session.preserveASSMarkupForSubtitleTap = true
            return session
        }
    }

    /// One endless stream, or a playlist, which goes through the reader that joins it at its live edge. An address
    /// doesn't always say which of them it is, the first bytes do.
    private func openLive(_ url: URL, _ headers: [String: String], _ audio: Int32?) throws -> HLSVideoEngine {
        func opened(_ open: (Demuxer) throws -> Void) throws -> Demuxer {
            let source = Demuxer()
            guard lock.withLock({ () -> Bool in if case .stopped = phase { return false }; opening = source; return true }) else { throw CancellationError() }
            defer { lock.withLock { opening = nil } }
            do { try open(source) } catch { source.close(); throw error }
            return source
        }
        if !RemoteHLSMediaSelection.isKnownLivePlaylist(url) {
            do {
                let source = try opened { try $0.open(url: url, extraHeaders: headers, profile: .livePlayback, isLive: true) }
                let session = HLSVideoEngine(url: url, dvModeAvailable: false, audioSourceStreamIndexOverride: audio, isLiveSession: true, liveJoinProfile: .fastZap,
                                             preopenedDemuxer: source, videoTranscode: Self.conversion(of: source))
                session.requestHeaders = RequestHeaderStore(headers)
                return session
            } catch {
                guard RemoteHLSMediaSelection.shouldRouteLiveOntoIngest(failure: error, isCustomSource: false) else { throw error }
                RemoteHLSMediaSelection.noteLivePlaylist(url)
            }
        }
        let reader = HLSLiveIngestReader.engineIngest(playlistURL: url, httpHeaders: headers, diagnosticContext: nil, allowsNativeFallback: false)
        let source = try opened { try $0.open(reader: reader, formatHint: "mpegts", profile: .livePlayback, isLive: true) }
        let session = HLSVideoEngine(
            url: url, dvModeAvailable: false, audioSourceStreamIndexOverride: audio, isLiveSession: true, liveJoinProfile: .fastZap,
            liveCadenceObservation: { [weak reader] in reader?.observedLiveCadenceSeconds },
            liveClosedCadenceObservation: { [weak reader] in reader?.closedLiveCadenceSeconds },
            liveUpstreamSegmentDurationObservation: { [weak reader] in reader?.upstreamSegmentDurationSeconds },
            liveJoinBacklogObservation: { [weak reader] in reader?.joinBacklogSeconds },
            liveJoinSpentObservation: { [weak reader] in reader?.joinIsSpent },
            upstreamSelfReportedTargetDuration: reader.upstreamTargetDuration,
            preopenedDemuxer: source, sourceReopenableByURL: false,
            customSourceReopenFactory: { reader.makeFreshMainReader().map { (reader: $0 as IOReader, formatHint: "mpegts") } },
            companionAudioReader: reader.companionAudioReader, liveSourceAnnouncesDiscontinuities: true, videoTranscode: Self.conversion(of: source))
        session.requestHeaders = RequestHeaderStore(headers)
        return session
    }

    private static func conversion(of source: Demuxer) -> VideoTranscodeCodec? {
        guard let codec = source.stream(at: source.videoStreamIndex)?.pointee.codecpar.pointee.codec_id else { return nil }
        return codec == AV_CODEC_ID_H264 || codec == AV_CODEC_ID_HEVC ? nil : .hevc
    }

    private func open(readsText: Bool, _ make: @escaping @Sendable () throws -> HLSVideoEngine) {
        Task.detached(priority: .utility) { [self] in
            var place: AetherEngine.SecondScreen?, session = session
            do {
                session = try make()
                let made = session
                lock.withLock { held_ = made }
                do { _ = try session.start() } catch HLSVideoEngine.HLSVideoEngineError.unsupportedCodec(let codec) {
                    guard let again else { throw HLSVideoEngine.HLSVideoEngineError.unsupportedCodec(rawCodecID: codec) }
                    session.stop()
                    session = try converted(by: again)
                }
                if readsText, let source = session.demuxer {
                    session.attachAllNativeSubtitleStores()
                    let contents = Contents(durationSeconds: source.duration, audioTracks: source.audioTrackInfos(), audioTrack: session.secondScreenAudioTrack,
                                            subtitleTracks: source.subtitleTrackInfos(),
                                            chapters: Demuxer.chapterInfos(from: source.containerChapterSource()?.chapters ?? [], containerDuration: source.duration),
                                            sizeBytes: source.statedByteSize)
                    lock.withLock { held = contents }
                }
                place = session.secondScreenAddress.map { .init(port: $0.port, path: "/\($0.token)\(HLSLocalServer.secondScreenPrefix)media.m3u8") }
            } catch {
                EngineLog.emit("[SecondScreen] no copy: \(EngineLog.redacted("\(error)"))", category: .session)
            }
            let ends = lock.withLock {
                if case .stopped = phase { return true }
                phase = place.map(Phase.serving) ?? .failed
                return place == nil
            }
            if ends { session.stop() }
        }
    }

    /// What browsers don't play (MPEG-2, VC-1, MPEG-4, AV1, VP9) is decoded here and encoded by the hardware.
    private func converted(by make: (VideoTranscodeCodec?) -> HLSVideoEngine) throws -> HLSVideoEngine {
        var reason: Error = CancellationError()
        for codec in [VideoTranscodeCodec.hevc, .h264] {
            let session = make(codec)
            guard lock.withLock({ () -> Bool in if case .stopped = phase { return false }; held_ = session; return true }) else { break }
            do {
                _ = try session.start()
                return session
            } catch {
                session.stop()
                reason = error
            }
        }
        throw reason
    }

    /// The lines of one of its own subtitle tracks, as far as the source was read, by the time of the source.
    public func subtitleCues(track: Int) -> [SubtitleCue] {
        guard let place = session.nativeSubtitleSourceStreamIndicesForSession.firstIndex(where: { $0 == Int32(track) }),
              session.nativeSubtitleCueStoresForSession.indices.contains(place) else { return [] }
        return session.nativeSubtitleCueStoresForSession[place].snapshotCues()
    }

    private var pictures: [Int: SecondScreenPictures] = [:]

    /// The same of a track whose lines are pictures (PGS, DVB, VobSub): those around `seconds`. They are decoded aside, so
    /// the first ones come with the next call.
    public func pictureCues(track: Int, around seconds: Double) -> [SubtitleCue] {
        let decoded = lock.withLock {
            let one = pictures[track] ?? SecondScreenPictures()
            pictures[track] = one
            return one
        }
        return decoded.cues(of: Int32(track), around: seconds, in: session)
    }

    /// Whether the lines of a track are pictures.
    public static func arePictures(_ track: TrackInfo) -> Bool { AetherEngine.isBitmapSubtitleCodec(track.codec) }

    /// What to take from the time of the source to get a time of the playlist.
    public var sourceShiftSeconds: Double { session.planShiftSeconds }

    /// Where the screen that drives it is by now.
    @MainActor
    public func screenIsAt(_ seconds: Double, rate: Double) { playerIsAt(seconds, rate: rate) }

    /// A seek of the player is one of the copy too. Nothing else tells its session, which would take the new place for a
    /// producer that keeps failing and hold the next restart back for up to 40 s.
    @MainActor
    func playerIsAt(_ seconds: Double, rate: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        if let last, Self.isSeek(from: last, to: seconds, at: now) { session.releaseSupersededAuthoritativeRestart() }
        last = (seconds, rate, now)
    }

    @MainActor private var last: (seconds: Double, rate: Double, at: TimeInterval)?

    static func isSeek(from last: (seconds: Double, rate: Double, at: TimeInterval), to seconds: Double, at now: TimeInterval) -> Bool {
        // Paused or waiting in between, it stands anywhere from the old place to where it would have played to.
        let furthest = last.seconds + (now - last.at) * max(last.rate, 1)
        return seconds < last.seconds - 1 || seconds > furthest + 1
    }

    /// Nil until it is ready.
    public var secondScreen: AetherEngine.SecondScreen? {
        lock.withLock { if case .serving(let place) = phase { place } else { nil } }
    }

    /// The source can't be cut, or couldn't be opened a second time.
    public var hasFailed: Bool { lock.withLock { if case .failed = phase { true } else { false } } }

    public func stop() {
        let was = lock.withLock { () -> Phase in
            defer { phase = .stopped }
            return phase
        }
        switch was {
        case .opening:
            lock.withLock { opening }?.markClosed()
            session.cancelPrepare()
        case .serving: session.stop()
        case .failed, .stopped: break
        }
    }
}

/// Decodes the pictures of one subtitle track along the way of a second screen, from the packets its session has read.
final class SecondScreenPictures: @unchecked Sendable {
    /// A picture is told by what came before it, so it starts a while earlier; and no more are kept than are soon shown.
    private static let before = 40.0, ahead = 25.0, kept = 45.0
    private let lock = NSLock(), queue = DispatchQueue(label: "aether.secondscreen.pictures", qos: .utility)
    private var track: Int32?, begun = 0.0, done = 0.0, run = 0, isBusy = false
    private var all: [SubtitleCue] = []
    /// Only on the queue.
    private var decoder: EmbeddedSubtitleDecoder?, decoderOf = -1

    func cues(of wanted: Int32, around seconds: Double, in session: HLSVideoEngine) -> [SubtitleCue] {
        lock.withLock {
            if track != wanted || seconds < begun + Self.before / 2 && begun > 0 || seconds > done + Self.before {
                run += 1
                (track, begun, all) = (wanted, max(0, seconds - Self.before), [])
                done = begun
            }
            if !isBusy, done < seconds + Self.ahead {
                isBusy = true
                let (from, now) = (done, run)
                queue.async { [self] in read(wanted, from: from, through: seconds + Self.ahead, run: now, in: session) }
            }
            return all
        }
    }

    private func read(_ track: Int32, from: Double, through: Double, run now: Int, in session: HLSVideoEngine) {
        if decoderOf != now { (decoder, decoderOf) = (session.makeOverlayDecoder(streamIndex: track), now) }
        var made: [SubtitleCue] = [], ends: [Double] = [], last = from
        if let decoder {
            for packet in session.subtitlePacketStore.entries(streamIndex: track, from: from.nextUp, through: through) {
                last = packet.ptsSeconds
                guard let event = AetherEngine.decodeStoredSubtitlePacket(packet, with: decoder) else { continue }
                if let end = event.pgsTrimAt { ends.append(end); made = made.map { Self.closed($0, at: end) } }
                made += event.cues.filter { if case .image = $0.body { true } else { false } }
            }
        }
        lock.withLock {
            isBusy = false
            guard run == now else { return }
            done = last
            all = ends.reduce(all) { cues, end in cues.map { Self.closed($0, at: end) } }.filter { $0.endTime > last - Self.kept - Self.ahead } + made
        }
    }

    /// The next picture, or none, takes the one before it away.
    static func closed(_ cue: SubtitleCue, at end: Double) -> SubtitleCue {
        guard cue.startTime < end, cue.endTime > end else { return cue }
        return SubtitleCue(id: cue.id, startTime: cue.startTime, endTime: end, body: cue.body, placement: cue.placement)
    }
}
