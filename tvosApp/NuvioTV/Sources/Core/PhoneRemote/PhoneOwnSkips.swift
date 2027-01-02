import AetherEngine
import Foundation

/// What a phone that plays by itself skips: the openings, recaps, endings and credits, whoever knows them, and those the
/// viewer sets by hand on it. The rules are those of the television's player.
extension PhoneOwn {
    /// As on the television: the chapters of the file, what is told online, what was measured on this very file here or by
    /// others, what somebody set by hand. An episode's opening and ending that nobody knows are looked for by their sound.
    func lookUpSkips(of open: Film, _ contents: SecondScreenCopy.Contents) {
        skipping?.cancel()
        let settings = ProfileSettings.current, meta = open.meta, episode = open.episode, duration = contents.durationSeconds, number = open.number
        guard settings.object(forKey: SettingsKey.skipIntroEnabled) as? Bool ?? true else { return }
        let imdb = PlayerViewModel.imdbID(of: meta), mayBeAnime = OpeningSound.mayBeAnime(meta)
        film?.chapters = PlaybackChapters.chapters(from: contents.chapters.map { ($0.id, $0.name, $0.startSeconds, $0.durationSeconds) }, totalDuration: duration)
        if duration > 60 {
            let file = "\(meta.id)\(episode.map { ":\($0.season):\($0.episode)" } ?? ""):\(Int(duration))", kept = SkipMarks.load()
            film?.marked = kept[file] ?? []
            film?.refused = kept[SkipMarks.refused(file)] ?? []
            // Seen in the picture when the television played it.
            let title = "\(meta.id)\(episode.map { ":\($0.season):\($0.episode)" } ?? "")"
            if let credits = FilmCreditsStore.load().entry(film: title, duration: duration), let found = credits.found, credits.refused.map(found.isSame) != true {
                film?.seen = FilmCredits.segments(of: found, duration: duration, isEpisode: meta.isSeries)
            }
        }
        settleSkips()
        skipping = Task(priority: .utility) {
            await find()
            guard !Task.isCancelled, film?.number == number else { return }
            film?.isLookedUp = true
            PhoneRemote.shared.tell(self)
        }
        @MainActor func find() async {
            /// Nil once something else plays.
            @MainActor func change(_ change: (inout Film) -> Void) -> Bool {
                guard !Task.isCancelled, film?.number == number, film != nil else { return false }
                change(&film!)
                settleSkips()
                return true
            }
            let told = await IntroDBSkipService.shared.intervals(
                imdbId: imdb, season: episode?.season, episode: episode?.episode, duration: duration, isMovie: !meta.isSeries)
            guard change({ $0.told = told }), duration >= 60 else { return }
            let numbers = meta.isSeries ? episode.map { ($0.season, $0.episode) } : OpeningFilm.numbers
            guard let (season, part) = numbers, season > 0 else { return }
            let tracks = FileTracks(audio: contents.audioTracks.map { $0.language ?? "" }, subtitles: contents.subtitleTracks.map { $0.language ?? "" })
            let name = SharedOpenings.nameHash(open.stream.filename), size = contents.sizeBytes
            @MainActor func take(_ file: SharedOpenings.File?, by provider: String, kind: SharedOpenings.Kind?) -> Bool {
                guard let file else { return change { _ in } }
                return change { film in
                    let marks = kind.map { file.marks(isFilm: !meta.isSeries, by: $0) } ?? []
                    film.marked += marks.filter { one in !film.marked.contains { $0.isSameSong(as: one) } }
                    var found = [OpeningSound.told(file.opening, isIntro: true, duration: duration, by: provider), OpeningSound.told(file.ending, isIntro: false, duration: duration, by: provider),
                                 OpeningSound.toldRecap(file.recap, duration: duration, by: provider)].compactMap { $0 }
                    if !meta.isSeries, let credits = file.credits { found = SkipMarking.endings(credits.parts, isFilm: true, by: provider) }
                    film.heard += found.filter { one in !film.heard.contains { OpeningSound.isSameKind($0, one) } }
                    for (type, all) in [("intro", file.wrongOpenings), ("outro", file.wrongEndings)] {
                        film.refused += (all ?? []).map { SkipInterval(startTime: $0.start, endTime: $0.end, type: type, provider: provider) }
                    }
                }
            }
            let own = await OpeningDatabase.shared.own(meta.id).file(season: season, episode: part, size: size, duration: duration, tracks: tracks, name: name)
            guard take(own, by: OpeningSound.keptProvider, kind: nil) else { return }
            let ids = mayBeAnime ? [episode?.id, imdb.map { "\($0):\(season):\(part)" }].compactMap { $0 } : []
            let place = meta.isSeries ? await PlayerViewModel.databaseEpisode(anime: ids, imdbID: imdb, season: season, episode: part)
                : await PlayerViewModel.databaseFilm(meta, mayBeAnime: mayBeAnime)
            if let place {
                for kind in SharedOpenings.Kind.allCases {
                    let file = await OpeningDatabase.shared.shared(place.show, by: kind)?.file(
                        season: place.season, episode: place.episode, size: size, duration: duration, tracks: tracks, name: name)
                    guard take(file, by: kind.provider, kind: kind) else { return }
                }
                if meta.isSeries {
                    let both = await OpeningDatabase.shared.both(place.show, season: place.season).map(\.shared)
                    guard change({ $0.isWithoutOpeningByOthers = SharedOpenings.isWithoutOpening(season: place.season, episode: place.episode, in: both) }) else { return }
                }
            }
            guard meta.isSeries, OpeningSound.isEnabled(in: settings) else { return }
            await listen(in: open, contents, season: season, episode: part, ids: ids, imdb: imdb)
        }
    }

