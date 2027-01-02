import AetherEngine
import Foundation

/// One episode being listened to for its opening or its ending.
@MainActor
final class OpeningSoundRun {
    enum Part: CaseIterable { case opening, ending }

    let show: String
    let season: Int
    /// The player's time less the sound's.
    var shift: Double
    let engine: PlayerEngineKind
    var listener: OpeningListener?
    var unsubscribe: (() -> Void)?
    var consumer: Task<Void, Never>?
    /// Gets the anime's openings while the listening already goes on.
    var themes: Task<Void, Never>?
    /// The same for how the episode's recap sounds.
    var recaps: Task<Void, Never>?
    var isFinished = false
    /// Found, or nothing to compare with: not even going back starts it again.
    var isDone = false
    /// Two episodes told the opening, and so did somebody else.
    var isAgreed = false
    /// Only two episodes told it so far, or another season whose opening may be longer.
    var isOpen = false
    /// Another season told all of it, and this one may play more: nobody else gets it yet.
    var isInherited = false
    /// How far another season's opening was heard, in seconds of the sound, once nobody listens.
    var heardEnd: Double?
    /// Matched a fallback theme from another episode range of the same anime.
    var isFallbackTheme = false
    /// An ending that is compared with the season's other episodes and teaches them, because nobody has its song ready made.
    var isOfShow = false
    /// What the last finding stands on.
    var basis: OpeningMatcher.Basis?
    /// Found in samples taken ahead, before it was listened to.
    var ahead: (heard: HeardEpisode, basis: OpeningMatcher.Basis)?
    /// Where the opening ends. It is heard until then: its end may be elsewhere than in the other
    /// episodes, and one that only two of them told may be proven by this one.
    var end: Double?

    init(show: String, season: Int, shift: Double, engine: PlayerEngineKind) {
        self.show = show
        self.season = season
        self.shift = shift
        self.engine = engine
    }
}

/// The audio track `OpeningSound` is currently sampling/listening against.
enum OpeningSoundAudioTrack: Equatable {
    case internalTrack(Int)
    case external
}

/// An anime film counts as the only episode of its MyAnimeList entry.
struct OpeningFilm: Sendable {
    static let numbers = (season: 1, episode: 1)

    let malID: Int
    /// What there are songs for. Nothing can be learned from a film, so the rest isn't listened to.
    let parts: Set<OpeningSoundRun.Part>
}

/// Recognizes openings and endings by their sound (Settings, Playback, Skip segments).
extension PlayerViewModel {
    /// The last episode being written: the next one waits for it, to be compared with it.
    private static var openingSoundSave: Task<Void, Never>?
    private static var openingFileSave: Task<Void, Never>?
    /// The file whose beginning was kept last.
    private static var openingSoundFile: String?

    /// Called with every sample of the playback clock.
    func openingSoundTick() {
        // During a seek one clock is at its target already and the other isn't.
        guard let sound = playingSound, sound.time > 0, !sound.isLoading else { return }
        let sourceTime = sound.time
        // A file that doesn't begin at zero has two times for the same place. Not `time`: it stands
        // still while a menu is open.
        let difference = sound.position - sourceTime
        let shift = abs(difference) < 0.5 ? 0 : difference
        openingSoundFileSize = playingFileSize
        openingSoundFileName = effectiveFilename
        if let activeTrack = currentOpeningSoundAudioTrack {
            if let previousTrack = openingSoundAudioTrack, previousTrack != activeTrack {
                openingSoundAudioTrack = activeTrack
                restartOpeningSoundForAudioTrackChange()
            } else if openingSoundAudioTrack == nil {
                openingSoundAudioTrack = activeTrack
            }
        }
        lookUpFilm()
        lookUpSharedOpening()
        lookAhead(shift: shift)

        for part in OpeningSoundRun.Part.allCases {
            let isWanted = wantsSound(of: part, at: sourceTime, shift: shift)
            if let run = openingSoundRuns[part] {
                run.shift = shift
                if run.engine != activeEngineKind, !run.isFinished {
                    // The other engine took over, and what was heard goes on with its sound.
                    finishOpeningSound(part)
                    openingSoundRuns[part] = nil
                } else if let end = run.end, sourceTime + shift > end - 1 {
                    run.isDone = true
                    finishOpeningSound(part)
                } else if !isWanted {
                    finishOpeningSound(part)
                    // Played again from before that place, it is listened to again.
                    if !run.isDone { openingSoundRuns[part] = nil }
                }
            } else if isWanted, sound.isHearable, let (meta, numbers) = episodeWithOpening {
                startOpeningSound(part, show: meta.id, season: numbers.season, episode: numbers.episode, shift: shift)
            }
        }
    }

    /// Where the playing engine is, in seconds of the sound and of the player. MPV counts both the same.
    private var playingSound: (time: Double, position: Double, isLoading: Bool, isHearable: Bool)? {
        switch activeEngineKind {
        case .aether:
            aetherController.map { ($0.sourceTimeSeconds, Double($0.positionMs) / 1000, $0.isPlayerLoading, !$0.playsRemoteHLS) }
        case .mpv:
            { ($0.playedUntil, $0.playedUntil, $0.isPlayerLoading, $0.sound != nil && !$0.playsHLS) }(sessionCoordinator.mpvController)
        }
    }

    /// The file's own size. An add-on may tell the size of the whole pack for each of its episodes.
    var playingFileSize: Int64? {
        let own = activeEngineKind == .mpv ? sessionCoordinator.mpvController.fileSize : aetherController?.engine.sourceByteSize
        return own ?? OpeningSound.fileSize(told: activeVideoSize, duration: time.duration)
    }

    /// Before the file is loaded: whether somebody will listen to it. A film's songs aren't known yet.
    var willHearOpenings: Bool {
        openEpisode != nil || (!isStandalonePlaybackSession && !isLiveStream && activeMeta?.isMovie == true && mayPlayAnime
            && OpeningSound.isEnabled(in: ProfileSettings.current))
    }

    private var currentOpeningSoundAudioTrack: OpeningSoundAudioTrack? {
        guard let engine = aetherController?.engine else { return nil }
        if engine.currentExternalAudio != nil { return .external }
        return engine.activeAudioTrackIndex.map(OpeningSoundAudioTrack.internalTrack)
    }

    /// Restarts sound look-ahead and any unfinished live listeners after an audio track switch
    /// so `AudioSampler` and `OpeningListener` read the newly selected track instead of the old one.
    func restartOpeningSoundForAudioTrackChange() {
        openingSampleTask?.cancel()
        openingSampleTask = nil
        for part in OpeningSoundRun.Part.allCases {
            // Keep parts that already have a confirmed opening/ending: the video's timestamps don't move.
            guard known(part).allSatisfy(OpeningSound.isDoubtful) else { continue }
            if let run = openingSoundRuns[part], !run.isFinished { stopListening(run) }
            openingSoundRuns[part] = nil
            openingSoundListeners[part] = nil
        }
    }

    /// Without keeping anything from it.
    private func stopListening(_ run: OpeningSoundRun) {
        run.isFinished = true
        run.consumer?.cancel()
        run.themes?.cancel()
        run.recaps?.cancel()
        run.unsubscribe?()
        run.unsubscribe = nil
        run.listener = nil
    }

    /// The episode being played, when openings are to be recognized in it.
    private var episodeWithOpening: (meta: NuvioMeta, numbers: (season: Int, episode: Int))? {
        status == .playing ? openEpisode : nil
    }

    var hasEpisodeWithOpening: Bool { openEpisode != nil }

