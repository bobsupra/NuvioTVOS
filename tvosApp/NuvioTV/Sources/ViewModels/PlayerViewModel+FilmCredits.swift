import Foundation

extension FilmCredits {
    static let provider = "picture"
    /// Goes up with every change of the rule: what an older one found is looked for again.
    static let rule = 7
    /// The furthest from the end credits are followed; extended versions name every fan.
    static let furthest: Double = 45 * 60
    /// Tiny names can't be read on smaller pictures.
    static let pictureWidth = 1280
    /// Pictures between the ones that stand alone in the file may load so much for one film, no matter how large it is.
    static let mostBytesBetween: Int64 = 150_000_000
    /// Playback without a jump before the search begins or goes on.
    static let calm: TimeInterval = 30
    /// A search takes about 400 MB for its while. It needs so much free, and stops when so little is left.
    static let memoryToStart = 900, memoryToStop = 450
    /// How long it waits after it stopped for lack of memory, or because no pictures came.
    static let rest: TimeInterval = 300
    static let mostTries = 3
    /// Unless Look Right After the Start is on the search waits until so little is left: enough for long credits and the search itself.
    static let lateStart: Double = 25 * 60
    /// Searches that still hold a decoder and what they loaded, a stopped one included, whichever player began them.
    @MainActor static var running = 0

    /// On unless turned off, by its own switch or by Skip Intro, which looks nothing up when it is off.
    static func isEnabled(in settings: UserDefaults) -> Bool {
        let isOn = { (key: String) in settings.object(forKey: key) as? Bool ?? true }
        return isOn(SettingsKey.skipIntroEnabled) && isOn(SettingsKey.creditsByPicture)
    }

    /// Whether playback is far enough to look. What is known already is used from the start either way.
    static func mayLook(at time: Double, of duration: Double, settings: UserDefaults) -> Bool {
        settings.bool(forKey: SettingsKey.creditsAhead) || time >= duration - lateStart
    }
}

/// What the player knows about the search for this film's credits.
struct FilmCreditsState {
    var pictures: FilmCreditsPictures?
    var task: Task<Void, Never>?
    var tries = 0
    var isDone = false
    /// Asking whether somebody has them already.
    var lookup: Task<Void, Never>?
    var isLookedUp = false
    /// What the button goes by, and what the viewer said doesn't fit.
    var shown: SharedCredits?
    var refused: SharedCredits?
    /// No search before this.
    var notBefore = Date.distantPast
    /// The last place of playback and when it was there, to notice a jump.
    var place = 0.0
    var seen = Date.distantPast
}

/// Finds a film's closing credits by looking at single pictures of its end, while it plays.
extension PlayerViewModel {
    /// Called with every sample of the playback clock.
    func filmCreditsTick() {
        aetherController?.noteLinkForCredits()
        guard !didShutdown, !isStandalonePlaybackSession, !isLiveStream, let meta = activeMeta, meta.isMovie, activeEngineKind == .aether,
              let controller = aetherController, time.duration >= OpeningSound.shortestFilm,
              FilmCredits.isEnabled(in: ProfileSettings.current) else { return }
        noticeJump()
        let duration = time.duration
        if filmCredits.pictures.map({ abs($0.duration - duration) > 1 }) ?? true, filmCredits.task == nil {
            let known = FilmCreditsStore.load().entry(film: meta.id, duration: duration)
            filmCredits.lookup?.cancel()
            filmCredits = FilmCreditsState(
                pictures: FilmCreditsPictures(film: meta.id, duration: duration), refused: known?.refused, notBefore: Date() + FilmCredits.calm,
                place: filmCredits.place, seen: filmCredits.seen
            )
            if let found = known?.found, found.isRecent {
                filmCredits.isDone = true
                showCredits(found)
            }
        }
        lookUpCredits(meta)
        let now = Date()
        guard status == .playing, !filmCredits.isDone, filmCredits.task == nil, now >= filmCredits.notBefore,
              filmCredits.isLookedUp || now >= filmCredits.notBefore + FilmCredits.calm,
              FilmCredits.mayLook(at: time.current, of: duration, settings: ProfileSettings.current), let pictures = filmCredits.pictures else { return }
        // The one before may still be closing its file, and two would take twice the memory.
        guard FilmCredits.running == 0 else {
            filmCredits.notBefore = now + 5
            return
        }
        guard FilmCreditsPictures.freeMemory >= FilmCredits.memoryToStart else {
            filmCredits.notBefore = now + FilmCredits.calm
            return
        }
        filmCredits.tries += 1
        filmCredits.task = Task(priority: .utility) { [weak self] in await self?.searchCredits(pictures, over: controller) }
    }