    func settleSkips() {
        guard let open = film else { return }
        func good(_ all: [SkipInterval]) -> [SkipInterval] {
            all.filter { one in !open.refused.contains { OpeningSound.isSameKind($0, one) && OpeningSound.hasSameTimes($0, one) } }
        }
        let found = OpeningSound.merged(
            sound: good(open.heard),
            others: PlaybackChapters.merged(
                introDB: good(open.told), chapters: good(PlaybackChapters.skipIntervals(from: open.chapters, isEpisode: open.episode != nil)), chapterList: open.chapters),
            chapterList: open.chapters)
        let marked = open.marked.filter { mark in !open.refused.contains { $0.isSameSong(as: mark) && OpeningSound.hasSameTimes($0, mark) } }
        let told = found.filter { one in !marked.contains { $0.isSameSong(as: one) } } + marked
        // The picture is asked last.
        film?.skips = told + (told.contains(where: \.isOfEnding) ? [] : good(open.seen))
    }

    /// The songs that are known already, in samples of the whole episode. The television hears the rest as it plays, but the
    /// sound of this video never comes by here.
    private func listen(in open: Film, _ contents: SecondScreenCopy.Contents, season: Int, episode: Int, ids: [String], imdb: String?) async {
        let meta = open.meta, number = open.number, duration = contents.durationSeconds
        guard let track = open.audio ?? contents.audioTracks.first(where: \.isDefault)?.id ?? contents.audioTracks.first?.id else { return }
        var sampler: AudioSampler?
        defer { sampler?.close() }
        for isOpening in [true, false] {
            @MainActor func isWanted(_ place: Double?) -> Bool {
                guard !Task.isCancelled, let film, film.number == number else { return false }
                return film.skips.filter { isOpening ? $0.isIntro : OpeningSound.isEnding($0) }.allSatisfy(OpeningSound.isDoubtful)
                    && place.map { $0 > film.place - OpeningSamples.keyframeDistance } ?? true
            }
            guard isWanted(nil) else { continue }
            let songs = await PlayerViewModel.knownSongs(isOpening ? .opening : .ending, show: meta.id, season: season, episode: episode, ids: ids, imdbID: imdb)
            let unsure = isOpening ? await PlayerViewModel.unsureSongs(show: meta.id, season: season, episode: episode) : []
            guard !songs.isEmpty || !unsure.isEmpty, isWanted(nil), let film else { continue }
            let seconds = (songs + unsure).compactMap { $0.opening.map { $0.end - $0.start } }.min() ?? 90
            let stretch: ClosedRange<Double>
            if isOpening {
                let end = min(OpeningSound.listenSeconds, duration)
                stretch = min(film.place, end)...end
            } else {
                guard let ending = OpeningSound.endingStretch(ofDuration: duration) else { continue }
                stretch = ending
            }
            let others = isOpening ? songs.filter { $0.episode > 0 }.compactMap { $0.opening.map { ($0.start + $0.end) / 2 } } : []
            let hints = OpeningSamples.chapterHints(in: film.chapters, stretch: stretch, songSeconds: seconds, isOpening: isOpening, duration: duration)
            guard let address = open.aside else { return }
            let reader = sampler ?? AetherEngine.makeAudioSampler(url: address, headers: open.headers, audioTrack: track)
            sampler = reader
            let refused = film.refused.filter { isOpening ? $0.isIntro : $0.isEnding }.map { HeardOpening(start: $0.startTime, end: $0.endTime) }
            let found = await OpeningSamples.find(
                songs, unsure: unsure, in: episode, at: OpeningSamples.places(in: stretch, songSeconds: seconds, likely: hints + others, fromTheEnd: !isOpening), refused: refused,
                wants: { isWanted($0) }, sample: { await reader.sample(at: $0, length: OpeningSamples.seconds) },
                isRight: { isOpening || OpeningSound.ending(start: $0.start, end: $0.end, duration: duration) != nil })
            guard isWanted(nil), let heard = OpeningSound.told(found?.heard.opening, isIntro: isOpening, duration: duration, by: OpeningSound.provider) else { continue }
            self.film?.heard.append(heard)
            settleSkips()
        }
    }

