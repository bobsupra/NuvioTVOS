import Foundation

extension FilmCredits {
    static let provider = "picture"
    /// Goes up with every change of the rule: what an older one found is looked for again.
    static let rule = 9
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
    /// An episode's are shorter, and the story goes on until them.
    static let shortestEpisode: Double = 10 * 60, furthestOfEpisode: Double = 15 * 60, lateStartOfEpisode: Double = 20 * 60
    /// Searches that still hold a decoder and what they loaded, a stopped one included, whichever player began them.
    @MainActor static var running = 0

    /// On unless turned off, by its own switch or by Skip Intro, which looks nothing up when it is off.
    /// For an episode it is what openings and endings are left to when nothing else tells them, under their switch.
    static func isEnabled(in settings: UserDefaults) -> Bool {
        let isOn = { (key: String) in settings.object(forKey: key) as? Bool ?? true }
        return isOn(SettingsKey.skipIntroEnabled) && isOn(SettingsKey.creditsByPicture)
    }

    /// Whether playback is far enough to look. What is known already is used from the start either way.
    static func mayLook(at time: Double, of duration: Double, isEpisode: Bool = false, settings: UserDefaults) -> Bool {
        if isEpisode { return OpeningSound.readsAhead(in: settings) || time >= max(duration / 2, duration - lateStartOfEpisode) }
        return settings.bool(forKey: SettingsKey.creditsAhead) || time >= duration - lateStart
    }

    /// Nothing before this can be the credits.
    static func earliest(in duration: Double, isEpisode: Bool = false) -> Double {
        isEpisode ? max(duration * 0.7, duration - furthestOfEpisode) : max(duration * 0.6, duration - furthest)
    }

    /// The chapter at `told`, when the first card before it is at `start`. Nil when that belongs to another one.
    static func chapter(_ told: Double, from start: Double) -> Chapter? {
        guard told - start <= beforeAChapter, start - told < OpeningSound.sameTimes else { return nil }
        return Chapter(told: told, start: told - start < OpeningSound.sameTimes ? told : start)
    }

    /// What the player skips. After an episode's last part comes the next episode, so that one is its ending.
    static func segments(of credits: SharedCredits, duration: Double, isEpisode: Bool) -> [SkipInterval] {
        credits.parts.enumerated().map { index, part in
            let type = !isEpisode ? "movie-credits" : index == credits.parts.count - 1 ? "outro" : SkipInterval.creditsBeforeSceneType
            return SkipInterval(startTime: part.start, endTime: min(part.end, duration), type: type, provider: provider)
        }
    }
}

/// What the player knows about the search for the credits of this film or episode.
struct FilmCreditsState {
    var pictures: FilmCreditsPictures?
    var task: Task<Void, Never>?
    var tries = 0
    var isDone = false
    /// The sound was asked for an episode's ending, which goes first.
    var isHeard = false
    /// Asking whether somebody has them already.
    var lookup: Task<Void, Never>?
    var isLookedUp = false
    /// What the button goes by, and what the viewer said doesn't fit.
    var shown: SharedCredits?
    var refused: SharedCredits?
    /// The chapter that tells an episode's ending, once the pictures before it were looked at.
    var chapter: FilmCredits.Chapter?
    /// Not when the pictures couldn't be had.
    var isChapterSeen = false
    /// Where the ending of this file begins, by another viewer's Nuvio that looked before its chapter.
    var seenEnding: HeardOpening?
    /// An episode's go to the database when it is over, together with its opening.
    var news: (found: SharedCredits?, refused: SharedCredits?, looks: String?)?
    /// No search before this.
    var notBefore = Date.distantPast
    /// Too little memory, or no pictures came: it may never look. After a jump it only waits for a while.
    var isHeldUp = false
    /// The last place of playback and when it was there, to notice a jump.
    var place = 0.0
    var seen = Date.distantPast
}

/// Finds a film's closing credits by looking at single pictures of its end, while it plays. An episode's too, when
/// neither the database nor its sound nor anybody else told where they begin. Where a chapter did, only whether it
/// stands too late.
extension PlayerViewModel {
    /// What is played, when its credits can be looked for: a film, or an episode with its numbers.
    private var titleWithCredits: (meta: NuvioMeta, episode: (season: Int, episode: Int)?)? {
        guard !didShutdown, !isStandalonePlaybackSession, !isLiveStream, let meta = activeMeta else { return nil }
        if meta.isMovie {
            guard FilmCredits.isEnabled(in: ProfileSettings.current), time.duration >= OpeningSound.shortestFilm else { return nil }
            return (meta, nil)
        }
        guard meta.isSeries, let numbers = activeEpisodeNumbers, numbers.season > 0, time.duration >= FilmCredits.shortestEpisode,
              OpeningSound.isEnabled(in: ProfileSettings.current) else { return nil }
        return (meta, numbers)
    }