    /// The same, playing or not.
    private var openEpisode: (meta: NuvioMeta, numbers: (season: Int, episode: Int))? {
        guard !didShutdown, !isStandalonePlaybackSession, !isLiveStream, let meta = activeMeta, let numbers = openingNumbers,
              OpeningSound.isEnabled(in: ProfileSettings.current) else { return nil }
        return (meta, numbers)
    }

    private var openingNumbers: (season: Int, episode: Int)? {
        guard activeMeta?.isSeries == true else { return openingFilm.map { _ in OpeningFilm.numbers } }
        return activeEpisodeNumbers.flatMap { $0.season > 0 ? $0 : nil }
    }

    /// Whether the film being played is an anime's, and which of its songs are known.
    private func lookUpFilm() {
        guard openingFilmTask == nil, status == .playing, !didShutdown, !isStandalonePlaybackSession, !isLiveStream,
              let meta = activeMeta, meta.isMovie, activeEpisodeNumbers == nil, mayPlayAnime,
              OpeningSound.isEnabled(in: ProfileSettings.current) else { return }
        openingFilmTask = Task(priority: .utility) { [weak self] in
            guard let malID = await Self.malID(ofFilm: meta), !Task.isCancelled else { return }
            let ids = ["mal:\(malID):\(OpeningFilm.numbers.episode)"]
            var parts: Set<OpeningSoundRun.Part> = []
            if await !Self.themes(.opening, for: ids).isEmpty { parts.insert(.opening) }
            if await !Self.themes(.ending, for: ids).isEmpty { parts.insert(.ending) }
            guard !parts.isEmpty, !Task.isCancelled else { return }
            self?.openingFilm = OpeningFilm(malID: malID, parts: parts)
        }
    }

    private func mayHear(_ part: OpeningSoundRun.Part) -> Bool {
        openingFilm?.parts.contains(part) ?? (part == .opening || activeMeta?.isSeries == true)
    }

    private func wantsSound(of part: OpeningSoundRun.Part, at sourceTime: Double, shift: Double) -> Bool {
        guard mayHear(part) else { return false }
        switch part {
        case .opening:
            // Past an opening somebody marked, or too far into the episode, there is nothing to listen for.
            return sourceTime < OpeningSound.listenSeconds
                && OpeningSound.listensForOpening(at: sourceTime + shift, segments: skipSegments)
        case .ending:
            let position = sourceTime + shift
            guard let stretch = OpeningSound.endingStretch(ofDuration: time.duration), stretch.contains(position) else { return false }
            guard OpeningSound.hasMarkedEnding(in: skipSegments) else { return true }
            // Known already, it is only listened to for the season's next episodes. The sound comes well ahead of the picture.
            guard activeMeta?.isSeries == true, let ending = OpeningSound.measuredEnding(in: skipSegments, duration: time.duration) else { return false }
            return position > ending.start - OpeningListener.lead - OpeningMatcher.lateStart && position < ending.end
        }
    }

    /// Whether the sound can tell another place for what was refused.
    func canHear(_ kind: PlaybackChapters.Kind) -> Bool {
        guard let sound = playingSound, sound.isHearable else { return false }
        return kind == .opening ? mayHear(.opening) && sound.time < OpeningSound.listenSeconds : mayHear(.ending) && mayPlayAnime
    }

    var mayPlayAnime: Bool { activeMeta.map(OpeningSound.mayBeAnime) ?? false }

    /// The ids AnimeThemes' number for the playing episode is looked up by.
    func animeEpisodeIDs(season: Int, episode: Int) -> [String] {
        if let openingFilm { return ["mal:\(openingFilm.malID):\(episode)"] }
        guard mayPlayAnime else { return [] }
        return [currentEpisodeVideo?.id, activeMeta?.imdbId.map { "\($0):\(season):\(episode)" }].compactMap { $0 }
    }

    private nonisolated static func themes(_ kind: AnimeTheme.Kind, for ids: [String]) async -> [HeardEpisode] {
        guard let target = await malTarget(for: ids) else { return [] }
        return await AnimeThemes.shared.references(malID: target.malID, episode: target.episode, kind: kind)
    }

    private nonisolated static func malTarget(for ids: [String]) async -> MALEpisodeRatings.Target? {
        guard !ids.isEmpty else { return nil }
        // An AniList, Kitsu or AniDB title: the database has their numbers.
        for id in ids {
            if let target = await OpeningDatabase.shared.malEpisode(of: id) { return target }
        }
        // MyAnimeList's own needs nothing. The rest needs the tables, and with every anime feature
        // off nothing else loads them.
        if !ids.contains(where: { AnimeSource.malID(from: $0) != nil }) { await AniListOfflineMaps.shared.prepareForPlugins() }
        for id in ids {
            if let target = await MALEpisodeRatings.target(forEpisodeID: id) { return target }
        }
        return nil
    }

    private nonisolated static func malID(ofFilm meta: NuvioMeta) async -> Int? {
        if let target = await malTarget(for: ["\(meta.id):\(OpeningFilm.numbers.episode)"]) { return target.malID }
        guard let aniListID = await AniListOfflineMaps.shared.film(imdb: imdbID(of: meta), tmdbMovie: meta.tmdbId) else { return nil }
        return await MALEpisodeRatings.malID(aniListID: aniListID)
    }

    /// The episode in the database: by the anime's ids, else the show's own IMDb id.
    nonisolated static func databaseEpisode(anime ids: [String], imdbID: String?, season: Int, episode: Int) async -> OpeningEpisode? {
        if let target = await malTarget(for: ids) { return OpeningEpisode(malID: target.malID, episode: target.episode) }
        return imdbID.flatMap { OpeningEpisode(imdbID: $0, season: season, episode: episode) }
    }

    /// A film in the database is the only episode of its only season.
    nonisolated static func databaseFilm(_ meta: NuvioMeta, mayBeAnime: Bool) async -> OpeningEpisode? {
        if mayBeAnime, let malID = await malID(ofFilm: meta) { return OpeningEpisode(malID: malID, episode: OpeningFilm.numbers.episode) }
        return imdbID(of: meta).flatMap { OpeningEpisode(imdbID: $0, season: OpeningFilm.numbers.season, episode: OpeningFilm.numbers.episode) }
    }

    nonisolated static func imdbID(of meta: NuvioMeta) -> String? {
        meta.imdbId ?? (meta.id.hasPrefix("tt") ? meta.id : nil)
    }