    // MARK: To the page

    /// Which of them its video is in the page sees by itself, to the very moment. `auto` ones it skips without being asked, once.
    var skipsOfPage: [[String: Any]] {
        guard let open = film else { return [] }
        let shift = open.copy.sourceShiftSeconds, settings = ProfileSettings.current
        return open.skips.filter { !$0.isPostCredits }.map { one in
            // To the very end would start the next episode at once.
            let to = min(one.endTime, max(0, open.length - 2))
            return [
                "a": max(0, one.startTime - shift - 0.35), "z": min(one.endTime - 1, to - 0.2) - shift, "to": to - shift,
                "n": one.label(), "s": byHand.button(for: one, of: self), "auto": Self.isSkippedUnasked(one, in: settings),
            ]
        }
    }

    static func isSkippedUnasked(_ one: SkipInterval, in settings: UserDefaults) -> Bool {
        guard !OpeningSound.isGuess(one) else { return false }
        if one.isIntro { return settings.bool(forKey: SettingsKey.autoSkipIntro) }
        if one.isRecap { return settings.bool(forKey: SettingsKey.autoSkipRecap) }
        // The picture may be a little off.
        guard one.provider != FilmCredits.provider else { return false }
        return one.isEnding && settings.bool(forKey: SettingsKey.autoSkipOutro) || one.isMovieCredits && settings.bool(forKey: SettingsKey.autoSkipMovieCredits)
    }
}

// MARK: By hand

extension PhoneOwn: SkipMarker {
    var didShutdown: Bool { film == nil }
    var canMark: Bool { film.map { $0.length > 300 } ?? false }
    var isMarkingFilm: Bool { film?.episode == nil && film?.meta.isSeries != true }
    var markedSkipIntervals: [SkipInterval] { film?.marked.filter { $0.provider == SkipMarking.provider } ?? [] }
    var pictureSkipIntervals: [SkipInterval] { film?.skips.filter { $0.provider == FilmCredits.provider } ?? [] }
    var skipsNow: SkipInterval? { film.flatMap { open in open.skips.first { !$0.isPostCredits && open.place >= $0.startTime - 2.5 && open.place < $0.endTime } } }