    /// A jump needs the connection and the memory for itself. What was seen so far is kept.
    private func noticeJump() {
        let now = Date(), place = time.current, passed = now.timeIntervalSince(filmCredits.seen)
        defer { (filmCredits.place, filmCredits.seen) = (place, now) }
        guard place < filmCredits.place - 2 || place > filmCredits.place + passed * 2 + 3 else { return }
        filmCredits.notBefore = max(filmCredits.notBefore, now + FilmCredits.calm)
        guard let task = filmCredits.task else { return }
        filmCredits.task = nil
        filmCredits.tries -= 1
        task.cancel()
    }

    private func searchCredits(_ pictures: FilmCreditsPictures, over controller: AetherPlaybackController) async {
        let duration = pictures.duration, began = Date()
        FilmCredits.running += 1
        defer { FilmCredits.running -= 1 }
        guard let stills = await controller.makeCreditsStills() else {
            if !Task.isCancelled { (filmCredits.task, filmCredits.isDone) = (nil, true) }
            return
        }
        pictures.begin()
        let marks = chapters.map(\.startSeconds), told = chapterSkipIntervals.first { $0.isEnding || $0.isMovieCredits }?.startTime
        let search = Task.detached(priority: .utility) {
            let result = await FilmCredits.search(
                duration: duration, earliest: max(duration * 0.6, duration - FilmCredits.furthest), chapters: marks, told: told,
                between: { await pictures.between(at: $0, in: stills) }, look: { await pictures.look(at: $0, in: stills) }
            )
            await stills.close()
            return result
        }
        let result = await withTaskCancellationHandler { await search.value } onCancel: {
            search.cancel()
            // Not when the picture it waits for has come.
            stills.stop()
        }
        // It stopped for a jump or for another title.
        guard !Task.isCancelled else { return }
        filmCredits.task = nil
        let found = result.map { SharedCredits(rule: FilmCredits.rule, parts: $0.parts, duration: duration) }
        PlaybackDiagnosticLogStore.shared.append(source: "Credits", message: String(
            format: "%@, %d pictures, %.1f MB in %.0f s", found?.line ?? "gave up", pictures.count, Double(stills.bytes) / 1e6, Date().timeIntervalSince(began)
        ))
        guard let found else {
            filmCredits.isDone = filmCredits.tries >= FilmCredits.mostTries
            filmCredits.notBefore = Date() + FilmCredits.rest
            return
        }
        filmCredits.isDone = true
        FilmCreditsStore.change(film: pictures.film, duration: duration) { $0.found = found }
        showCredits(found)
        if !found.parts.isEmpty { OpeningShare.hasFound = true }
        if filmCredits.refused.map(found.isSame) != true { shareCredits(found) }
    }

    private func showCredits(_ credits: SharedCredits) {
        let duration = time.duration
        // The same ones again don't fit either.
        guard filmCredits.refused.map(credits.isSame) != true else { return }
        filmCredits.shown = credits
        pictureSkipIntervals = credits.parts.map {
            SkipInterval(startTime: $0.start, endTime: min($0.end, duration), type: "movie-credits", provider: FilmCredits.provider)
        }
    }

    // MARK: The database

    /// Somebody may have this very file's credits already: then nothing is looked for, unless by a newer rule.
    private func lookUpCredits(_ meta: NuvioMeta) {
        guard !filmCredits.isDone, !filmCredits.isLookedUp, filmCredits.lookup == nil, let pictures = filmCredits.pictures else { return }
        let duration = pictures.duration, size = playingFileSize, tracks = fileTracks, name = SharedOpenings.nameHash(effectiveFilename)
        // The size can come a moment later; without it the tracks have to do.
        guard (size ?? 0) > 0 || (tracks != nil && time.current >= 10) else { return }
        let mayBeAnime = mayPlayAnime
        filmCredits.lookup = Task(priority: .utility) { [weak self] in
            var known: SharedOpenings.File?
            if let film = await Self.databaseFilm(meta, mayBeAnime: mayBeAnime) {
                let ofThisFile = { @Sendable (shared: SharedOpenings) in
                    shared.file(season: film.season, episode: film.episode, size: size, duration: duration, tracks: tracks, name: name)
                }
                let shared = await OpeningDatabase.shared.shared(film.show) { ofThisFile($0).map { $0.credits != nil || $0.wrongCredits != nil } ?? false }
                known = shared.flatMap(ofThisFile)
            }
            guard !Task.isCancelled, let self, self.filmCredits.pictures === pictures else { return }
            (self.filmCredits.lookup, self.filmCredits.isLookedUp) = (nil, true)
            if let wrong = known?.wrongCredits {
                if self.filmCredits.refused == nil { self.filmCredits.refused = wrong }
                if wrong.isRecent { self.filmCredits.isDone = true }
            } else if let credits = known?.credits {
                self.showCredits(credits)
                if credits.isRecent { self.filmCredits.isDone = true }
            }
        }
    }