    /// Nobody looks for this title's credits any more, or nothing came of it until the last minute.
    var isCreditsSearchOver: Bool {
        titleWithCredits != nil && filmCredits.task == nil && filmCredits.lookup == nil
            && (filmCredits.isDone || (filmCredits.isHeldUp && time.duration - time.current < 60))
    }

    private var toldEnding: SkipInterval? { toldSkipIntervals.first(where: \.isEnding) }

    /// Only the file's chapter tells this ending, and nobody has looked at the pictures before it.
    private func isUncheckedChapter(_ ending: SkipInterval) -> Bool {
        ending.provider == PlaybackChapters.provider && filmCredits.chapter.map { ending.startTime != $0.told && ending.startTime != $0.start } != false
    }

    private func hearEnding(over controller: AetherPlaybackController) async {
        await findEndingBySound(over: controller)
        guard !Task.isCancelled else { return }
        (filmCredits.task, filmCredits.isHeard) = (nil, true)
        filmCredits.tries -= 1
        PlaybackDiagnosticLogStore.shared.append(source: "Credits", message: toldEnding != nil ? "ending by sound" : "no ending by sound")
    }

    /// Called with every sample of the playback clock.
    func filmCreditsTick() {
        aetherController?.noteLinkForCredits()
        guard activeEngineKind == .aether, let controller = aetherController, let (meta, episode) = titleWithCredits else { return }
        noticeJump()
        let duration = time.duration, title = episode.map { "\(meta.id):\($0.season):\($0.episode)" } ?? meta.id
        if filmCredits.pictures.map({ abs($0.duration - duration) > 1 }) ?? true, filmCredits.task == nil {
            let known = FilmCreditsStore.load().entry(film: title, duration: duration)
            filmCredits.lookup?.cancel()
            filmCredits = FilmCreditsState(
                pictures: FilmCreditsPictures(film: title, duration: duration), refused: known?.refused,
                chapter: known?.chapter, isChapterSeen: known?.chapter != nil,
                notBefore: Date() + FilmCredits.calm, place: filmCredits.place, seen: filmCredits.seen
            )
            if let found = known?.found, found.isRecent {
                filmCredits.isDone = true
                showCredits(found)
            }
        }
        lookUpCredits(meta, episode)
        // The chapters may have come only now, or again from another source.
        if episode != nil, let chapter = filmCredits.chapter { moveEnding(of: chapter) }
        let ending = episode == nil ? nil : toldEnding, chapter = ending.flatMap { isUncheckedChapter($0) ? $0.startTime : nil }
        if let chapter, let pictures = filmCredits.pictures, let seen = filmCredits.seenEnding.flatMap({ FilmCredits.chapter(chapter, from: $0.start) }) {
            return keepChapter(seen, of: pictures)
        }
        let now = Date()
        guard status == .playing, !isEndingMarked, filmCredits.task == nil, now >= filmCredits.notBefore,
              filmCredits.isLookedUp || now >= filmCredits.notBefore + FilmCredits.calm,
              FilmCredits.mayLook(at: time.current, of: duration, isEpisode: episode != nil, settings: ProfileSettings.current),
              let pictures = filmCredits.pictures else { return }
        guard chapter != nil || (ending == nil && !filmCredits.isDone) else { return }
        // The one before may still be closing its file, and two would take twice the memory.
        guard FilmCredits.running == 0 else {
            filmCredits.notBefore = now + 5
            return
        }
        // It takes no memory worth speaking of, so it is asked even when there is too little for the pictures.
        if episode != nil, chapter == nil, !filmCredits.isHeard {
            filmCredits.tries += 1
            filmCredits.task = Task(priority: .utility) { [weak self] in await self?.hearEnding(over: controller) }
            return
        }
        guard FilmCreditsPictures.freeMemory >= FilmCredits.memoryToStart else {
            (filmCredits.notBefore, filmCredits.isHeldUp) = (now + FilmCredits.calm, true)
            return
        }
        filmCredits.isHeldUp = false
        filmCredits.tries += 1
        filmCredits.task = Task(priority: .utility) { [weak self] in
            if let chapter { await self?.lookBefore(chapter, pictures, over: controller) } else { await self?.searchCredits(pictures, over: controller) }
        }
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
        let earliest = FilmCredits.earliest(in: duration, isEpisode: activeMeta?.isSeries == true)
        let marks = chapters.map(\.startSeconds), told = chapterSkipIntervals.first { $0.isEnding || $0.isMovieCredits }?.startTime
        let result = await Self.search(in: stills) {
            await FilmCredits.search(
                duration: duration, earliest: earliest, chapters: marks, told: told,
                between: { await pictures.between(at: $0, in: stills) }, look: { await pictures.look(at: $0, in: stills) }
            )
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
            (filmCredits.notBefore, filmCredits.isHeldUp) = (Date() + FilmCredits.rest, true)
            return
        }
        filmCredits.isDone = true
        FilmCreditsStore.change(film: pictures.film, duration: duration) { $0.found = found }
        showCredits(found)
        if !found.parts.isEmpty { OpeningShare.hasFound = true }
        if filmCredits.refused.map(found.isSame) != true { shareCredits(found) }
    }