    /// This very file may have been played here before, or somebody may have shared its times: the
    /// same size and length. Then the button is right without listening.
    private func lookUpSharedOpening() {
        guard sharedOpeningTask == nil, let (meta, numbers) = episodeWithOpening, time.duration >= 60 else { return }
        let duration = time.duration, size = playingFileSize, tracks = fileTracks, name = SharedOpenings.nameHash(effectiveFilename)
        // The size can come a moment later; without it the tracks have to do.
        guard (size ?? 0) > 0 || (tracks != nil && time.current >= 10) else { return }
        let ids = animeEpisodeIDs(season: numbers.season, episode: numbers.episode), imdbID = Self.imdbID(of: meta)
        sharedOpeningTask = Task(priority: .utility) { [weak self] in
            let own = await OpeningDatabase.shared.own(meta.id).file(
                season: numbers.season, episode: numbers.episode, size: size, duration: duration, tracks: tracks, name: name
            )
            guard !Task.isCancelled else { return }
            self?.takeRefused(own)
            self?.showMeasured(opening: own?.opening, ending: own?.ending, by: OpeningSound.keptProvider, duration: duration)
            guard let episode = await Self.databaseEpisode(anime: ids, imdbID: imdbID, season: numbers.season, episode: numbers.episode) else { return }
            // Only an anime's ending is looked for.
            let isWhole = { @Sendable (file: SharedOpenings.File?) in
                (own?.opening ?? file?.opening) != nil && (episode.malID == nil || (own?.ending ?? file?.ending) != nil)
            }
            let ofThisFile = { @Sendable (shared: SharedOpenings) in
                shared.file(season: episode.season, episode: episode.episode, size: size, duration: duration, tracks: tracks, name: name)
            }
            var isKnown = own?.opening != nil && own?.ending != nil
            for kind in SharedOpenings.Kind.allCases {
                let isEnough = isKnown
                let shared = await OpeningDatabase.shared.shared(episode.show, by: kind) { isEnough || isWhole(ofThisFile($0)) }
                guard !Task.isCancelled else { return }
                guard let file = shared.flatMap(ofThisFile) else { continue }
                self?.showRecap(OpeningSound.toldRecap(file.recap, duration: duration, by: kind.provider))
                if isKnown { continue }
                self?.showMeasured(
                    opening: own?.opening == nil ? file.opening : nil, ending: own?.ending == nil ? file.ending : nil,
                    by: kind.provider, duration: duration
                )
                isKnown = isWhole(file)
            }
        }
    }

    /// The viewer's own that was taken back stays in the database for a while, with its sound. It must not come back from there.
    private func showRecap(_ recap: SkipInterval?) {
        guard let recap, !takenBackMarks.contains(where: { $0.isRecap && OpeningSound.hasSameTimes($0, recap) }) else { return }
        showFoundBySound(recap)
    }

    // MARK: Ahead

    /// The songs that are known already are looked for in samples of the whole episode, so the times are
    /// there minutes before they play: by the seek previews' rule only while paused, during playback too
    /// with the option in Settings. What isn't found is listened for as it is loaded.
    private func lookAhead(shift: Double) {
        guard openingSampleTask == nil, let shared = sharedOpeningTask, let (meta, (season, episode)) = episodeWithOpening,
              activeEngineKind == .aether else { return }
        let ids = animeEpisodeIDs(season: season, episode: episode), imdbID = Self.imdbID(of: meta), stored = Self.openingSoundSave
        let otherSeasons = OpeningSound.otherSeasons(than: season, in: meta.videos?.map(\.season) ?? [])
        openingSampleTask = Task(priority: .utility) { [weak self] in
            // The file's own times need no samples.
            await shared.value
            await stored?.value
            var sampler: OpeningSampler?
            defer { sampler?.close() }
            for part in OpeningSoundRun.Part.allCases {
                guard !Task.isCancelled, self?.wantsSamples(of: part) == true else { continue }
                let songs = await Self.knownSongs(part, show: meta.id, season: season, episode: episode, ids: ids, imdbID: imdbID)
                let unsure = part == .opening
                    ? await Self.unsureSongs(show: meta.id, season: season, episode: episode)
                    : []
                if part == .opening, !songs.isEmpty || !unsure.isEmpty { self?.hasOpeningToCompare = true }
                var found: (heard: HeardEpisode, basis: OpeningMatcher.Basis, isFallback: Bool)?
                if !songs.isEmpty {
                    guard !Task.isCancelled, self?.wantsSamples(of: part) == true else { continue }
                    if sampler == nil {
                        sampler = await self?.aetherController?.makeOpeningSampler { [weak self] in (self?.clock.buffered ?? 0) - shift }
                    }
                    // This can go on for most of the episode, so it mustn't hold the player: in Picture in
                    // Picture nothing else would end it.
                    guard let reader = sampler, !Task.isCancelled, let duration = self?.time.duration,
                          let places = self?.samplePlaces(part, songs: songs + unsure), let refused = self?.refusedPlaces(part, shift: shift) else { return }
                    found = await OpeningSamples.find(
                        songs, unsure: unsure, in: episode, at: places, refused: refused,
                        wants: { [weak self] place in
                            self.map { $0.wantsSamples(of: part) && place > $0.time.current - OpeningSamples.keyframeDistance } ?? false
                        },
                        sample: { await reader.sample(at: $0 - shift) },
                        isRight: { part == .opening || OpeningSound.ending(start: $0.start + shift, end: $0.end + shift, duration: duration) != nil }
                    )
                } else if !unsure.isEmpty, !Task.isCancelled, self?.wantsSamples(of: part) == true {
                    if sampler == nil {
                        sampler = await self?.aetherController?.makeOpeningSampler { [weak self] in (self?.clock.buffered ?? 0) - shift }
                    }
                    guard let reader = sampler, !Task.isCancelled, let duration = self?.time.duration,
                          let places = self?.samplePlaces(part, songs: unsure), let refused = self?.refusedPlaces(part, shift: shift) else { return }
                    found = await OpeningSamples.findUnsure(
                        unsure, in: episode, at: places, refused: refused,
                        wants: { [weak self] place in
                            self.map { $0.wantsSamples(of: part) && place > $0.time.current - OpeningSamples.keyframeDistance } ?? false
                        },
                        sample: { await reader.sample(at: $0 - shift) },
                        isRight: { part == .opening || OpeningSound.ending(start: $0.start + shift, end: $0.end + shift, duration: duration) != nil }
                    )
                }
                if found == nil, part == .opening, !Task.isCancelled, self?.wantsSamples(of: part) == true {
                    let inherited = await Self.sounds(ofOtherSeasons: otherSeasons, of: meta.id, imdbID: ids.isEmpty ? imdbID : nil)
                    if !Task.isCancelled, self?.hasOpeningToCompare != true { self?.hasOpeningToCompare = !inherited.isEmpty }
                    if !inherited.isEmpty, !Task.isCancelled, self?.wantsSamples(of: part) == true {
                        if sampler == nil {
                            sampler = await self?.aetherController?.makeOpeningSampler { [weak self] in (self?.clock.buffered ?? 0) - shift }
                        }
                        guard let reader = sampler, !Task.isCancelled, let duration = self?.time.duration,
                              let places = self?.samplePlaces(part, songs: inherited), let refused = self?.refusedPlaces(part, shift: shift) else { return }
                        found = await OpeningSamples.findInherited(
                            inherited, in: episode, at: places, refused: refused,
                            wants: { [weak self] place in
                                self.map { $0.wantsSamples(of: part) && place > $0.time.current - OpeningSamples.keyframeDistance } ?? false
                            },
                            sample: { await reader.sample(at: $0 - shift) },
                            isRight: { part == .opening || OpeningSound.ending(start: $0.start + shift, end: $0.end + shift, duration: duration) != nil }
                        )
                    }
                }
                // Heard as it plays meanwhile, it needs no more.
                guard let found, let opening = found.heard.opening, !Task.isCancelled, let self, self.wantsSamples(of: part) else { continue }
                let run = self.openingSoundRuns[part] ?? {
                    // Nothing listens there yet, and now nothing has to.
                    let run = OpeningSoundRun(show: meta.id, season: season, shift: shift, engine: self.activeEngineKind)
                    (run.isFinished, run.isDone) = (true, true)
                    self.openingSoundRuns[part] = run
                    return run
                }()
                run.ahead = (found.heard, found.basis)
                self.wasFound(opening, by: found.basis, part, in: run, isFallback: found.isFallback)
            }
        }
    }