    /// The row in the player's Options: nil without credits, true when they were refused.
    var areCreditsRefused: Bool? {
        if !pictureSkipIntervals.isEmpty { return false }
        return filmCredits.refused?.parts.isEmpty == false ? true : nil
    }

    /// The viewer says that the credits aren't there. The button is gone, and what another source or a newer rule says
    /// takes its place. Said once more, it is taken back.
    func refuseCredits() {
        guard let pictures = filmCredits.pictures else { return }
        let remember = { (refused: SharedCredits?) in
            FilmCreditsStore.change(film: pictures.film, duration: pictures.duration) { $0.refused = refused }
        }
        if !pictureSkipIntervals.isEmpty, let wrong = filmCredits.shown {
            // The part the viewer is in or comes to, though all of them go.
            let place = time.current, part = pictureSkipIntervals.first { place < $0.endTime } ?? pictureSkipIntervals[pictureSkipIntervals.count - 1]
            let refusal = OpeningContribution.Refusal(part, at: place, engine: activeEngineKind.rawValue)
            (filmCredits.refused, filmCredits.shown) = (wrong, nil)
            remember(wrong)
            pictureSkipIntervals = []
            // An older rule's from the database: this one may do better.
            if !wrong.isRecent, filmCredits.task == nil,
               FilmCreditsStore.load().entry(film: pictures.film, duration: pictures.duration)?.found?.isRecent != true { filmCredits.isDone = false }
            shareCredits(wrong, areWrong: true, refused: refusal)
            updateSkipIntervalState()
            showPlayerToast(skipSegments.contains { $0.isMovieCredits || $0.isEnding } ? "Another time for the credits is used" : "The credits are gone")
        } else if let back = filmCredits.refused {
            filmCredits.refused = nil
            remember(nil)
            showCredits(back)
            shareCredits(back, areBack: true)
            updateSkipIntervalState()
            showPlayerToast("The credits are back")
        }
    }

    /// For everybody else who will play this file, unless sharing is turned off.
    private func shareCredits(_ credits: SharedCredits, areWrong: Bool = false, areBack: Bool = false, refused: OpeningContribution.Refusal? = nil) {
        shareFilm(credits: areWrong ? nil : credits, wrong: areWrong ? credits : nil, refused: refused, isSaid: areWrong || areBack)
    }

    /// Another source's credits don't fit.
    func shareRefused(_ refused: OpeningContribution.Refusal) {
        guard activeMeta?.isSeries == false else { return }
        shareFilm(credits: nil, wrong: nil, refused: refused, isSaid: true)
    }

    private func shareFilm(credits: SharedCredits?, wrong: SharedCredits?, refused: OpeningContribution.Refusal?, isSaid: Bool) {
        let duration = filmCredits.pictures?.duration ?? time.duration
        guard OpeningShare.isEnabled(in: ProfileSettings.current), let meta = activeMeta, !isStandalonePlaybackSession, !isLiveStream, duration >= 60 else { return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        var numbers = ["season": "\(OpeningFilm.numbers.season)", "episode": "\(OpeningFilm.numbers.episode)"]
        numbers["imdb"] = Self.imdbID(of: meta)
        numbers["tmdb"] = meta.tmdbId.map(String.init)
        let (size, tracks, nameHash, mayBeAnime) = (playingFileSize, fileTracks, SharedOpenings.nameHash(effectiveFilename), mayPlayAnime)
        let language = audioTracks.first(where: \.isSelected).map(\.language).flatMap { $0.isEmpty ? nil : $0 }
        let profile = ProfileSettings.activeProfileScope, pictures = wrong == nil ? nil : filmCredits.pictures
        Task.detached(priority: .utility) { [numbers] in
            guard let way = OpeningShare.way(of: profile), let film = await Self.databaseFilm(meta, mayBeAnime: mayBeAnime) else { return }
            let finding = OpeningContribution(
                app: version, show: film.show, season: film.season, episode: film.episode, ids: numbers, title: meta.name,
                size: size, duration: duration, tracks: tracks, nameHash: nameHash, audioLanguage: language,
                credits: credits, wrong: wrong == nil ? nil : ["credits"], refusedCredits: wrong, refused: refused.map { [$0] },
                looks: refused.flatMap { pictures?.summary(near: $0.start) }
            )
            // What the viewer says counts right away; the database's file kept here may be from before they said the opposite.
            let news = isSaid ? finding : await OpeningShare.news(in: finding, way: way)
            await OpeningShare.of(profile).add(news)
        }
    }

    func resetFilmCredits() {
        filmCredits.lookup?.cancel()
        filmCredits.task?.cancel()
        filmCredits = FilmCreditsState()
        if !pictureSkipIntervals.isEmpty { pictureSkipIntervals = [] }
    }
}