    func isThemeprintOn(for interval: SkipInterval) -> Bool {
        interval.isMovieCredits ? FilmCredits.isEnabled(in: ProfileSettings.current) : OpeningSound.isEnabled(in: ProfileSettings.current)
    }

    /// The same page as the television's, with the words the page needs to try the times by itself.
    var markState: [String: Any] {
        var state = byHand.state
        if state["p"] as? String == "trying" {
            state["off"] = film?.copy.sourceShiftSeconds ?? 0
            state["say"] = [
                L10n.string("player_mark_trying", fallback: "Trying it: jumps at %@"), L10n.string("player_mark_trying_jumped", fallback: "Jumped to %@"),
                isMarkingFilm ? L10n.string("player_mark_trying_movie_ends", fallback: "Here the movie ends") : L10n.string("player_mark_trying_next_episode", fallback: "Here the next episode comes"),
            ]
        }
        return state
    }

    private func times(of what: SkipMarking.What) -> [SkipInterval] {
        (film?.skips ?? []).filter {
            switch what {
            case .opening: $0.isIntro
            case .recap: $0.isRecap
            case .ending, .scene: $0.isOfEnding
            }
        }.sorted { $0.startTime < $1.startTime }
    }

    var canMarkScene: Bool { !times(of: .scene).isEmpty }

    func markDetail(of what: SkipMarking.What) -> String {
        SkipMarking.detail(
            of: what, knowing: times(of: what), isFilm: isMarkingFilm, isSeasonWithout: isWithoutOpening(ofSeason: true), isEpisodeWithout: isWithoutOpening(ofSeason: false))
    }

    var unfound: [SkipMarking.What] {
        guard let open = film, canMark, open.isLookedUp, ProfileSettings.current.object(forKey: SettingsKey.offerMarking) as? Bool ?? true else { return [] }
        var all: [SkipMarking.What] = []
        if !isMarkingFilm, OpeningSound.isEnabled(in: ProfileSettings.current), !isWithoutOpening(ofSeason: true), !isWithoutOpening(ofSeason: false), !open.isWithoutOpeningByOthers,
           times(of: .opening).isEmpty, SkipMarking.isOpeningNear(at: open.place, of: open.length) { all.append(.opening) }
        if times(of: .ending).isEmpty { all.append(.ending) }
        return all
    }

    var unfoundLabel: String { SkipMarking.offer(of: unfound.first ?? .ending, isFilm: isMarkingFilm, hasRecap: !times(of: .recap).isEmpty) }

    // MARK: Setting them

    func startMarking(_ what: SkipMarking.What, onPhone: Bool) {
        guard let open = film, canMark else { return }
        dropMarking()
        var made = SkipMarking(isFilm: isMarkingFilm, duration: open.length, place: open.place, wasPlaying: open.plays, noticed: open.place)
        (made.what, made.isOnPhone) = (what, true)
        made.start = min(Int(made.noticed), made.last)
        marking = made
        let pictures = MarkingPictures()
        markingPictures = pictures
        lookAtMark()
        pictures.use(open.url.isFileURL ? CreditsStills(extractor: FrameExtractor(url: open.url)) : CreditsStills(from: open.aside ?? open.url, headers: open.headers, isSparing: open.plays))
    }

    private func lookAtMark() {
        guard let made = marking else { return }
        markingPictures?.want(made.shown, every: made.step == .check ? 1 : made.jump, last: made.last)
    }

    private func changeMarking(_ change: (inout SkipMarking) -> Void) {
        guard var made = marking else { return }
        change(&made)
        guard made != marking else { return }
        marking = made
        lookAtMark()
    }