    /// Before the picture is asked where an episode ends: the season's other episodes may have ended with the same music, and
    /// a few seconds from where it would begin are enough to know it. Takes next to no memory.
    func findEndingBySound(over controller: AetherPlaybackController) async {
        guard let (meta, (season, episode)) = episodeWithOpening, let sound = playingSound else { return }
        let duration = time.duration, difference = sound.position - sound.time, shift = abs(difference) < 0.5 ? 0 : difference
        let stored = Self.openingSoundSave
        await stored?.value
        let songs = await Task.detached(priority: .utility) {
            OpeningSoundStore.loadEndings(show: meta.id, season: season, without: episode)
        }.value
        let places = OpeningSamples.endingPlaces(like: songs, duration: duration)
        guard !places.isEmpty, OpeningSoundStore.areEndingsAlike(songs), !Task.isCancelled, let sampler = await controller.makeOpeningSampler(forCredits: true) else { return }
        defer { sampler.close() }
        let found = await OpeningSamples.find(
            songs, in: episode, at: places, refused: refusedPlaces(.ending, shift: shift),
            wants: { [weak self] _ in self.map { $0.known(.ending).allSatisfy(OpeningSound.isDoubtful) } ?? false },
            sample: { await sampler.sample(at: $0 - shift) },
            isRight: {
                OpeningSound.ending(start: $0.start + shift, end: $0.end + shift, duration: duration) != nil
                    && OpeningSamples.isEndingPlace($0.start + shift, like: songs, duration: duration)
            }
        )
        guard let found, let ending = found.heard.opening, !Task.isCancelled, known(.ending).allSatisfy(OpeningSound.isDoubtful) else { return }
        openingSoundRuns[.ending]?.isDone = true
        finishOpeningSound(.ending)
        let run = OpeningSoundRun(show: meta.id, season: season, shift: shift, engine: activeEngineKind)
        (run.isFinished, run.isDone, run.isOfShow) = (true, true, true)
        openingSoundRuns[.ending] = run
        wasFound(ending, by: found.basis, .ending, in: run)
    }

    private func known(_ part: OpeningSoundRun.Part) -> [SkipInterval] {
        skipSegments.filter { part == .opening ? $0.isIntro : OpeningSound.isEnding($0) }
    }

    private func wantsSamples(of part: OpeningSoundRun.Part) -> Bool {
        guard time.duration >= 60, known(part).allSatisfy(OpeningSound.isDoubtful) else { return false }
        return mayHear(part) && (part == .ending || time.current < OpeningSound.listenSeconds)
    }

    private func samplePlaces(_ part: OpeningSoundRun.Part, songs: [HeardEpisode]) -> [Double] {
        let duration = time.duration, seconds = songs.compactMap { $0.opening.map { $0.end - $0.start } }.min() ?? 90
        let marked = known(part).map { ($0.startTime + $0.endTime) / 2 }
        switch part {
        case .opening:
            // Where the season's other episodes had it, too. A ready-made song begins at its own zero.
            let others = songs.filter { $0.episode > 0 }.compactMap { $0.opening.map { ($0.start + $0.end) / 2 } }
            let end = min(OpeningSound.listenSeconds, duration)
            let stretch = min(time.current, end)...end
            let chapterHints = OpeningSamples.chapterHints(
                in: chapters, stretch: stretch, songSeconds: seconds, isOpening: true, duration: duration
            )
            return OpeningSamples.places(in: stretch, songSeconds: seconds, likely: marked + chapterHints + others)
        case .ending:
            guard let stretch = OpeningSound.endingStretch(ofDuration: duration) else { return [] }
            let chapterHints = OpeningSamples.chapterHints(
                in: chapters, stretch: stretch, songSeconds: seconds, isOpening: false, duration: duration
            )
            return OpeningSamples.places(in: stretch, songSeconds: seconds, likely: marked + chapterHints, fromTheEnd: true)
        }
    }

    private nonisolated static func knownSongs(
        _ part: OpeningSoundRun.Part, show: String, season: Int, episode: Int, ids: [String], imdbID: String?
    ) async -> [HeardEpisode] {
        guard part == .opening else { return await themes(.ending, for: ids) }
        let stored = await Task.detached(priority: .utility) {
            OpeningSoundStore.load(show: show, season: season).filter { $0.episode != episode && $0.hasSureOpening }
        }.value
        var songs = stored + (await themes(.opening, for: ids))
        if let known = await databaseEpisode(anime: ids, imdbID: imdbID, season: season, episode: episode) {
            songs += await OpeningDatabase.shared.sounds(known.show, season: known.season)
        }
        return songs
    }

    private nonisolated static func unsureSongs(show: String, season: Int, episode: Int) async -> [HeardEpisode] {
        await Task.detached(priority: .utility) {
            OpeningSoundStore.load(show: show, season: season)
                .filter { $0.episode != episode && $0.opening != nil && $0.isUnsure == true && $0.hasWholeOpening }
        }.value
    }

    private func showMeasured(opening: HeardOpening?, ending: HeardOpening?, by provider: String, duration: Double) {
        for (times, isIntro) in [(opening, true), (ending, false)] {
            OpeningSound.told(times, isIntro: isIntro, duration: duration, by: provider).map(showFoundBySound)
        }
    }

    /// The next time this file plays, what was found is there from the start.
    private func keepFound(_ found: SkipInterval) {
        OpeningShare.hasFound = true
        let times = HeardOpening(start: found.startTime, end: min(found.endTime, time.duration))
        keep { file in
            if found.isIntro { file.opening = times } else { file.ending = times }
        }
    }

    /// What the viewer said about this file's times stays for the next time as well.
    func keepRefused(_ kind: PlaybackChapters.Kind) {
        let times = wrongSkipIntervals.filter { kind == .opening ? $0.isIntro : $0.isEnding }
            .suffix(10).map { HeardOpening(start: $0.startTime, end: $0.endTime) }
        keep { file in
            if kind == .opening { file.wrongOpenings = times } else { file.wrongEndings = times }
        }
        // Taken back, what was recognized here is good again.
        if let back = segment(kind), [OpeningSound.provider, OpeningSound.keptProvider].contains(back.provider) { keepFound(back) }
    }

    private func keep(_ fill: (inout SharedOpenings.File) -> Void) {
        guard let (meta, numbers) = openEpisode, time.duration >= 60 else { return }
        var file = SharedOpenings.File(
            season: numbers.season, episode: numbers.episode, size: openingSoundFileSize, duration: time.duration, tracks: fileTracks,
            names: SharedOpenings.nameHash(openingSoundFileName).map { [$0] }
        )
        guard (file.size ?? 0) > 0 || file.tracks != nil || file.names != nil else { return }
        fill(&file)
        let title = meta.id, previous = Self.openingFileSave
        // One after another: a time and its refusal can come together.
        Self.openingFileSave = Task.detached(priority: .utility) { [file] in
            await previous?.value
            await OpeningDatabase.shared.keep(file, of: title)
        }
    }

    /// What was refused when this file played before.
    private func takeRefused(_ own: SharedOpenings.File?) {
        for (type, all) in [("intro", own?.wrongOpenings), ("outro", own?.wrongEndings)] {
            for times in all ?? [] {
                let wrong = SkipInterval(startTime: times.start, endTime: times.end, type: type, provider: OpeningSound.keptProvider)
                if !isRefused(wrong) { wrongSkipIntervals.append(wrong) }
            }
        }
        OpeningSoundRun.Part.allCases.forEach(listenWithoutRefused)
    }

    private func refused(_ part: OpeningSoundRun.Part) -> [SkipInterval] {
        wrongSkipIntervals.filter { part == .opening ? $0.isIntro : $0.isEnding }
    }

