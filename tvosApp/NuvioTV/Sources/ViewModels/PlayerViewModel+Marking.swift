import Foundation
import UIKit

/// The viewer sets the opening, the recap, the ending, a film's credits or a scene in them by hand.
struct SkipMarking: Equatable {
    enum What: Hashable { case opening, recap, ending, scene }
    enum Step: Equatable { case choose, start, end, check, trying }

    static let provider = "you"
    /// Set by hand by another viewer, with a GitHub account and without one.
    static let sharedProvider = "by-hand", anonymousProvider = "by-hand-anonymous"
    /// Two times this near are the same: nobody stops at the very same second.
    static let sameTimes: Double = 3
    /// Shorter is no opening, no recap, no ending and no scene.
    static let shortest = 5
    /// Whether an opening may still come, or be just over. Later the button would only stand there in every episode without one.
    static func isOpeningNear(at time: Double, of duration: Double) -> Bool {
        time < max(duration / 2, min(OpeningSound.listenSeconds + 5 * 60, duration * 0.8))
    }

    /// Seconds of one jump, the widest first.
    static let jumps = [300, 60, 30, 20, 10, 1]

    let isFilm: Bool
    let duration: Double
    /// Where playback stood, and whether it ran.
    var place: Double
    var wasPlaying: Bool
    /// The time when the player's panel was opened: nearer to where the song began.
    let noticed: Double
    /// Set on the phone, while the video goes on. The TV shows only what is tried.
    var isOnPhone = false
    /// Its end had come, so it waits.
    var isVideoWaiting = false
    var isOnTV: Bool { !isOnPhone || step == .trying }
    var what: What = .ending
    var step: Step = .choose
    var jump = 10
    var start = 0
    /// nil is the end of the video.
    var end: Int?
    /// The end isn't known, only so many seconds after the beginning, and moves with it until it is set.
    var usual: Int?
    /// The ending a scene is in, with the scenes already known there.
    var ending: (from: Int, to: Int)?
    var scenes: [HeardOpening] = []

    static func == (a: Self, b: Self) -> Bool {
        (a.what, a.step, a.jump, a.start, a.end, a.place) == (b.what, b.step, b.jump, b.start, b.end, b.place)
    }

    var last: Int { max(0, Int(duration) - 1) }
    /// The second whose picture is looked at.
    var shown: Int { step == .end ? end ?? last : start }
    private var range: ClosedRange<Int> { ending.map { $0.from...max($0.from, min($0.to, last)) } ?? 0...last }

    /// What the Skip button goes by then: around a scene the ending has two parts.
    var intervals: [SkipInterval] {
        let to = end.map(Double.init) ?? duration
        if what == .opening || what == .recap {
            return [SkipInterval(startTime: Double(start), endTime: to, type: what == .recap ? "recap" : "intro", provider: Self.provider)]
        }
        let whole = what == .scene ? (Double(ending?.from ?? 0), Double(ending?.to ?? last)) : (Double(start), to)
        let inside = (what == .scene ? scenes.filter { $0.end <= Double(start) || $0.start >= to } + [HeardOpening(start: Double(start), end: to)] : scenes)
            .filter { $0.start > whole.0 && $0.start < whole.1 }.sorted { $0.start < $1.start }
        var parts: [FilmCredits.Part] = [], from = whole.0
        for scene in inside {
            parts.append(.init(start: from, end: scene.start))
            from = scene.end
        }
        // Nothing worth skipping after the last scene.
        if whole.1 - from >= Double(Self.shortest) { parts.append(.init(start: from, end: whole.1)) }
        return Self.endings(parts.map { HeardOpening(start: $0.start, end: $0.end) }, isFilm: isFilm, by: Self.provider)
    }

    /// The parts of an ending or of a film's credits. After the last part of an ending comes the next episode.
    static func endings(_ parts: [HeardOpening], isFilm: Bool, by provider: String) -> [SkipInterval] {
        parts.enumerated().map { index, part in
            SkipInterval(
                startTime: part.start, endTime: part.end,
                type: isFilm ? "movie-credits" : index == parts.count - 1 ? "outro" : SkipInterval.creditsBeforeSceneType, provider: provider
            )
        }
    }

    mutating func move(by seconds: Int) {
        switch step {
        case .start:
            start = min(max(range.lowerBound, start + seconds), range.upperBound - Self.shortest)
        case .end:
            if end == nil, seconds >= 0 { return }
            usual = nil
            let moved = (end ?? last + 1) + seconds
            // Past the last second is the end of the video.
            end = moved > last && what == .ending ? nil : min(max(start + Self.shortest, moved), range.upperBound)
        case .choose, .check, .trying:
            break
        }
    }