    /// A chapter may stand a few cards after the first one: looks at the pictures before the one at `told`.
    private func lookBefore(_ told: Double, _ pictures: FilmCreditsPictures, over controller: AetherPlaybackController) async {
        FilmCredits.running += 1
        defer { FilmCredits.running -= 1 }
        guard let stills = await controller.makeCreditsStills() else {
            if !Task.isCancelled { (filmCredits.task, filmCredits.chapter) = (nil, .init(told: told, start: told)) }
            return
        }
        pictures.begin()
        let start = await Self.search(in: stills) {
            await FilmCredits.beginning(
                ofChapter: told, between: { await pictures.between(at: $0, in: stills) }, look: { await pictures.look(at: $0, in: stills) }
            )
        }
        // It stopped for a jump or for another title.
        guard !Task.isCancelled else { return }
        filmCredits.task = nil
        guard let start else {
            if filmCredits.tries >= FilmCredits.mostTries { filmCredits.chapter = .init(told: told, start: told) }
            filmCredits.notBefore = Date() + FilmCredits.rest
            return
        }
        let chapter = FilmCredits.chapter(told, from: start) ?? .init(told: told, start: told)
        PlaybackDiagnosticLogStore.shared.append(source: "Credits", message: String(
            format: "chapter at %.1f, credits from %.1f, %d pictures, %.1f MB", told, chapter.start, pictures.count, Double(stills.bytes) / 1e6
        ))
        keepChapter(chapter, of: pictures)
    }

    private func keepChapter(_ chapter: FilmCredits.Chapter, of pictures: FilmCreditsPictures) {
        (filmCredits.chapter, filmCredits.isChapterSeen, filmCredits.tries) = (chapter, true, 0)
        FilmCreditsStore.change(film: pictures.film, duration: pictures.duration) { $0.chapter = chapter }
        moveEnding(of: chapter)
    }

    /// Whether the ending that begins at `start` is a chapter's, with the pictures before it looked at: nobody else has to then.
    func hasSeenChapter(at start: Double) -> Bool {
        filmCredits.isChapterSeen && filmCredits.chapter.map { abs($0.start - start) < 0.1 } == true
    }

    /// Runs `look` away from the main actor, and closes the file after it.
    private nonisolated static func search<Found: Sendable>(in stills: CreditsStills, _ look: @escaping @Sendable () async -> Found) async -> Found {
        let search = Task.detached(priority: .utility) {
            let found = await look()
            await stills.close()
            return found
        }
        return await withTaskCancellationHandler { await search.value } onCancel: {
            search.cancel()
            // Not when the picture it waits for has come.
            stills.stop()
        }
    }

    private func showCredits(_ credits: SharedCredits) {
        // The same ones again don't fit either.
        guard filmCredits.refused.map(credits.isSame) != true else { return }
        filmCredits.shown = credits
        pictureSkipIntervals = FilmCredits.segments(of: credits, duration: time.duration, isEpisode: activeMeta?.isSeries == true)
    }

    // MARK: The database