    /// The listening that goes on looks again through what it heard.
    private func listenWithoutRefused(_ part: OpeningSoundRun.Part) {
        guard let run = openingSoundRuns[part], !run.isFinished, let listener = run.listener else { return }
        let places = refusedPlaces(part, shift: run.shift)
        guard !places.isEmpty else { return }
        Task(priority: .utility) { await listener.lookAgain(without: places) }
        if part == .opening { addThemes(to: listener, of: run) }
    }

    /// In seconds of the sound.
    private func refusedPlaces(_ part: OpeningSoundRun.Part, shift: Double) -> [HeardOpening] {
        refused(part).map { HeardOpening(start: $0.startTime - shift, end: $0.endTime - shift) }
    }

    private func isRefused(_ interval: SkipInterval) -> Bool {
        wrongSkipIntervals.contains { OpeningSound.isSameKind($0, interval) && OpeningSound.hasSameTimes($0, interval) }
    }

    /// The viewer said it doesn't fit. Nothing is learned from it, and the listening goes on with
    /// what was heard before.
    func refusedBySound(_ wrong: SkipInterval) {
        let part: OpeningSoundRun.Part = wrong.isIntro ? .opening : .ending
        keepRefused(wrong.isIntro ? .opening : .ending)
        let bySound = [OpeningSound.provider, OpeningSound.keptProvider].contains(wrong.provider)
        if part == .ending { forgetEnding(ofSeason: bySound) }
        if part == .opening, let (meta, numbers) = openEpisode {
            let previous = Self.openingSoundSave, share = OpeningShare.of(ProfileSettings.activeProfileScope)
            Self.openingSoundSave = Task.detached(priority: .utility) {
                await previous?.value
                OpeningSoundStore.forget(episode: numbers.episode, andPairs: bySound, show: meta.id, season: numbers.season)
                await share.drop(show: meta.id, season: numbers.season, episode: bySound ? nil : numbers.episode)
            }
        }
        // Another source's time was wrong: the right one may be in the samples.
        if ![OpeningSound.provider, OpeningSound.keptProvider].contains(wrong.provider) {
            openingSampleTask?.cancel()
            openingSampleTask = nil
        }
        // One that has stopped is started again by the next tick.
        if openingSoundRuns[part]?.isFinished == true { openingSoundRuns[part] = nil } else { listenWithoutRefused(part) }
    }

    /// The season's next episodes don't learn this one's ending. When its sound told a wrong one, some other episode had
    /// taught it, and nobody knows which.
    func forgetEnding(ofSeason: Bool = false) {
        guard let (meta, numbers) = openEpisode else { return }
        let previous = Self.openingSoundSave, show = OpeningSoundStore.endings(of: meta.id)
        Self.openingSoundSave = Task.detached(priority: .utility) {
            await previous?.value
            let episodes = ofSeason ? OpeningSoundStore.load(show: show, season: numbers.season).map(\.episode) : [numbers.episode]
            for episode in episodes { OpeningSoundStore.forget(episode: episode, show: show, season: numbers.season) }
        }
    }

    /// The file's own tracks, without subtitles from add-ons. Nil until they are known.
    var fileTracks: FileTracks? {
        guard !audioTracks.isEmpty else { return nil }
        return FileTracks(
            audio: audioTracks.map(\.language),
            subtitles: subtitles.filter { $0.id != "off" && !$0.isGenerated && $0.externalFilename.isEmpty }.map(\.language)
        )
    }

    /// What this Apple TV found out about the file, for everybody else (Settings, off by default).
    private func shareOpenings() {
        guard OpeningShare.isEnabled(in: ProfileSettings.current), let meta = activeMeta, !isStandalonePlaybackSession,
              !isLiveStream, let numbers = openingNumbers, time.duration >= 60 else { return }
        let duration = time.duration, imdbID = Self.imdbID(of: meta)
        let ids = animeEpisodeIDs(season: numbers.season, episode: numbers.episode)
        let opening = openingSoundRuns[.opening]?.isFallbackTheme == true ? nil
            : OpeningContribution.times(skipSegments.first { $0.isIntro && !OpeningSound.isGuess($0) }, duration: duration)
        let ending = openingSoundRuns[.ending]?.isFallbackTheme == true ? nil
            : OpeningContribution.times(skipSegments.first { $0.isEnding && !OpeningSound.isGuess($0) }, duration: duration)
        let isEndingSeen = ending.map { $0.source == PlaybackChapters.provider && hasSeenChapter(at: $0.start) } == true
        let refused = wrongSkipIntervals, refusals = refusals, credits = filmCredits.news
        let recap = skipSegments.first(where: \.isRecap).flatMap { recap in
            let times = OpeningContribution.times(recap, duration: duration)
            return times.flatMap { OpeningSound.toldRecap(.init(start: $0.start, end: $0.end), duration: duration, by: $0.source) == nil ? nil : $0 }
        }
        // The file's own chapters and the viewer know best what its recap is. Found by the sound, the database has that sound already.
        let recapShift = openingSoundRuns[.opening]?.shift ?? 0, recapListener = openingSoundListeners[.opening]
        let recapToHear = skipSegments.first { segment in
            segment.isRecap && (segment.provider == SkipMarking.provider || recap.map { $0.source != OpeningSound.provider } ?? false)
        }.flatMap { OpeningSound.toldRecap(.init(start: $0.startTime, end: $0.endTime), duration: duration, by: $0.provider) }
            .map { HeardOpening(start: max(0, $0.startTime - recapShift), end: $0.endTime - recapShift) }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        var numbersElsewhere = ["season": "\(numbers.season)", "episode": "\(numbers.episode)"]
        numbersElsewhere["imdb"] = imdbID
        numbersElsewhere["tmdb"] = meta.tmdbId.map(String.init)
        let (size, tracks, title, showID) = (openingSoundFileSize, fileTracks, meta.name, meta.id)
        let nameHash = SharedOpenings.nameHash(openingSoundFileName)
        let language = audioTracks.first(where: \.isSelected).map(\.language).flatMap { $0.isEmpty ? nil : $0 }
        let saved = Self.openingSoundSave, isOpen = openingSoundRuns[.opening]?.isOpen ?? false
        let isInherited = openingSoundRuns[.opening]?.isInherited ?? false
        let profile = ProfileSettings.activeProfileScope, share = OpeningShare.of(profile)
        Task.detached(priority: .utility) { [numbersElsewhere] in
            await saved?.value
            guard let way = OpeningShare.way(of: profile),
                  let episode = await Self.databaseEpisode(anime: ids, imdbID: imdbID, season: numbers.season, episode: numbers.episode) else { return }
            // Another viewer's time that doesn't fit, with nothing to put in its place.
            var wrong = [("opening", opening == nil), ("ending", ending == nil), ("recap", recap == nil)].filter { kind, isMissing in
                isMissing && refused.contains { $0.kindName == kind && $0.provider == way.kind.provider }
            }.map(\.0)
            if credits?.refused != nil { wrong.append("credits") }
            var made: [(theme: AnimeTheme, sound: AnimeThemes.Sound)] = [], hasTheme = false
            if let malID = episode.malID {
                // The database takes them only from accounts.
                if way != .anonymous { made = await AnimeThemes.shared.madeHere(malID: malID, episode: episode.episode) }
                hasTheme = await AnimeThemes.shared.knowsOpening(malID: malID, episode: episode.episode)
            }
            let animeIDs: [String: String] = if let malID = episode.malID {
                await OpeningContribution.animeIDs(malID: malID, episode: episode.episode)
            } else { [:] }
            var finding = OpeningContribution(
                app: version, show: episode.show, season: episode.season, episode: episode.episode,
                ids: numbersElsewhere.merging(animeIDs) { own, _ in own },
                title: title, size: size, duration: duration, tracks: tracks, nameHash: nameHash,
                audioLanguage: language, opening: opening, ending: ending, endingSeen: isEndingSeen ? true : nil, recap: recap,
                credits: credits?.found, wrong: wrong.isEmpty ? nil : wrong, refusedCredits: credits?.refused,
                refused: refusals.isEmpty ? nil : refusals, looks: credits?.looks,
                themes: made.map { .init(kind: $0.theme.kind, link: $0.theme.link, episodes: $0.theme.episodes, seconds: $0.sound.seconds, signature: $0.sound.signature) }
            )
            if let recapToHear, let recapListener { finding.recapSound = await recapListener.heard.recap(at: recapToHear) }
            let stored = opening == nil ? [] : OpeningSoundStore.load(show: showID, season: numbers.season)
            let heard = stored.first { $0.episode == numbers.episode }
            if let heard, heard.hasSureOpening, heard.hasWholeOpening, !hasTheme || heard.isNewSong == true {
                // An anime's own song is ready made, but a dub can have another one.
                finding.learned = heard
                finding.learned?.sameIn = nil
                finding.learned?.isInherited = nil
            }
            // Only two episodes told it so far: it may be a scene or a piece of music they share. And
            // where another season's opening ends in this one, its next episode tells.
            let isInherited = heard.map { $0.isInherited == true } ?? isInherited
            if opening?.source == OpeningSound.provider, isInherited || heard.map({ $0.sameIn != nil }) ?? isOpen {
                if let pair = isInherited ? [numbers.episode] : heard?.sameIn ?? stored.lazy.compactMap(\.sameIn).first {
                    await share.hold(finding.onlyOpening, of: showID, season: numbers.season, episode: numbers.episode, toldBy: pair)
                }
                (finding.opening, finding.learned) = (nil, nil)
            } else if heard?.isCertain != true {
                finding.learned = nil
            }
            await share.add(await OpeningShare.news(in: finding, way: way))
        }
    }