    /// A wider jump or a finer one.
    mutating func changeJump(isWider: Bool) {
        guard let index = Self.jumps.firstIndex(of: jump) else { return }
        jump = Self.jumps[min(max(0, index + (isWider ? -1 : 1)), Self.jumps.count - 1)]
    }

    /// To this very second.
    mutating func move(to second: Int) {
        move(by: second - (step == .end ? end ?? last + 1 : start))
    }

    /// The end of the video again, after another one was looked for.
    mutating func endWithVideo() {
        if step == .end, what == .ending { (end, usual) = (nil, nil) }
    }

    /// - Parameter all: the times known of it by now, the first one first.
    mutating func choose(_ what: What, knowing all: [SkipInterval]) {
        let place = noticed, scenes = what == .opening || what == .recap ? [] : zip(all, all.dropFirst()).map { HeardOpening(start: $0.endTime, end: $1.startTime) }
        if what == .scene, all.isEmpty { return }
        (self.what, step, jump, self.scenes, ending, end) = (what, .start, 10, scenes, nil, nil)
        usual = nil
        switch what {
        case .opening, .recap:
            let isNear = place > 5 && place < min(900, duration * 0.4), usual = what == .recap ? 60 : 90
            start = Int(all.first?.startTime ?? (isNear ? place : 0))
            end = Int(all.first?.endTime ?? Double(start + usual))
            if all.isEmpty { self.usual = usual }
        case .ending:
            let isNear = place > duration * 0.75
            start = min(Int(all.first?.startTime ?? (isNear ? place : max(0, duration - (isFilm ? 480 : 120)))), last - 10)
            if let known = all.last, !known.reachesEnd(of: duration) { end = Int(known.endTime) }
        case .scene:
            guard let first = all.first, let known = all.last else { return }
            let (from, to) = (Int(first.startTime), Int(known.endTime))
            ending = (from, to)
            start = scenes.first.map { Int($0.start) } ?? (Int(place) > from && Int(place) < to - 10 ? Int(place) : min(from + 30, to - 10))
            end = scenes.first.map { Int($0.end) } ?? min(start + 30, min(to, last))
            if scenes.isEmpty { usual = 30 }
        }
    }

    /// Sets what is shown. The jump stays as the viewer chose it: single seconds are chosen with down.
    mutating func select() {
        switch step {
        case .start:
            if let end = usual.map({ start + $0 }) ?? end { self.end = min(max(end, start + Self.shortest), ending?.to ?? last) }
            step = .end
        case .end:
            step = .check
        case .choose, .check, .trying:
            break
        }
    }

    mutating func goBack() {
        step = step == .start ? .choose : step == .end ? .start : .end
    }

    /// The button's name, by what is missing. Most episodes have no recap, so that one is only named beside the opening.
    static func offer(of what: What, isFilm: Bool, hasRecap: Bool) -> String {
        if what == .opening {
            return hasRecap ? L10n.string("player_mark_offer_opening", fallback: "Mark Opening") : L10n.string("player_mark_offer_opening_recap", fallback: "Mark Opening or Recap")
        }
        return isFilm ? L10n.string("player_mark_offer_credits", fallback: "Mark Credits") : L10n.string("player_mark_offer_ending", fallback: "Mark Ending")
    }

    /// For the rows: "41:02–44:58 · Sound", or that nothing is known.
    static func detail(of what: What, knowing all: [SkipInterval], isFilm: Bool, isSeasonWithout: Bool, isEpisodeWithout: Bool) -> String {
        guard let first = all.first, let last = all.last else {
            if what == .opening, isSeasonWithout { return L10n.string("player_mark_none_in_season", fallback: "None in this season") }
            if what == .opening, isEpisodeWithout { return L10n.string("player_mark_none_in_episode", fallback: "None in this episode") }
            guard what == .scene else { return L10n.string("player_mark_not_found", fallback: "Not found") }
            return isFilm ? L10n.string("player_mark_credits_first", fallback: "Mark the credits first") : L10n.string("player_mark_ending_first", fallback: "Mark the ending first")
        }
        if what == .scene {
            let scenes = zip(all, all.dropFirst()).map { "\(PlayerTime.formatted(time: $0.endTime))–\(PlayerTime.formatted(time: $1.startTime))" }
            return scenes.isEmpty ? L10n.string("tvos_common_none", fallback: "None") : scenes.joined(separator: ", ")
        }
        return ["\(PlayerTime.formatted(time: first.startTime))–\(PlayerTime.formatted(time: last.endTime))", first.sourceLabel].compactMap { $0 }.joined(separator: " · ")
    }
}

