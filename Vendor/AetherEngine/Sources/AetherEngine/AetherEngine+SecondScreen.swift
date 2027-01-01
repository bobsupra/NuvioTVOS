import AVFoundation

/// The session's own picture and sound for a second screen on the same network, for example the host's page on a phone.
extension AetherEngine {
    /// A playlist served by the engine's local server on `port`. The path holds the session's token: whoever has it can
    /// watch, so hand it only to a device the user has let in.
    public struct SecondScreen: Sendable, Equatable {
        public let port: UInt16
        public let path: String
    }

    /// Nil on every path that cuts no segments (software, remote HLS, audio only), for a live source, and before a session
    /// exists. Another session has another address. Append `?at=<seconds>` of `secondScreenClock` to start there.
    public var secondScreen: SecondScreen? {
        guard !isLive, let address = nativeVideoSession?.secondScreenAddress else { return nil }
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
    public func makeSecondScreenCopy() -> SecondScreenCopy? {
        guard playbackBackend == .software, !isLive, !isCustomSource, let url = loadedURL, loadedOptions.externalAudio == nil,
              !Self.sideReadersReadStoreOnly(loadedOptions), sourceByteStore?.sideFetchesAllowed != false else { return nil }
        let audio = chosenAudioTrackIndex
        let session = HLSVideoEngine(
            url: url, dvModeAvailable: false, audioSourceStreamIndexOverride: audio.map(Int32.init),
            sourceOpenPolicy: loadedOptions.sourceOpenPolicy, decryption: loadedOptions.decryption,
            probesize: loadedOptions.probesize, maxAnalyzeDuration: loadedOptions.maxAnalyzeDuration,
            discImageHint: loadedOptions.discImageHint, declaredDurationSeconds: loadedOptions.declaredDurationSeconds,
            // The other screen plays from the network at home: a little ahead is enough, and it costs a connection of its own.
            forwardBufferSegments: 4, vodSegmentDuration: loadedOptions.vodSegmentDuration, sessionCacheByteBudget: 96 << 20)
        session.requestHeaders = sessionRequestHeaders
        session.installSourceByteStore(sourceByteStore)
        session.initialStartSeconds = currentTime
        session.secondScreenDrives = true
        return SecondScreenCopy(session: session, generation: loadGeneration, audio: audio)
    }

    /// Whether the copy still shows what plays here. Another title, a rebuilt session or another audio track takes a new one.
    public func plays(_ copy: SecondScreenCopy) -> Bool {
        // Another engine counts its loads from the start again, so the generation alone doesn't tell two titles apart.
        playbackBackend == .software && copy.generation == loadGeneration && copy.session.sourceURL == loadedURL
            && copy.audio == chosenAudioTrackIndex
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
    let session: HLSVideoEngine
    let generation: UInt64
    let audio: Int?
    private enum Phase { case opening, serving(AetherEngine.SecondScreen), failed, stopped }
    private let lock = NSLock()
    private var phase = Phase.opening

    init(session: HLSVideoEngine, generation: UInt64, audio: Int?) {
        self.session = session
        self.generation = generation
        self.audio = audio
        Task.detached(priority: .utility) { [self] in
            var place: AetherEngine.SecondScreen?
            do {
                _ = try session.start()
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
        case .opening: session.cancelPrepare()
        case .serving: session.stop()
        case .failed, .stopped: break
        }
    }
}