    private func startOpeningSound(_ part: OpeningSoundRun.Part, show: String, season: Int, episode: Int, shift: Double) {
        let run = OpeningSoundRun(show: show, season: season, shift: shift, engine: activeEngineKind)
        openingSoundRuns[part] = run
        let ids = animeEpisodeIDs(season: season, episode: episode)
        let previous = Self.openingSoundSave, before = openingSoundListeners[part]
        run.consumer = Task(priority: .utility) { [weak self, weak run] in
            let others: [HeardEpisode]
            switch part {
            case .opening:
                await previous?.value
                let stored = await Task.detached(priority: .utility) {
                    OpeningSoundStore.load(show: show, season: season)
                }.value
                // This episode's own earlier sound helps too, once it knows the opening. What it told
                // together with another one, that one tells as well.
                others = stored.filter { $0.episode != episode || ($0.opening != nil && $0.sameIn == nil) }
            case .ending:
                let ready = await Self.themes(.ending, for: ids)
                if ready.isEmpty, let run, self?.activeMeta?.isSeries == true {
                    run.isOfShow = true
                    await previous?.value
                    others = await Task.detached(priority: .utility) {
                        OpeningSoundStore.loadEndings(show: show, season: season, without: episode)
                    }.value
                } else { others = ready }
            }
            guard !Task.isCancelled, let run,
                  let (stream, listener) = await self?.listen(to: part, of: episode, comparingWith: others, before: before, in: run) else { return }
            await Self.hear(stream, with: listener)
        }
    }

    private func listen(
        to part: OpeningSoundRun.Part, of episode: Int, comparingWith others: [HeardEpisode], before: OpeningListener?, in run: OpeningSoundRun
    ) async -> (AsyncStream<AudioTapBuffer>, OpeningListener)? {
        guard openingSoundRuns[part] === run, !run.isFinished else { return nil }
        // A ready-made song has nothing to learn from an ending that is known already.
        if part == .ending, !run.isOfShow, others.isEmpty || OpeningSound.hasMarkedEnding(in: skipSegments) {
            run.isDone = true
            return nil
        }
        let onFound = { @Sendable [weak self, weak run] (opening: HeardOpening, basis: OpeningMatcher.Basis) in
            _ = Task { @MainActor in
                guard let self, let run, self.openingSoundRuns[part] === run, !run.isFinished else { return }
                let isFallback = run.listener?.isFallbackTheme.withLock { $0 } ?? false
                self.wasFound(opening, by: basis, part, in: run, isFallback: isFallback)
            }
        }
        let listener = before ?? OpeningListener(episode: episode, others: others, onFound: onFound)
        await before?.goOn(comparingWith: others, onFound: onFound)
        await listener.lookAgain(without: refusedPlaces(part, shift: run.shift))
        guard openingSoundRuns[part] === run, !run.isFinished else { return nil }
        run.listener = listener
        openingSoundListeners[part] = listener
        if part == .opening {
            addThemes(to: listener, of: run)
            addRecaps(to: listener, of: run)
        }
        return (subscribe(run, to: part), listener)
    }

    /// The recap comes before the opening mostly, so whoever listens for that one hears it too. Another release of the
    /// episode tells where it is, unless this very file's is known.
    private func addRecaps(to listener: OpeningListener, of run: OpeningSoundRun) {
        guard OpeningDatabase.site != nil, openingFilm == nil, let (meta, (season, episode)) = openEpisode else { return }
        let ids = animeEpisodeIDs(season: season, episode: episode), imdbID = Self.imdbID(of: meta), shared = sharedOpeningTask
        run.recaps?.cancel()
        run.recaps = Task(priority: .utility) { [weak self, weak run] in
            await shared?.value
            guard !Task.isCancelled, self?.skipSegments.contains(where: \.isRecap) == false,
                  let known = await Self.databaseEpisode(anime: ids, imdbID: imdbID, season: season, episode: episode) else { return }
            let sounds = await OpeningDatabase.shared.recaps(known.show, season: known.season, episode: known.episode)
            guard !sounds.isEmpty, !Task.isCancelled else { return }
            await listener.listenForRecap(sounds) { [weak self, weak run] recap in
                _ = Task { @MainActor in
                    guard let self, let run, self.openingSoundRuns[.opening] === run else { return }
                    let here = HeardOpening(start: max(0, recap.start + run.shift), end: recap.end + run.shift)
                    self.showRecap(OpeningSound.toldRecap(here, duration: self.time.duration, by: OpeningSound.provider))
                }
            }
        }
    }

    private func subscribe(_ run: OpeningSoundRun, to part: OpeningSoundRun.Part) -> AsyncStream<AudioTapBuffer> {
        if run.engine == .mpv, let sound = sessionCoordinator.mpvController.sound {
            let (id, stream) = sound.listen(upTo: part == .opening ? OpeningSound.listenSeconds : Double.infinity)
            run.unsubscribe = { sound.stopListening(id) }
            return stream
        }
        let broker = sceneAudioTapBroker
        broker.updateEngine(aetherController?.engine)
        let (id, stream) = broker.subscribe(
            bufferingCapacity: OpeningListener.bufferingCapacity, yieldsToOthers: true, leadSeconds: OpeningListener.lead
        )
        run.unsubscribe = { broker.unsubscribe(id: id) }
        return stream
    }