    func chooseMark(_ what: SkipMarking.What) { changeMarking { if $0.step == .choose { $0.choose(what, knowing: times(of: what)) } } }
    func moveMark(to second: Int) { changeMarking { $0.move(to: second) } }
    func setMarkingJump(_ jump: Int) { changeMarking { if SkipMarking.jumps.contains(jump) { $0.jump = jump } } }
    func markToTheEnd() { changeMarking { $0.endWithVideo() } }
    func markingSelect() { changeMarking { $0.select() } }
    func changeMark() { changeMarking { $0.step = .start } }

    func markingBack() {
        guard let made = marking else { return }
        if made.step == .choose { return endMarking() }
        if made.step == .trying { marking?.step = .check } else { changeMarking { $0.goBack() } }
    }

    /// The page has the video, so the page jumps in it, and says when it is done.
    func tryMark() { if marking?.step == .check { marking?.step = .trying } }

    func endMarking() {
        let waits = marking?.isVideoWaiting == true
        dropMarking()
        byHand.changed()
        if waits { end() }
    }

    func dropMarking() {
        markingPictures?.close()
        (marking, markingNote, markingPictures) = (nil, nil, nil)
    }

    func saveMark() {
        guard let made = marking, let open = film, let first = made.intervals.first, let last = made.intervals.last else { return }
        let all = made.intervals, before = times(of: made.what).filter { $0.provider != SkipMarking.provider }
        // What was there instead was wrong, unless it differs by a moment or only by a scene.
        let refused = before.first.flatMap { one -> OpeningContribution.Refusal? in
            guard let end = before.last?.endTime, abs(one.startTime - first.startTime) > SkipMarking.sameTimes || abs(end - last.endTime) > SkipMarking.sameTimes else { return nil }
            return .init(one, at: made.noticed, engine: Self.engine)
        }
        film?.marked = open.marked.filter { !$0.isSameSong(as: first) } + all
        film?.refused.removeAll { $0.provider == SkipMarking.provider && $0.isSameSong(as: first) }
        keepMarks()
        if made.what == .opening {
            for ofSeason in [true, false] where isWithoutOpening(ofSeason: ofSeason) { setWithoutOpening(false, ofSeason: ofSeason) }
        }
        let isShared = contribute { [kind = markKind(of: first), parts = Self.parts(all, of: open.length)] in
            $0.byHand = [kind: parts]
            $0.refused = refused.map { [$0] }
        }
        settleSkips()
        endMarking()
        PhoneRemote.shared.tell(self, isShared ? L10n.string("player_mark_saved_shared", fallback: "Saved and shared") : L10n.string("tvos_settings_plugin_settings_saved", fallback: "Saved"))
    }

    func removeAllMarks() {
        takeBack(markedSkipIntervals)
        endMarking()
    }

    /// What was found before is good again.
    private func takeBack(_ removed: [SkipInterval]) {
        guard !removed.isEmpty else { return }
        film?.marked.removeAll { one in one.provider == SkipMarking.provider && removed.contains { $0.isSameSong(as: one) } }
        // The database still has them for a while. That isn't a voice against anybody.
        film?.refused.removeAll { one in one.provider == SkipMarking.provider && removed.contains { $0.isSameSong(as: one) } }
        film?.refused += removed
        keepMarks()
        let kinds = Set(removed.map(markKind))
        _ = contribute { $0.byHand = Dictionary(uniqueKeysWithValues: kinds.map { ($0, []) }) }
        settleSkips()
        PhoneRemote.shared.tell(self, L10n.string("player_mark_removed", fallback: "Your times are gone"))
    }

    private var markedFile: String? {
        guard let open = film, open.length > 60 else { return nil }
        return "\(open.meta.id)\(open.episode.map { ":\($0.season):\($0.episode)" } ?? ""):\(Int(open.length))"
    }

    /// For the next time this file plays, here or on the television.
    private func keepMarks() {
        guard let file = markedFile, let open = film else { return }
        SkipMarks.save(markedSkipIntervals, for: file)
        SkipMarks.save(open.refused.filter { $0.isByHand || $0.provider == SkipMarking.provider }, for: SkipMarks.refused(file))
    }