/// What was marked, by the title and the length of its file.
enum SkipMarks {
    /// Where another viewer's times are that don't fit it, and the viewer's own that were removed.
    static func refused(_ file: String) -> String { file + ":refused" }

    private static let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "SkipMarks.plist")

    static func load() -> [String: [SkipInterval]] {
        (try? Data(contentsOf: url)).flatMap { try? PropertyListDecoder().decode([String: [SkipInterval]].self, from: $0) } ?? [:]
    }

    static func save(_ marks: [SkipInterval], for file: String) {
        var all = load()
        all[file] = marks.isEmpty ? nil : marks
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? encoder.encode(all).write(to: url, options: .atomic)
    }
}

/// Seasons and episodes the viewer says have no opening. Nuvio only stops offering to mark one there: whatever finds
/// openings goes on.
enum WithoutOpening {
    private static let key = "nuvio.tv.skip.withoutOpening", most = 1000

    static func load(from defaults: UserDefaults = .standard) -> [String] { defaults.stringArray(forKey: key) ?? [] }

    static func set(_ isWithout: Bool, for place: String, in defaults: UserDefaults = .standard) {
        let others = load(from: defaults).filter { $0 != place }
        defaults.set(Array((isWithout ? others + [place] : others).suffix(most)), forKey: key)
    }
}

extension SkipInterval {
    /// An opening for an opening, a recap for a recap, an ending or credits for either of them.
    func isSameSong(as other: SkipInterval) -> Bool {
        (isIntro && other.isIntro) || (isRecap && other.isRecap) || (isOfEnding && other.isOfEnding)
    }

    var isOfEnding: Bool { isEnding || isMovieCredits || type == Self.creditsBeforeSceneType }

    /// Another viewer set it.
    var isByHand: Bool { [SkipMarking.sharedProvider, SkipMarking.anonymousProvider].contains(provider) }
}

extension PlayerViewModel {
    private var markedFile: String? {
        guard let meta = activeMeta, time.duration > 60 else { return nil }
        let numbers = activeEpisodeNumbers.map { ":\($0.season):\($0.episode)" } ?? ""
        return "\(meta.id)\(numbers):\(Int(time.duration))"
    }

    /// Another title has other marks.
    func takeMarks() {
        let file = markedFile
        guard file != marksFile else { return }
        forgetMarks()
        marksFile = file
        let without = WithoutOpening.load()
        isSeasonWithoutOpening = placeOfOpening(ofSeason: true).map(without.contains) ?? false
        isEpisodeWithoutOpening = placeOfOpening(ofSeason: false).map(without.contains) ?? false
        guard let file else { return }
        let kept = SkipMarks.load()
        markedSkipIntervals = kept[file] ?? []
        // What others set by hand and the viewer said doesn't fit, when this file played before.
        let refused = kept[SkipMarks.refused(file)] ?? []
        takenBackMarks = refused.filter { !$0.isByHand }
        if refused.contains(where: \.isByHand) { wrongSkipIntervals += refused.filter(\.isByHand) }
    }

    func forgetMarks() {
        dropMarking()
        marksLookup?.cancel()
        (marksLookup, marksFile, areMarksLookedUp, takenBackMarks, isWithoutOpeningByOthers) = (nil, nil, false, [], false)
        if !markedSkipIntervals.isEmpty { markedSkipIntervals = [] }
        if !sharedMarks.isEmpty { sharedMarks = [] }
    }

    // MARK: The database

    /// Without those the viewer said don't fit: with one part all of an ending goes.
    var goodSharedMarks: [SkipInterval] {
        sharedMarks.filter { mark in
            !sharedMarks.contains { one in
                one.isSameSong(as: mark) && (wrongSkipIntervals + takenBackMarks).contains { $0.isSameSong(as: one) && OpeningSound.hasSameTimes($0, one) }
            }
        }
    }

    /// Set by hand, there is nothing left to look for.
    var isEndingMarked: Bool { markedSkipIntervals.contains(where: \.isOfEnding) || goodSharedMarks.contains(where: \.isOfEnding) }