    /// The listening doesn't wait for the download: until it is here, the season's episodes are compared.
    private func addThemes(to listener: OpeningListener, of run: OpeningSoundRun) {
        guard let (meta, (season, episode)) = openEpisode else { return }
        let ids = animeEpisodeIDs(season: season, episode: episode), imdbID = Self.imdbID(of: meta), show = run.show
        let otherSeasons = OpeningSound.otherSeasons(than: season, in: meta.videos?.map(\.season) ?? [])
        guard !ids.isEmpty || OpeningDatabase.site != nil || !otherSeasons.isEmpty else { return }
        run.themes?.cancel()
        run.themes = Task(priority: .utility) { [weak self] in
            // Most openings measured on this file are known by then, and those need no download.
            // Others are checked: the song may be somewhere else here.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, OpeningSound.marked(in: self.skipSegments).map(OpeningSound.isSure) != true,
                  await !listener.hasReady else { return }
            // At once, and whichever comes first is compared first.
            await withTaskGroup(of: [HeardEpisode].self) { sources in
                sources.addTask { await Self.themes(.opening, for: ids) }
                // Learned by other viewers from the season's episodes.
                sources.addTask {
                    guard let known = await Self.databaseEpisode(anime: ids, imdbID: imdbID, season: season, episode: episode) else { return [] }
                    return await OpeningDatabase.shared.sounds(known.show, season: known.season)
                }
                for await found in sources where !Task.isCancelled { await listener.add(found) }
            }
            // Nobody knows this season's, but the show may have kept the one it had.
            guard !Task.isCancelled, await !listener.knowsSeason else { return }
            await listener.add(await Self.sounds(ofOtherSeasons: otherSeasons, of: show, imdbID: ids.isEmpty ? imdbID : nil))
        }
    }

    /// Learned here and by other viewers. An anime's seasons have entries of their own in the database.
    private nonisolated static func sounds(ofOtherSeasons seasons: [Int], of show: String, imdbID: String?) async -> [HeardEpisode] {
        guard !seasons.isEmpty else { return [] }
        let stored = await Task.detached(priority: .utility) { OpeningSoundStore.load(show: show, otherSeasons: seasons) }.value
        guard let imdbID else { return stored }
        return stored + (await OpeningDatabase.shared.sounds(imdbID, otherSeasons: seasons))
    }

    private nonisolated static func hear(_ stream: AsyncStream<AudioTapBuffer>, with listener: OpeningListener) async {
        for await buffer in stream {
            if Task.isCancelled { break }
            await listener.hear(buffer)
        }
    }

    private func wasFound(
        _ heard: HeardOpening, by basis: OpeningMatcher.Basis, _ part: OpeningSoundRun.Part,
        in run: OpeningSoundRun, isFallback: Bool = false
    ) {
        // An episode that isn't sure knows no better than what was refused, and a sound two episodes
        // share can be a scene played again: it has to agree with a time somebody told.
        run.isFallbackTheme = isFallback
        run.basis = basis
        if part == .opening {
            if basis <= .unsure, !refused(part).isEmpty { return }
            let agrees = marked(shift: run.shift).map { OpeningSound.isSamePlace($0, heard) }
            if basis == .repeated, agrees == false { return }
            run.isAgreed = agrees == true
            run.isOpen = (basis == .repeated || basis == .paired || basis == .guessed) && !run.isAgreed
            run.isInherited = basis == .inherited
        }
        let start = max(0, heard.start + run.shift), end = heard.end + run.shift
        let found: SkipInterval? = switch part {
        case .opening:
            SkipInterval(startTime: start, endTime: end, type: "intro", provider: basis <= .unsure ? OpeningSound.unsureProvider : OpeningSound.provider)
        // Credits that are a little longer here than in the other episode are no scene after them.
        case .ending: OpeningSound.ending(
            start: start, end: run.isOfShow && time.duration - end < FilmCredits.shortScene ? time.duration : end, duration: time.duration
        )
        }
        let snapped = found.map { OpeningSound.aligned($0, to: chapters) }
        guard let found, let snapped, !isRefused(found), !isRefused(snapped) else {
            // The song plays somewhere in the story, or the viewer said it isn't this: it may still come.
            if let listener = run.listener { Task(priority: .utility) { await listener.forgetOpening() } }
            return
        }
        showFoundBySound(found)
        // Something better may still tell it.
        guard basis > .unsure else { return }
        // Where another season's ends here may be put right the next time.
        if basis != .inherited { keepFound(snapped) }
        // The button is there already, and the rest tells whether the end is right.
        guard part != .opening || run.isFinished else {
            // What two episodes only just told can go on after a middle that isn't the same, and that is
            // known once it is over. This season may also play more than the other one did.
            run.end = basis == .repeated || basis == .inherited ? max(end, start + PlaybackChapters.maxOpeningSeconds) : end
            return
        }
        run.isDone = true
        finishOpeningSound(part)
    }

    /// Where a skip may go for now. Another season's opening can be longer than here, so while it goes
    /// on, only as far as it was heard.
    func skippableEnd(of interval: SkipInterval) -> Double {
        guard interval.isIntro, interval.provider == OpeningSound.unsureProvider, let run = openingSoundRuns[.opening],
              let heard = run.listener.map({ $0.heardEnd.withLock { $0 } }) ?? run.heardEnd else { return interval.endTime }
        return min(interval.endTime, heard + run.shift)
    }

    /// What the viewer set by hand teaches the season's next episodes at once: the listening may have ended before
    /// that, and nothing would start it again. False when too little of the opening was heard, and none of it comes
    /// after `place`, where playback goes on.
    func learnMarkedOpening(goingOnAt place: Double) async -> Bool {
        guard openingFilm == nil, let (meta, numbers) = openEpisode, let sound = playingSound,
              let mark = markedSkipIntervals.first(where: \.isIntro) else { return false }
        let difference = sound.position - sound.time, shift = abs(difference) < 0.5 ? 0 : difference
        let marked = HeardOpening(start: max(0, mark.startTime - shift), end: mark.endTime - shift)
        let isComing = sound.isHearable && place - shift < marked.end - OpeningListener.shortestPiece
        let listener = openingSoundListeners[.opening], isSameFile = Self.openingSoundFile == marksFile
        let previous = Self.openingSoundSave
        Self.openingSoundFile = marksFile
        let learning = Task.detached(priority: .utility) {
            await previous?.value
            let stored = isSameFile ? OpeningSoundStore.load(show: meta.id, season: numbers.season).first { $0.episode == numbers.episode } : nil
            let heard = (await listener?.heard ?? HeardEpisode(episode: numbers.episode)).filled(from: stored)
            let learned = OpeningSound.learned(heard, by: nil, marked: marked, isSure: true)
            guard learned.heardOpeningSeconds >= OpeningListener.shortestPiece else { return false }
            // Set again a little shorter, the times before would win.
            OpeningSoundStore.forget(episode: numbers.episode, show: meta.id, season: numbers.season)
            OpeningSoundStore.save(learned, taught: [:], show: meta.id, season: numbers.season)
            return true
        }
        Self.openingSoundSave = Task.detached(priority: .utility) { _ = await learning.value }
        return await learning.value || isComing
    }