    private func markKind(of one: SkipInterval) -> String { one.isIntro ? "opening" : one.isRecap ? "recap" : isMarkingFilm ? "credits" : "ending" }

    private static func parts(_ all: [SkipInterval], of duration: Double) -> [HeardOpening] {
        let round = { (seconds: Double) in (seconds * 100).rounded() / 100 }
        return all.map { HeardOpening(start: round($0.startTime), end: round(min($0.endTime, duration))) }
    }

    // MARK: What doesn't fit

    func segment(_ kind: PlaybackChapters.Kind) -> SkipInterval? { film?.skips.first { kind == .opening ? $0.isIntro : $0.isEnding } }

    func isRefused(_ kind: PlaybackChapters.Kind) -> Bool? {
        guard let open = film, open.episode != nil else { return nil }
        if segment(kind) != nil { return false }
        return open.refused.contains { $0.provider != SkipMarking.provider && (kind == .opening ? $0.isIntro : $0.isEnding) } ? true : nil
    }

    var areCreditsRefused: Bool? {
        guard let open = film, open.episode == nil, !markedSkipIntervals.contains(where: \.isOfEnding) else { return nil }
        if open.skips.contains(where: { $0.isOfEnding && ($0.isByHand || $0.provider == FilmCredits.provider) }) { return false }
        return open.refused.contains { $0.isByHand || $0.provider == FilmCredits.provider } ? true : nil
    }

    func refuseActiveInterval(_ other: SkipInterval?) { if let other { refuse(other) } }

    func refuse(_ kind: PlaybackChapters.Kind) {
        if let wrong = segment(kind) { return refuse(wrong) }
        bringBack(kind == .opening ? "opening" : "ending") { kind == .opening ? $0.isIntro : $0.isOfEnding }
    }

    func refuseCredits() {
        if let wrong = film?.skips.first(where: \.isOfEnding) { return refuse(wrong) }
        bringBack("credits") { $0.isOfEnding }
    }

    private func refuse(_ wrong: SkipInterval) {
        guard let open = film else { return }
        if wrong.provider == SkipMarking.provider { return takeBack(markedSkipIntervals.filter { $0.isSameSong(as: wrong) }) }
        // With one part all of an ending goes.
        film?.refused += open.skips.filter { $0.provider == wrong.provider && $0.isSameSong(as: wrong) }
        film?.refusals.append(.init(wrong, at: open.place, engine: Self.engine))
        if wrong.isByHand { keepMarks() }
        settleSkips()
        let isAnother = film?.skips.contains { $0.isSameSong(as: wrong) } == true
        PhoneRemote.shared.tell(self, isAnother ? "Another time for the \(wrong.kindName) is used" : "The \(wrong.kindName) \(wrong.isMovieCredits ? "are" : "is") gone")
    }

    private func bringBack(_ name: String, _ isMeant: (SkipInterval) -> Bool) {
        film?.refused.removeAll { $0.provider != SkipMarking.provider && isMeant($0) }
        film?.refusals.removeAll { $0.kind == name }
        keepMarks()
        settleSkips()
        PhoneRemote.shared.tell(self, "The \(name) \(name == "credits" ? "are" : "is") back")
    }

    // MARK: No opening

    private func placeOfOpening(ofSeason: Bool) -> String? {
        film.flatMap { open in open.episode.map { "\(open.meta.id):\($0.season)" + (ofSeason ? "" : ":\($0.episode)") } }
    }

    func isWithoutOpening(ofSeason: Bool) -> Bool { placeOfOpening(ofSeason: ofSeason).map { WithoutOpening.load().contains($0) } ?? false }

    func canSayWithoutOpening(ofSeason: Bool) -> Bool {
        guard film?.episode != nil else { return false }
        if ofSeason { return isWithoutOpening(ofSeason: true) || times(of: .opening).isEmpty }
        return !isWithoutOpening(ofSeason: true) && (isWithoutOpening(ofSeason: false) || times(of: .opening).isEmpty)
    }