    /// Somebody may have this very file's credits already: then nothing is looked for, unless by a newer rule.
    private func lookUpCredits(_ meta: NuvioMeta, _ episode: (season: Int, episode: Int)?) {
        guard !filmCredits.isDone, !filmCredits.isLookedUp, filmCredits.lookup == nil, let pictures = filmCredits.pictures else { return }
        let duration = pictures.duration, size = playingFileSize, tracks = fileTracks, name = SharedOpenings.nameHash(effectiveFilename)
        // The size can come a moment later; without it the tracks have to do.
        guard (size ?? 0) > 0 || (tracks != nil && time.current >= 10) else { return }
        let mayBeAnime = mayPlayAnime, ids = episode.map { animeEpisodeIDs(season: $0.season, episode: $0.episode) } ?? []
        filmCredits.lookup = Task(priority: .utility) { [weak self] in
            var known: SharedOpenings.File?, ending: HeardOpening?
            let place = if let episode {
                await Self.databaseEpisode(anime: ids, imdbID: Self.imdbID(of: meta), season: episode.season, episode: episode.episode)
            } else { await Self.databaseFilm(meta, mayBeAnime: mayBeAnime) }
            if let film = place {
                let ofThisFile = { @Sendable (shared: SharedOpenings) in
                    shared.file(season: film.season, episode: film.episode, size: size, duration: duration, tracks: tracks, name: name)
                }
                // What those with an account say goes first.
                for kind in SharedOpenings.Kind.allCases where known == nil {
                    let shared = await OpeningDatabase.shared.shared(film.show, by: kind) { ofThisFile($0).map { $0.credits != nil || $0.wrongCredits != nil || $0.endingSeen == true } ?? false }
                    let file = shared.flatMap(ofThisFile)
                    if ending == nil, file?.endingSeen == true { ending = file?.ending }
                    known = file.flatMap { $0.credits != nil || $0.wrongCredits != nil ? $0 : nil }
                }
                // Set by hand they aren't the rule's (`lookUpMarks`).
                if known?.byHand?.keys.contains(where: { $0 != "opening" }) == true { known = nil }
            }
            guard !Task.isCancelled, let self, self.filmCredits.pictures === pictures else { return }
            (self.filmCredits.lookup, self.filmCredits.isLookedUp, self.filmCredits.seenEnding) = (nil, true, ending)
            if let wrong = known?.wrongCredits {
                if self.filmCredits.refused == nil { self.filmCredits.refused = wrong }
                if wrong.isRecent { self.filmCredits.isDone = true }
            } else if let credits = known?.credits {
                self.showCredits(credits)
                if credits.isRecent { self.filmCredits.isDone = true }
            }
        }
    }

    /// The row in the player's Options: nil without credits, true when they were refused. An episode's are its ending.
    var areCreditsRefused: Bool? {
        // Where the viewer has set them there is nothing to refuse.
        guard activeMeta?.isSeries != true, !markedSkipIntervals.contains(where: \.isOfEnding) else { return nil }
        if !pictureSkipIntervals.isEmpty || goodSharedMarks.contains(where: \.isOfEnding) { return false }
        return hasRefusedCredits || wrongSkipIntervals.contains(where: \.isByHand) ? true : nil
    }

    private var hasRefusedCredits: Bool { pictureSkipIntervals.isEmpty && filmCredits.refused?.parts.isEmpty == false }

    /// The picture told this episode's ending, and the viewer said it isn't there.
    var hasRefusedEnding: Bool { activeMeta?.isSeries == true && hasRefusedCredits }

    /// The viewer says that the credits aren't there. The button is gone, and what another source or a newer rule says
    /// takes its place. Said once more, it is taken back.
    func refuseCredits() {
        if activeMeta?.isSeries != true, refuseSharedCredits() { return }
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
            forgetEnding()
            // An older rule's from the database: this one may do better.
            if !wrong.isRecent, filmCredits.task == nil,
               FilmCreditsStore.load().entry(film: pictures.film, duration: pictures.duration)?.found?.isRecent != true { filmCredits.isDone = false }
            shareCredits(wrong, areWrong: true, refused: refusal)
            updateSkipIntervalState()
            let isAnother = skipSegments.contains { $0.isMovieCredits || $0.isEnding }
            if activeMeta?.isSeries == true { showPlayerToast(isAnother ? "Another time for the ending is used" : "The ending is gone") }
            else { showPlayerToast(isAnother ? "Another time for the credits is used" : "The credits are gone") }
        } else if let back = filmCredits.refused {
            filmCredits.refused = nil
            remember(nil)
            showCredits(back)
            shareCredits(back, areBack: true)
            updateSkipIntervalState()
            showPlayerToast(activeMeta?.isSeries == true ? "The ending is back" : "The credits are back")
        }
    }

    /// For everybody else who will play this file, unless sharing is turned off.
    private func shareCredits(_ credits: SharedCredits, areWrong: Bool = false, areBack: Bool = false, refused: OpeningContribution.Refusal? = nil) {
        guard activeMeta?.isSeries != true else {
            filmCredits.news = (areWrong ? nil : credits, areWrong ? credits : nil, areWrong ? filmCredits.pictures?.summary(near: refused?.start ?? 0) : nil)
            refusals.removeAll { $0.source == FilmCredits.provider }
            if let refused { refusals.append(refused) }
            return
        }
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