    /// The viewer took back what was set by hand, so what the episode's own sound learned from it goes as well. Where
    /// other episodes tell the same, the listening finds it again.
    func forgetMarkedOpening(_ mark: SkipInterval) {
        guard openingFilm == nil, let (meta, numbers) = openEpisode else { return }
        if let run = openingSoundRuns[.opening], !run.isFinished { stopListening(run) }
        openingSoundRuns[.opening] = nil
        forgetFoundBySound(like: mark)
        let ofFile = Self.openingFileSave, times = HeardOpening(start: mark.startTime, end: mark.endTime)
        Self.openingFileSave = Task.detached(priority: .utility) {
            await ofFile?.value
            await OpeningDatabase.shared.forgetOpening(like: times, season: numbers.season, episode: numbers.episode, of: meta.id)
        }
        let listener = openingSoundListeners[.opening], isSameFile = Self.openingSoundFile == marksFile, previous = Self.openingSoundSave
        Self.openingSoundSave = Task.detached(priority: .utility) {
            await previous?.value
            let stored = isSameFile ? OpeningSoundStore.load(show: meta.id, season: numbers.season).first { $0.episode == numbers.episode } : nil
            await listener?.forgetOpening()
            var heard = (await listener?.heard ?? HeardEpisode(episode: numbers.episode)).filled(from: stored)
            heard.opening = nil
            OpeningSoundStore.forget(episode: numbers.episode, show: meta.id, season: numbers.season)
            OpeningSoundStore.save(heard, taught: [:], show: meta.id, season: numbers.season)
        }
    }

    /// The opening somebody else told, in seconds of the sound.
    private func marked(shift: Double) -> HeardOpening? {
        OpeningSound.marked(in: skipSegments).map { HeardOpening(start: max(0, $0.startTime - shift), end: $0.endTime - shift) }
    }

    /// Prefetches the next episode's shared timings and anime theme fingerprints while the current
    /// episode's credits play so the next episode starts with them already cached.
    func prefetchOpenings(for next: NuvioVideo) {
        preResolvedOpeningPrefetchTask?.cancel()
        preResolvedOpeningPrefetchTask = nil
        guard OpeningSound.isEnabled(in: ProfileSettings.current),
              let meta = activeMeta, meta.isSeries,
              next.season > 0, next.episode > 0 else { return }
        let ids: [String] = mayPlayAnime
            ? [next.id, meta.imdbId.map { "\($0):\(next.season):\(next.episode)" }].compactMap { $0 }
            : []
        let imdbID = Self.imdbID(of: meta)
        let season = next.season, episodeNumber = next.episode
        preResolvedOpeningPrefetchTask = Task(priority: .utility) {
            guard let episode = await Self.databaseEpisode(anime: ids, imdbID: imdbID, season: season, episode: episodeNumber),
                  !Task.isCancelled else { return }
            _ = await OpeningDatabase.shared.shared(episode.show, by: .accounts)
            guard !Task.isCancelled else { return }
            _ = await OpeningDatabase.shared.shared(episode.show, by: .anonymous)
            guard !Task.isCancelled, let malID = episode.malID else { return }
            _ = await AnimeThemes.shared.references(malID: malID, episode: episode.episode, kind: .opening)
            guard !Task.isCancelled else { return }
            _ = await AnimeThemes.shared.references(malID: malID, episode: episode.episode, kind: .ending)
        }
    }

    /// Another file, or the end of playback.
    func resetOpeningSound() {
        OpeningSoundRun.Part.allCases.forEach(finishOpeningSound)
        shareOpenings()
        openingSoundRuns.removeAll()
        openingSoundListeners.removeAll()
        openingFilmTask?.cancel()
        openingFilmTask = nil
        openingFilm = nil
        sharedOpeningTask?.cancel()
        sharedOpeningTask = nil
        hasOpeningToCompare = nil
        openingSampleTask?.cancel()
        openingSampleTask = nil
        preResolvedOpeningPrefetchTask?.cancel()
        preResolvedOpeningPrefetchTask = nil
        openingSoundAudioTrack = nil
        openingSoundFileSize = nil
        openingSoundFileName = nil
    }

    /// Keeps how an ending measured on this file sounded, or one that another episode's told.
    private func teachEnding(heardBy listener: OpeningListener, in run: OpeningSoundRun) {
        let measured = OpeningSound.measuredEnding(in: skipSegments, duration: time.duration)
            .map { HeardOpening(start: max(0, $0.start - run.shift), end: $0.end - run.shift) }
        let show = OpeningSoundStore.endings(of: run.show), season = run.season, previous = Self.openingSoundSave
        Self.openingSoundSave = Task.detached(priority: .utility) {
            await previous?.value
            let basis = await listener.basis
            var heard = OpeningSound.learned(await listener.heard, by: basis, marked: measured, isSure: true)
            if basis != nil { heard.isAlike = true }
            guard heard.isCertain, heard.heardOpeningSeconds >= OpeningListener.shortestPiece else { return }
            OpeningSoundStore.save(heard, taught: [:], show: show, season: season)
        }
    }

    /// Stops listening, and keeps how the beginning sounded for the season's other episodes.
    private func finishOpeningSound(_ part: OpeningSoundRun.Part) {
        guard let run = openingSoundRuns[part], !run.isFinished else { return }
        run.isFinished = true
        run.consumer?.cancel()
        run.themes?.cancel()
        run.recaps?.cancel()
        run.unsubscribe?()
        run.unsubscribe = nil
        guard let listener = run.listener else { return }
        run.listener = nil
        run.heardEnd = listener.heardEnd.withLock { $0 }
        // A film has no other episodes to teach.
        guard openingFilm == nil else { return }
        guard part == .opening else {
            if run.isOfShow { teachEnding(heardBy: listener, in: run) }
            return
        }
        let isFallbackTheme = run.isFallbackTheme
        guard !isFallbackTheme else { return }
        let marked = marked(shift: run.shift), isSure = OpeningSound.marked(in: skipSegments).map(OpeningSound.isSure) ?? false
        let isAgreed = run.isAgreed, ahead = run.ahead
        Self.openingSoundFile = marksFile
        let (show, season) = (run.show, run.season), profile = ProfileSettings.activeProfileScope, share = OpeningShare.of(profile)
        let previous = Self.openingSoundSave
        Self.openingSoundSave = Task.detached(priority: .utility) {
            await previous?.value
            var basis = await listener.basis, sound = await listener.heard
            let taught = await listener.taught, agreeing = await listener.agreeing
            // Found ahead, and skipped or not heard yet.
            if let ahead, sound.opening == nil {
                (sound.opening, sound.sameIn, sound.isInherited, basis) = (
                    ahead.heard.opening, ahead.heard.sameIn, ahead.heard.isInherited, ahead.basis
                )
            }
            if isAgreed { sound.sameIn = nil }
            let heard = OpeningSound.learned(sound, by: basis, marked: marked, isSure: isSure)
            // A scene played again teaches the other episode nothing.
            let isOpening = heard.opening.flatMap { h in sound.opening.map { OpeningSound.isSamePlace(h, $0) } } == true
            var proven = isOpening && heard.isCertain ? agreeing : []
            // An episode that had it from another season was compared past both ends now.
            for one in OpeningSoundStore.load(show: show, season: season) where isOpening && one.isInherited == true {
                guard let there = taught[one.episode] else { continue }
                // Its times were too short, and this episode has the right ones.
                if one.opening == there { proven.insert(one.episode) } else { await share.drop(show: show, season: season, episode: one.episode) }
            }
            OpeningSoundStore.save(heard, taught: isOpening ? taught : [:], proven: proven, show: show, season: season)
            // The next episode waits for the saving, not for GitHub.
            if !proven.isEmpty {
                Task.detached(priority: .utility) {
                    guard let way = OpeningShare.way(of: profile) else { return }
                    await share.release(show: show, season: season, proven: proven) { await OpeningShare.news(in: $0, way: way) }
                }
            }
        }
    }
}