    /// Another viewer may have set the times of this very file by hand. Those with an account go first.
    func lookUpMarks() {
        guard marksFile != nil, marksLookup == nil, !areMarksLookedUp, let meta = activeMeta else { return }
        let settings = ProfileSettings.current, isFilm = isMarkingFilm, numbers = activeEpisodeNumbers
        guard !isLiveStream, !isStandalonePlaybackSession, isFilm ? FilmCredits.isEnabled(in: settings) : OpeningSound.isEnabled(in: settings) else {
            areMarksLookedUp = true
            return
        }
        let duration = time.duration, size = playingFileSize, tracks = fileTracks, name = SharedOpenings.nameHash(effectiveFilename)
        // The size can come a moment later; without it the tracks have to do.
        guard (size ?? 0) > 0 || (tracks != nil && time.current >= 10) else { return }
        let mayBeAnime = mayPlayAnime, ids = numbers.map { animeEpisodeIDs(season: $0.season, episode: $0.episode) } ?? []
        marksLookup = Task(priority: .utility) { [weak self] in
            var marks: [SkipInterval] = [], isWithoutOpening = false
            if let place = await Self.databasePlace(meta, numbers, anime: ids, mayBeAnime: mayBeAnime) {
                let both = await OpeningDatabase.shared.both(place.show, season: isFilm ? nil : place.season)
                for (kind, shared) in both {
                    let file = shared.file(season: place.season, episode: place.episode, size: size, duration: duration, tracks: tracks, name: name)
                    let more = file?.marks(isFilm: isFilm, by: kind) ?? []
                    marks += more.filter { one in !marks.contains { $0.isSameSong(as: one) } }
                }
                isWithoutOpening = !isFilm && SharedOpenings.isWithoutOpening(season: place.season, episode: place.episode, in: both.map(\.shared))
            }
            guard !Task.isCancelled, let self else { return }
            (self.marksLookup, self.areMarksLookedUp, self.isWithoutOpeningByOthers) = (nil, true, isWithoutOpening)
            guard !marks.isEmpty else { return }
            self.sharedMarks = marks
            self.updateSkipIntervalState()
        }
    }

    nonisolated static func databasePlace(
        _ meta: NuvioMeta, _ numbers: (season: Int, episode: Int)?, anime ids: [String], mayBeAnime: Bool
    ) async -> OpeningEpisode? {
        guard let numbers else { return await databaseFilm(meta, mayBeAnime: mayBeAnime) }
        return await databaseEpisode(anime: ids, imdbID: imdbID(of: meta), season: numbers.season, episode: numbers.episode)
    }

    /// The Options row of a film: what another viewer set doesn't fit, or does after all. False when it isn't about that.
    func refuseSharedCredits() -> Bool {
        if let mark = goodSharedMarks.first(where: \.isOfEnding) {
            let place = time.current
            refuse(goodSharedMarks.first { $0.isOfEnding && place < $0.endTime } ?? mark)
            return true
        }
        guard wrongSkipIntervals.contains(where: \.isByHand) else { return false }
        wrongSkipIntervals.removeAll(where: \.isByHand)
        keepRefusedMarks()
        showPlayerToast("The credits are back")
        updateSkipIntervalState()
        return true
    }

    /// For the next time this file plays.
    func keepRefusedMarks() {
        marksFile.map { SkipMarks.save(wrongSkipIntervals.filter(\.isByHand) + takenBackMarks, for: SkipMarks.refused($0)) }
    }

    /// The database still has for a while what the viewer has just taken back. That isn't a voice against anybody.
    private func forgetShared(like removed: [SkipInterval]) {
        takenBackMarks = takenBackMarks.filter { one in !removed.contains { $0.isSameSong(as: one) } } + removed
        keepRefusedMarks()
    }

    /// For everybody else who will play this file, unless sharing is off: by "opening", "recap", "ending" or a film's "credits".
    /// Without parts what was said before is taken back. `refused` is what was there instead.
    private func shareMarks(_ marks: [String: [SkipInterval]], refused: OpeningContribution.Refusal? = nil) -> Bool {
        let profile = ProfileSettings.activeProfileScope, duration = time.duration, numbers = activeEpisodeNumbers
        guard !marks.isEmpty, OpeningShare.isEnabled(in: ProfileSettings.current), OpeningShare.way(of: profile) != nil,
              let meta = activeMeta, !isStandalonePlaybackSession, !isLiveStream else { return false }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let shown = numbers ?? (OpeningFilm.numbers.season, OpeningFilm.numbers.episode)
        var known = ["season": "\(shown.season)", "episode": "\(shown.episode)"]
        known["imdb"] = Self.imdbID(of: meta)
        known["tmdb"] = meta.tmdbId.map(String.init)
        let round = { (seconds: Double) in (seconds * 100).rounded() / 100 }
        let byHand = marks.mapValues { $0.map { HeardOpening(start: round($0.startTime), end: round(min($0.endTime, duration))) } }
        let (size, tracks, nameHash, mayBeAnime) = (playingFileSize, fileTracks, SharedOpenings.nameHash(effectiveFilename), mayPlayAnime)
        let language = audioTracks.first(where: \.isSelected).map(\.language).flatMap { $0.isEmpty ? nil : $0 }
        let ids = numbers.map { animeEpisodeIDs(season: $0.season, episode: $0.episode) } ?? []
        Task.detached(priority: .utility) { [known] in
            guard let place = await Self.databasePlace(meta, numbers, anime: ids, mayBeAnime: mayBeAnime) else { return }
            let animeIDs: [String: String] = if let malID = place.malID {
                await OpeningContribution.animeIDs(malID: malID, episode: place.episode)
            } else { [:] }
            await OpeningShare.of(profile).add(OpeningContribution(
                app: version, show: place.show, season: place.season, episode: place.episode, ids: known.merging(animeIDs) { own, _ in own },
                title: meta.name, size: size, duration: duration, tracks: tracks, nameHash: nameHash, audioLanguage: language,
                refused: refused.map { [$0] }, byHand: byHand
            ))

        }
        return true
    }