    func sayWithoutOpening(ofSeason: Bool) {
        let isWithout = !isWithoutOpening(ofSeason: ofSeason)
        setWithoutOpening(isWithout, ofSeason: ofSeason)
        endMarking()
        let said = ofSeason ? L10n.string("player_mark_without_opening_saved", fallback: "Nuvio won’t offer to mark an opening in this season any more")
            : L10n.string("player_mark_without_opening_episode_saved", fallback: "Nuvio won’t offer to mark an opening in this episode any more")
        PhoneRemote.shared.tell(self, isWithout ? said : L10n.string("tvos_settings_plugin_settings_saved", fallback: "Saved"))
    }

    private func setWithoutOpening(_ isWithout: Bool, ofSeason: Bool) {
        guard let place = placeOfOpening(ofSeason: ofSeason) else { return }
        WithoutOpening.set(isWithout, for: place)
        _ = contribute(isAboutSeason: ofSeason) { if ofSeason { $0.without = isWithout ? ["opening"] : [] } else { $0.withoutEpisode = isWithout ? ["opening"] : [] } }
    }

    // MARK: For everybody else

    private static let engine = "aether"

    /// What was refused goes once the video is over.
    func shareRefusals() {
        guard let all = film?.refusals, !all.isEmpty else { return }
        film?.refusals = []
        _ = contribute { $0.refused = all }
    }

    /// Where sharing is on in its profile, as from the television's player.
    private func contribute(isAboutSeason: Bool = false, _ change: @escaping @Sendable (inout OpeningContribution) -> Void) -> Bool {
        let settings = ProfileSettings.current, scope = ProfileSettings.activeProfileScope
        guard let open = film, open.length >= 60, let contents = open.copy.contents, OpeningShare.isEnabled(in: settings), OpeningShare.way(of: scope) != nil else { return false }
        let meta = open.meta, numbers = open.episode.map { ($0.season, $0.episode) }, imdb = PlayerViewModel.imdbID(of: meta), mayBeAnime = OpeningSound.mayBeAnime(meta)
        var known = ["season": "\(numbers?.0 ?? OpeningFilm.numbers.season)"]
        if !isAboutSeason { known["episode"] = "\(numbers?.1 ?? OpeningFilm.numbers.episode)" }
        known["imdb"] = imdb
        known["tmdb"] = meta.tmdbId.map(String.init)
        let ids = mayBeAnime ? [open.episode?.id, numbers.flatMap { part in imdb.map { "\($0):\(part.0):\(part.1)" } }].compactMap { $0 } : []
        let tracks = FileTracks(audio: contents.audioTracks.map { $0.language ?? "" }, subtitles: contents.subtitleTracks.map { $0.language ?? "" })
        let size = contents.sizeBytes, duration = open.length, name = SharedOpenings.nameHash(open.stream.filename)
        let language = contents.audioTracks.first { $0.id == open.audio }?.language
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        Task.detached(priority: .utility) { [known] in
            guard let place = await PlayerViewModel.databasePlace(meta, numbers.map { (season: $0.0, episode: $0.1) }, anime: ids, mayBeAnime: mayBeAnime) else { return }
            let anime: [String: String] = if let malID = place.malID, !isAboutSeason { await OpeningContribution.animeIDs(malID: malID, episode: place.episode) } else { [:] }
            var said = OpeningContribution(
                app: version, show: place.show, season: place.season, episode: isAboutSeason ? 1 : place.episode, ids: known.merging(anime) { own, _ in own }, title: meta.name,
                size: isAboutSeason ? nil : size, duration: duration, tracks: isAboutSeason ? nil : tracks, nameHash: isAboutSeason ? nil : name, audioLanguage: isAboutSeason ? nil : language)
            change(&said)
            await OpeningShare.of(scope).add(said)
        }
        return true
    }
}