    /// Whether anything can be marked in the video that plays.
    var canMark: Bool {
        activeEngineKind == .aether && aetherController != nil && !isLiveStream && !isStandalonePlaybackSession && time.duration > 300 && activeMeta != nil
    }

    var isMarkingFilm: Bool { activeMeta?.isSeries != true && activeEpisodeNumbers == nil }

    /// Where Themeprint is on, the player's controls offer to mark what nobody found. Not while it is still being looked for.
    func lookWhatIsUnfound() {
        var all: [SkipMarking.What] = []
        if ProfileSettings.current.object(forKey: SettingsKey.offerMarking) as? Bool ?? true, canMark, isSkipLookupOver, areMarksLookedUp {
            if !isMarkingFilm, !isSeasonWithoutOpening, !isEpisodeWithoutOpening, !isWithoutOpeningByOthers, hasEpisodeWithOpening, times(of: .opening).isEmpty, SkipMarking.isOpeningNear(at: time.current, of: time.duration),
               hasOpeningToCompare == false || time.current >= OpeningSound.listenSeconds { all.append(.opening) }
            if isCreditsSearchOver, times(of: .ending).isEmpty { all.append(.ending) }
        }
        guard all != unfound else { return }
        unfound = all
        // An opening is near then. The credits aren't, so their button waits for the controls.
        guard all.contains(.opening), !didAnnounceMark, status == .playing else { return }
        (didAnnounceMark, isMarkAnnounced) = (true, true)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            self?.isMarkAnnounced = false
        }
    }

    /// In the Skip button's place, with the player's controls and for a while when the opening wasn't found.
    var showMarkCard: Bool {
        !unfound.isEmpty && !showSkipSegmentCard && (showControls || isMarkAnnounced)
            && !showSettingsPanel && !showScenePanel && !isSceneDetailVisible && !postPlayState.isVisible && sidePanel == nil
    }

    var unfoundLabel: String { SkipMarking.offer(of: unfound.first ?? .ending, isFilm: isMarkingFilm, hasRecap: !times(of: .recap).isEmpty) }

    /// The Skip button's times of the opening or the recap, or of the ending with all its parts.
    private func times(of what: SkipMarking.What) -> [SkipInterval] {
        skipSegments.filter {
            switch what {
            case .opening: $0.isIntro
            case .recap: $0.isRecap
            case .ending, .scene: $0.isOfEnding
            }
        }.sorted { $0.startTime < $1.startTime }
    }

    func markDetail(of what: SkipMarking.What) -> String {
        SkipMarking.detail(of: what, knowing: times(of: what), isFilm: isMarkingFilm, isSeasonWithout: isSeasonWithoutOpening, isEpisodeWithout: isEpisodeWithoutOpening)
    }

    var canMarkScene: Bool { !times(of: .scene).isEmpty }

    /// From the player's options, or from the held Skip button with what that one skips.
    func startMarking(_ what: SkipMarking.What = .ending, onPhone: Bool = false) {
        guard canMark, let controller = aetherController else { return }
        dropMarking()
        let wasPlaying = status == .playing
        // `time` stands still while the player's panel is open.
        var made = SkipMarking(isFilm: isMarkingFilm, duration: time.duration, place: clock.position, wasPlaying: wasPlaying, noticed: time.current)
        made.what = what
        made.isOnPhone = onPhone
        made.start = min(Int(made.noticed), made.last)
        if wasPlaying, !onPhone { pause() }
        marking = made
        if !onPhone { showSettingsPanel = true }
        let pictures = MarkingPictures()
        markingPictures = pictures
        lookAtMark()
        Task { [weak self] in
            // Beside a video that goes on only where the link has enough to spare.
            guard let stills = await controller.makeCreditsStills(isSparing: onPhone && wasPlaying && !controller.hasPlentyLoaded) else { return }
            guard self?.markingPictures === pictures else { return await stills.close() }
            pictures.use(stills)
        }
    }

    func chooseMark(_ what: SkipMarking.What) {
        guard var made = marking, made.step == .choose else { return }
        made.choose(what, knowing: times(of: what))
        marking = made
        lookAtMark()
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

    /// So many jumps to the side.
    func moveMark(by jumps: Int) { changeMarking { $0.move(by: jumps * $0.jump) } }

    func moveMark(to second: Int) { changeMarking { $0.move(to: second) } }

    func setMarkingJump(_ jump: Int) { changeMarking { if SkipMarking.jumps.contains(jump) { $0.jump = jump } } }

    func markToTheEnd() { changeMarking { $0.endWithVideo() } }

    func changeMarkingJump(isWider: Bool) { changeMarking { if $0.step == .start || $0.step == .end { $0.changeJump(isWider: isWider) } } }

    func markingSelect() {
        changeMarking { $0.select() }
    }

    /// Back goes one step back, and from the first one away.
    func markingBack() {
        guard let made = marking else { return }
        if made.step == .choose { return endMarking() }
        if made.step == .trying {
            markingTask?.cancel()
            return
        }
        changeMarking { $0.goBack() }
    }

    func changeMark() { changeMarking { $0.step = .start } }

    /// Three seconds before it, the jump, and three seconds after it.
    func tryMark() {
        guard var made = marking, made.step == .check else { return }
        if made.isOnPhone {
            // The video went on meanwhile, and goes on from here once it was tried.
            (made.place, made.wasPlaying) = (clock.position, status == .playing)
            if sidePanel != nil { closeSidePanel() }
            showSettingsPanel = true
        }
        made.step = .trying
        marking = made
        markingTask = Task { [weak self] in
            await self?.playMark(made)
            guard let self, self.marking?.step == .trying else { return }
            self.markingNote = nil
            if made.isOnPhone { self.goOn(after: made) } else if self.status == .playing { self.pause() }
            self.marking?.step = .check
        }
    }

    private func playMark(_ made: SkipMarking) async {
        func wait(until place: Double) async {
            let limit = Date() + 12
            while !Task.isCancelled, Date() < limit, clock.position < place { try? await Task.sleep(for: .milliseconds(50)) }
        }
        for part in made.intervals {
            guard !Task.isCancelled else { return }
            if clock.position < part.startTime - 4 || clock.position > part.startTime { seek(to: max(0, part.startTime - 3), exact: true) }
            markingNote = L10n.format("player_mark_trying", fallback: "Trying it: jumps at %@", PlayerTime.formatted(time: part.startTime))
            play()
            await wait(until: part.startTime)
            guard !Task.isCancelled else { return }
            if part.reachesEnd(of: made.duration) {
                // To the very end would start the next episode.
                pause()
                markingNote = made.isFilm ? L10n.string("player_mark_trying_movie_ends", fallback: "Here the movie ends") : L10n.string("player_mark_trying_next_episode", fallback: "Here the next episode comes")
                try? await Task.sleep(for: .seconds(2.5))
                return
            }
            seek(to: part.endTime, exact: true)
            markingNote = L10n.format("player_mark_trying_jumped", fallback: "Jumped to %@", PlayerTime.formatted(time: part.endTime))
            await wait(until: part.endTime + 3)
        }
    }

    func saveMark() {
        guard let made = marking else { return }
        let all = made.intervals
        guard let first = all.first, let last = all.last else { return }
        // What was there instead was wrong, unless it differs by a moment or only by a scene.
        let before = times(of: made.what).filter { $0.provider != SkipMarking.provider }
        let refused = before.first.flatMap { one -> OpeningContribution.Refusal? in
            guard let end = before.last?.endTime, abs(one.startTime - first.startTime) > SkipMarking.sameTimes || abs(end - last.endTime) > SkipMarking.sameTimes else { return nil }
            return .init(one, at: made.noticed, engine: activeEngineKind.rawValue)
        }
        markedSkipIntervals = markedSkipIntervals.filter { !$0.isSameSong(as: first) } + all
        takenBackMarks.removeAll { $0.isSameSong(as: first) }
        marksFile.map { SkipMarks.save(markedSkipIntervals, for: $0) }
        // Then it has one after all.
        if made.what == .opening {
            if isSeasonWithoutOpening { setWithoutOpening(false, ofSeason: true) }
            if isEpisodeWithoutOpening { setWithoutOpening(false, ofSeason: false) }
        }
        endMarking()
        let saved = shareMarks([markKind(of: first): all], refused: refused)
            ? L10n.string("player_mark_saved_shared", fallback: "Saved and shared") : L10n.string("tvos_settings_plugin_settings_saved", fallback: "Saved")
        Task {
            let isLearned = switch made.what {
            case .opening: await learnMarkedOpening(goingOnAt: made.isOnPhone ? clock.position : made.place)
            // No other episode has the same one.
            case .recap: false
            // Music that goes on after a scene would lead past that scene, so it teaches nothing.
            case .ending, .scene: !made.isFilm && all.count == 1 && canHear(.ending)
            }
            showPlayerToast(isLearned ? saved + " · " + L10n.string("player_mark_next_by_sound", fallback: "The next episodes are searched by its sound") : saved, durationSeconds: 4)
        }
    }

    /// By Nuvio's own numbers.
    private func placeOfOpening(ofSeason: Bool) -> String? {
        guard let meta = activeMeta, let numbers = activeEpisodeNumbers else { return nil }
        return "\(meta.id):\(numbers.season)" + (ofSeason ? "" : ":\(numbers.episode)")
    }

    /// Where no opening is known, the viewer can say that the season or only this episode has none, or that it has one
    /// after all. Of a season without any there is nothing to say about an episode.
    func canSayWithoutOpening(ofSeason: Bool) -> Bool {
        guard activeEpisodeNumbers != nil else { return false }
        if ofSeason { return isSeasonWithoutOpening || times(of: .opening).isEmpty }
        return !isSeasonWithoutOpening && (isEpisodeWithoutOpening || times(of: .opening).isEmpty)
    }

    func sayWithoutOpening(ofSeason: Bool) {
        let isWithout = !(ofSeason ? isSeasonWithoutOpening : isEpisodeWithoutOpening)
        setWithoutOpening(isWithout, ofSeason: ofSeason)
        endMarking()
        lookWhatIsUnfound()
        let said = ofSeason ? L10n.string("player_mark_without_opening_saved", fallback: "Nuvio won’t offer to mark an opening in this season any more")
            : L10n.string("player_mark_without_opening_episode_saved", fallback: "Nuvio won’t offer to mark an opening in this episode any more")
        showPlayerToast(isWithout ? said : L10n.string("tvos_settings_plugin_settings_saved", fallback: "Saved"), durationSeconds: 4)
    }

    /// With sharing on, the database hears it too. It has one voice of each viewer for a season, so every episode counts as the
    /// first when it is about the season.
    private func setWithoutOpening(_ isWithout: Bool, ofSeason: Bool) {
        guard let said = placeOfOpening(ofSeason: ofSeason), let meta = activeMeta, let numbers = activeEpisodeNumbers else { return }
        if ofSeason { isSeasonWithoutOpening = isWithout } else { isEpisodeWithoutOpening = isWithout }
        WithoutOpening.set(isWithout, for: said)
        let profile = ProfileSettings.activeProfileScope, duration = time.duration, mayBeAnime = mayPlayAnime
        guard OpeningShare.isEnabled(in: ProfileSettings.current), OpeningShare.way(of: profile) != nil else { return }
        let ids = animeEpisodeIDs(season: numbers.season, episode: numbers.episode)
        var known = ["season": "\(numbers.season)"]
        known["imdb"] = Self.imdbID(of: meta)
        known["tmdb"] = meta.tmdbId.map(String.init)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        Task.detached(priority: .utility) { [known] in
            guard let place = await Self.databasePlace(meta, numbers, anime: ids, mayBeAnime: mayBeAnime) else { return }
            var said = OpeningContribution(
                app: version, show: place.show, season: place.season, episode: ofSeason ? 1 : place.episode, ids: known, title: meta.name, duration: duration
            )
            if ofSeason { said.without = isWithout ? ["opening"] : [] } else { said.withoutEpisode = isWithout ? ["opening"] : [] }
            await OpeningShare.of(profile).add(said)
        }
    }

    /// What the database calls it.
    private func markKind(of interval: SkipInterval) -> String {
        interval.isIntro ? "opening" : interval.isRecap ? "recap" : isMarkingFilm ? "credits" : "ending"
    }

    /// The viewer takes back what was marked: what Nuvio found is good again.
    func removeMark(like interval: SkipInterval) {
        let removed = markedSkipIntervals.filter { $0.isSameSong(as: interval) }
        markedSkipIntervals.removeAll { $0.isSameSong(as: interval) }
        marksFile.map { SkipMarks.save(markedSkipIntervals, for: $0) }
        _ = shareMarks([markKind(of: interval): []])
        forgetShared(like: removed)
        removed.first(where: \.isIntro).map(forgetMarkedOpening)
        removed.first(where: \.isRecap).map(forgetFoundBySound)
        showPlayerToast(L10n.string("player_mark_removed", fallback: "Your times are gone"))
        updateSkipIntervalState()
    }

    func removeAllMarks() {
        let removed = markedSkipIntervals
        _ = shareMarks(Dictionary(removed.map { (markKind(of: $0), []) }) { one, _ in one })
        markedSkipIntervals = []
        forgetShared(like: removed)
        removed.first(where: \.isIntro).map(forgetMarkedOpening)
        removed.first(where: \.isRecap).map(forgetFoundBySound)
        marksFile.map { SkipMarks.save([], for: $0) }
        endMarking()
        showPlayerToast(L10n.string("player_mark_removed", fallback: "Your times are gone"))
    }

    func endMarking() {
        guard let made = marking else { return }
        dropMarking()
        if made.isOnTV { goOn(after: made) } else if made.isVideoWaiting, status == .paused { play() }
    }

    /// Back to the video as it was.
    private func goOn(after made: SkipMarking) {
        showSettingsPanel = false
        if abs(clock.position - made.place) > 1 { seek(to: made.place, exact: true) }
        if made.wasPlaying { play() } else if status == .playing { pause() }
        hideControls()
    }

    /// Its video is over, or it begins anew.
    func dropMarking() {
        guard let made = marking else { return }
        if made.isOnTV { showSettingsPanel = false }
        markingTask?.cancel()
        (markingTask, markingNote, marking) = (nil, nil, nil)
        markingPictures?.close()
        markingPictures = nil
    }

    /// The phone's viewer still looks for the end: the next episode would take the pictures away.
    func waitForMarking() {
        guard let made = marking, !made.isOnTV, status == .playing, time.duration - clock.position < 2.5 else { return }
        marking?.isVideoWaiting = true
        pause()
        showPlayerToast(L10n.string("phone_marking_pauses", fallback: "Paused: a time is being marked on the phone"))
    }
}

/// The pictures of single seconds: the one looked at first, then those beside it.
@MainActor
final class MarkingPictures: ObservableObject {
    /// This many on each side.
    static let around = 3

    @Published private(set) var pictures: [Int: CGImage] = [:]
    private var stills: CreditsStills?
    private var wanted = 0, apart = 1, last = 0
    private var failed: Set<Int> = []
    /// Only the keyframe near that second so far: it comes quickly, the exact picture takes its place.
    private var rough: Set<Int> = []
    /// No keyframe came for these, so the exact picture is tried at once.
    private var missed: Set<Int> = []
    private var worker: Task<Void, Never>?
    private var isClosed = false

    func use(_ stills: CreditsStills) {
        self.stills = stills
        work()
    }

    func want(_ second: Int, every apart: Int, last: Int) {
        (wanted, self.apart, self.last) = (second, apart, last)
        if pictures.count > 48 {
            let near = pictures.keys.sorted { abs($0 - second) < abs($1 - second) }.prefix(24)
            pictures = pictures.filter { near.contains($0.key) }
            rough.formIntersection(near)
        }
        work()
    }

    /// With wide jumps something is shown at every place first. Single seconds have the same keyframe, which would mislead.
    private var next: (second: Int, isExact: Bool)? {
        let near = ([0] + (1...Self.around).flatMap { [$0, -$0] }).map { wanted + $0 * apart }.filter { $0 >= 0 && $0 <= last && !failed.contains($0) }
        if apart >= 10, let second = near.first(where: { pictures[$0] == nil && !missed.contains($0) }) { return (second, false) }
        return near.first { pictures[$0] == nil || rough.contains($0) }.map { ($0, true) }
    }

    private func work() {
        guard worker == nil, !isClosed, let stills else { return }
        worker = Task { [weak self] in
            while let self, !self.isClosed, let (second, isExact) = self.next {
                let picture = await stills.picture(at: Double(second), isExact: isExact, width: 960)
                if let picture {
                    self.pictures[second] = picture.image
                    if isExact { self.rough.remove(second) } else { self.rough.insert(second) }
                } else if isExact {
                    // The keyframe stays when there is one.
                    self.rough.remove(second)
                    if self.pictures[second] == nil { self.failed.insert(second) }
                } else {
                    self.missed.insert(second)
                }
            }
            self?.worker = nil
        }
    }

    func close() {
        isClosed = true
        let stills = stills
        self.stills = nil
        stills?.stop()
        Task { [worker] in
            await worker?.value
            await stills?.close()
        }
    }
}
