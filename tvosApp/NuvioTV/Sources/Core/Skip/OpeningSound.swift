import AVFAudio
import AetherEngine
import CryptoKit
import Foundation
import os
import ShazamKit

/// Where an opening is, in seconds of the player's sound (`AudioTapBuffer.sourceTime`).
struct HeardOpening: Codable, Equatable, Sendable {
    var start: Double
    var end: Double

    func isSame(as other: HeardOpening) -> Bool {
        abs(start - other.start) < OpeningSound.sameTimes && abs(end - other.end) < OpeningSound.sameTimes
    }
}

/// Openings and endings by their sound, without anybody having marked them: an anime's from
/// AnimeThemes, any other series' opening from the season's other episodes.
enum OpeningSound {
    static let provider = "sound"
    /// Like an episode whose opening only IntroDB or another viewer told: that may be off.
    static let unsureProvider = "sound-unsure"
    /// Recognized in this very file before.
    static let keptProvider = "kept"
    /// Another viewer's, for the very same file.
    static let sharedProvider = "shared"
    /// The same from one who shares without an account.
    static let anonymousProvider = "shared-anonymous"
    /// More bits a second than any disc plays.
    private static let fastestFile = 150_000_000.0

    /// What an add-on says about how big the file is, unless that is the whole pack's size.
    static func fileSize(told size: Int64?, duration: Double) -> Int64? {
        size.flatMap { Double($0) * 8 > duration * fastestFile ? nil : $0 }
    }

    /// Openings later than this are not looked for.
    static let listenSeconds: Double = 15 * 60
    /// Less of the opening than this isn't worth a skip.
    static let shortestSkip: Double = 5
    /// Two episodes that only sound the same for a shorter time may share something else.
    static let shortestRepeat: Double = 30
    /// The part of an episode its ending is looked for in, from the end…
    static let endingStretch: Double = 8 * 60
    /// …and of a film, whose credits go on after the song.
    static let endingStretchOfFilm: Double = 15 * 60
    /// The most that may follow it (a scene, a preview). The same song earlier than that is
    /// a part of the story.
    static let longestAfterEnding: Double = 5 * 60
    /// From this length on it is a film, which ends with a whole song and not with 90 seconds of it.
    static let shortestFilm: Double = 40 * 60
    static let longestEndingOfFilm: Double = 8 * 60
    /// How far past an opening that may be off the real one is still looked for.
    static let mayBeOff: Double = 2 * 60
    /// Times closer than this are the same.
    static let sameTimes: Double = 2
    /// An opening that may be shorter here is skipped as it is heard. In between, more of it is loaded.
    static let betweenSkips: TimeInterval = 2

    /// On unless turned off, by its own switch or by Skip Intro, which looks nothing up when it is off.
    static func isEnabled(in settings: UserDefaults) -> Bool {
        let isOn = { (key: String) in settings.object(forKey: key) as? Bool ?? true }
        return isOn(SettingsKey.skipIntroEnabled) && isOn(SettingsKey.openingBySound)
    }

    /// Whether the rest of the file may be read over a second connection for them. Off unless turned on.
    static func readsAhead(in settings: UserDefaults) -> Bool {
        isEnabled(in: settings) && settings.bool(forKey: SettingsKey.openingAhead)
    }

    /// A time guessed from the season's other episodes, not measured on this one.
    static func isGuess(_ interval: SkipInterval) -> Bool { interval.provider == "introdb-season" }

    /// Who is believed when two tell another time. The file's own chapters and Plex's markers most,
    /// then the song itself heard in this file, then another viewer's times of it, those with a GitHub
    /// account before those without one, and last IntroDB's and Anime Skip's, which may come from another release.
    private static func trust(_ interval: SkipInterval) -> Int {
        switch interval.provider {
        case "introdb-season": 0
        case unsureProvider: 1
        case "introdb", "animeskip": 2
        case anonymousProvider: 3
        case sharedProvider: 4
        case provider, keptProvider: 5
        default: 6
        }
    }

    /// Measured on this very file, so there is nothing to look for.
    static func isSure(_ interval: SkipInterval) -> Bool { trust(interval) >= 5 }

    /// Told for another release, by nobody in particular or only guessed, so worth looking for in this file.
    static func isDoubtful(_ interval: SkipInterval) -> Bool { trust(interval) <= 3 }

    /// Maximum distance on each edge between a sound-measured segment and a container chapter
    /// for the segment to snap to the chapter's exact cut.
    static let chapterSnapMaxEdgeDelta: Double = 4
    /// Minimum shared fraction of the longer of the segment and the chapter when snapping.
    static let chapterSnapOverlap: Double = 0.85

    /// Aligns a sound- or file-measured opening/ending to a matching container chapter so skips
    /// land on exact chapter cuts instead of window-edge jitter. Leaves `unsureProvider` alone
    /// (another season's opening may still be finding its end) and never snaps to chapters named
    /// as another kind (Recap, Preview, or the opposite song).
    static func aligned(_ interval: SkipInterval, to chapters: [PlaybackChapter]) -> SkipInterval {
        guard !chapters.isEmpty, interval.isIntro || interval.isEnding, interval.provider != unsureProvider else { return interval }
        let length = interval.endTime - interval.startTime
        guard length > 0 else { return interval }
        let longest = interval.isIntro ? PlaybackChapters.maxOpeningSeconds : PlaybackChapters.maxEndingSeconds
        let opposite: PlaybackChapters.Kind = interval.isIntro ? .ending : .opening
        var best: (chapter: PlaybackChapter, error: Double)?
        for chapter in chapters where chapter.durationSeconds >= PlaybackChapters.minSegmentSeconds && chapter.durationSeconds <= longest {
            guard ChapterName.extra(chapter.name) == nil,
                  ChapterName(chapter.name)?.kind != opposite else { continue }
            let startDelta = abs(chapter.startSeconds - interval.startTime)
            let endDelta = abs(chapter.endSeconds - interval.endTime)
            guard startDelta <= chapterSnapMaxEdgeDelta, endDelta <= chapterSnapMaxEdgeDelta else { continue }
            let overlap = min(chapter.endSeconds, interval.endTime) - max(chapter.startSeconds, interval.startTime)
            guard overlap >= chapterSnapOverlap * max(length, chapter.durationSeconds) else { continue }
            let error = startDelta + endDelta
            if best.map({ error < $0.error }) ?? true {
                best = (chapter, error)
            }
        }
        guard let chapter = best?.chapter else { return interval }
        return SkipInterval(
            startTime: chapter.startSeconds, endTime: chapter.endSeconds,
            type: interval.type, provider: interval.provider
        )
    }

    /// What was recognized or shared takes the place of a segment of the same kind that is trusted less.
    static func merged(sound: [SkipInterval], others: [SkipInterval], chapterList: [PlaybackChapter] = []) -> [SkipInterval] {
        sound.reduce(others) { segments, found in
            let found = aligned(found, to: chapterList)
            guard !segments.contains(where: { isSameKind($0, found) && trust($0) >= trust(found) }) else { return segments }
            return (segments.filter { !isSameKind($0, found) } + [found]).sorted { $0.startTime < $1.startTime }
        }
    }

    /// The found segments with one more, unless a better one of its kind is there.
    static func adding(_ found: SkipInterval, to known: [SkipInterval]) -> [SkipInterval] {
        guard !known.contains(where: { isSameKind($0, found) && trust($0) > trust(found) }) else { return known }
        return known.filter { !isSameKind($0, found) } + [found]
    }

    static func hasSameTimes(_ a: SkipInterval, _ b: SkipInterval) -> Bool {
        abs(a.startTime - b.startTime) < sameTimes && abs(a.endTime - b.endTime) < sameTimes
    }

    /// Segments without those the viewer said don't fit: the next source that has one takes its
    /// place. `merge` puts the sources together, without the segments its argument refuses.
    static func segments(
        without wrong: [SkipInterval], merge: ((SkipInterval) -> Bool) -> [SkipInterval]
    ) -> [SkipInterval] {
        var refused: [SkipInterval] = []
        while true {
            let isRefused = { (one: SkipInterval) in
                refused.contains { $0.provider == one.provider && isSameKind($0, one) }
            }
            let segments = merge(isRefused)
            let isWrong = { (one: SkipInterval) in wrong.contains { isSameKind($0, one) && hasSameTimes($0, one) } }
            guard let next = segments.first(where: isWrong) else { return segments }
            guard !isRefused(next) else { return segments.filter { !isWrong($0) } }
            refused.append(next)
        }
    }

    static func isSameKind(_ a: SkipInterval, _ b: SkipInterval) -> Bool {
        a.isIntro == b.isIntro && isEnding(a) == isEnding(b) && (a.isIntro || isEnding(a) || a.type.lowercased() == b.type.lowercased())
    }

    static func isEnding(_ interval: SkipInterval) -> Bool {
        interval.isEnding || interval.type == SkipInterval.creditsBeforeSceneType
    }

    /// The ending measured on this very file, for the season's next episodes to know its music. Not one that goes on
    /// after a scene: the music would lead past that scene.
    static func measuredEnding(in segments: [SkipInterval], duration: Double) -> HeardOpening? {
        let endings = segments.filter(isEnding)
        guard endings.count == 1, let ending = endings.first, ending.isEnding, ending.provider != provider, isSure(ending),
              ending.endTime - ending.startTime >= shortestSkip,
              ending.endTime - ending.startTime <= longestEnding(ofDuration: duration) else { return nil }
        return HeardOpening(start: ending.startTime, end: min(ending.endTime, duration))
    }

    /// Whether nothing better than what is known of the file's ending can be heard.
    static func hasMarkedEnding(in segments: [SkipInterval]) -> Bool {
        segments.contains { isEnding($0) && $0.provider != provider && isSure($0) }
    }

    /// Worth looking up in the tables of anime, which have the last word. A catalog in another language
    /// says no more than "Animovaný", and some give no genres at all.
    static func mayBeAnime(_ meta: NuvioMeta) -> Bool {
        guard !meta.isAnime, !AnimeSource.isAnimeTitleID(meta.id), let genres = meta.genres, !genres.isEmpty else { return true }
        return genres.contains { genre in
            let word = genre.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
            return word.hasPrefix("anim") || ["мульт", "аним", "アニメ", "애니", "动画", "動畫", "rajzfilm", "tecknat", "tegnefilm", "çizgi"].contains { word.contains($0.folding(options: .diacriticInsensitive, locale: nil)) }
        }
    }

    /// When to listen for the ending, in the player's time; nil while the duration isn't known.
    static func endingStretch(ofDuration duration: Double) -> ClosedRange<Double>? {
        guard duration >= 60 else { return nil }
        return max(duration / 2, duration - (duration < shortestFilm ? endingStretch : endingStretchOfFilm))...duration
    }

    static func longestEnding(ofDuration duration: Double) -> Double {
        duration < shortestFilm ? PlaybackChapters.maxEndingSeconds : longestEndingOfFilm
    }

    /// The theme heard in that stretch, if it is where an ending is.
    static func ending(start: Double, end: Double, duration: Double) -> SkipInterval? {
        guard start >= duration / 2, end >= duration - longestAfterEnding, start < duration - shortestSkip,
              end - start <= longestEnding(ofDuration: duration) else { return nil }
        return SkipInterval(startTime: start, endTime: min(end, duration), type: "outro", provider: provider)
    }

    /// Times somebody told for this file, if an opening or an ending can be there: automatic skipping
    /// would take anybody's word for it.
    static func told(_ times: HeardOpening?, isIntro: Bool, duration: Double, by provider: String) -> SkipInterval? {
        guard let times, times.start >= 0, times.end <= duration + 1, times.end - times.start >= shortestSkip,
              times.end - times.start <= (isIntro ? PlaybackChapters.maxOpeningSeconds : longestEnding(ofDuration: duration)),
              isIntro ? times.start < max(listenSeconds, duration / 2) : ending(start: times.start, end: times.end, duration: duration) != nil
        else { return nil }
        return SkipInterval(
            startTime: times.start, endTime: min(times.end, duration), type: isIntro ? "intro" : "outro", provider: provider
        )
    }

    /// The same for a recap: in the first half, and as long as its chapters are.
    static func toldRecap(_ times: HeardOpening?, duration: Double, by provider: String) -> SkipInterval? {
        guard let times, times.start >= 0, times.end <= duration / 2,
              PlaybackChapters.extraSeconds.contains(times.end - times.start) else { return nil }
        return SkipInterval(startTime: times.start, endTime: times.end, type: "recap", provider: provider)
    }

    /// The opening somebody else marked in this episode, if it has an opening's length.
    static func marked(in segments: [SkipInterval]) -> SkipInterval? {
        segments.first {
            $0.isIntro && $0.provider != provider && trust($0) > 1
                && ($0.endTime - $0.startTime) >= shortestSkip
                && ($0.endTime - $0.startTime) <= PlaybackChapters.maxOpeningSeconds
        }
    }

    /// Whether the opening can still come at `position`, or be listened to for the next episodes.
    static func listensForOpening(at position: Double, segments: [SkipInterval]) -> Bool {
        guard let marked = marked(in: segments) else { return true }
        return position < marked.endTime + (isSure(marked) ? 0 : mayBeOff)
    }

    /// Where else the season's opening may be known from, the nearest season first. Specials have none.
    /// A download knows only its own season's episodes and the one after them (`DownloadItem.episodes`),
    /// so the seasons before are tried without being listed. Ten of them: some shows number theirs by year.
    static func otherSeasons(than season: Int, in seasons: [Int]) -> [Int] {
        let before = max(1, season - 10)..<max(1, season)
        return Set(seasons).union(before).filter { $0 > 0 && $0 != season }.sorted { (abs($0 - season), $0) < (abs($1 - season), $1) }
    }

    /// What the next episodes should learn: chapters and Plex are cut on this very file, while
    /// IntroDB's times may come from another release, so the sound goes before those.
    static func learned(
        _ heard: HeardEpisode, by basis: OpeningMatcher.Basis?, marked: HeardOpening?, isSure: Bool
    ) -> HeardEpisode {
        guard let marked else { return heard }
        let agrees = heard.opening.map { isSamePlace($0, marked) } ?? false
        var learned = heard
        if agrees { learned.sameIn = nil }
        if !isSure, basis.map({ $0 >= .paired }) == true || (agrees && basis == .repeated) { return learned }
        (learned.opening, learned.isUnsure, learned.sameIn, learned.isInherited) = (marked, isSure ? nil : true, nil, nil)
        if !agrees { learned.isNewSong = nil }
        return learned
    }

    /// Two that tell the same opening, if not to the second.
    static func isSamePlace(_ a: HeardOpening, _ b: HeardOpening) -> Bool {
        let shared = min(a.end, b.end) - max(a.start, b.start)
        return shared >= PlaybackChapters.alignmentOverlap * max(a.end - a.start, b.end - b.start)
    }
}

/// How the beginning of one episode sounded, to know the same opening in other episodes.
/// Only ShazamKit's signatures are kept (about 11 KB a minute); no sound can be made from them.
struct HeardEpisode: Codable, Equatable, Sendable {
    /// Sound without a gap, at most `OpeningListener.pieceSeconds` of it.
    struct Piece: Codable, Equatable, Sendable {
        let start: Double
        let duration: Double
        let signature: Data

        var end: Double { start + duration }
    }

    let episode: Int
    var pieces: [Piece] = []
    /// Nil while nothing has told where it is.
    var opening: HeardOpening?
    /// Only IntroDB or another viewer told where it is, or an episode like that did.
    var isUnsure: Bool?
    /// Two episodes told it together, and it's none of the season's ready-made ones: a dub's own song.
    var isNewSong: Bool?
    /// The episodes that told the opening only by sounding the same. Two of them can share a scene or
    /// a piece of music as well: nil once a third one has it too, and when something else told it.
    var sameIn: [Int]?
    /// Set only to compare with, never kept: another season may play a shorter cut of the same
    /// recording, so where it ends is measured and not taken over.
    var isOfAnotherSeason: Bool?
    /// Only another season told it so far, and this one may play more: nil once two of its episodes
    /// were compared past both ends.
    var isInherited: Bool?
    /// Set only to compare with, for the ending of a show without ready-made songs: every episode closes
    /// with the same studio jingles, so only the ending's beginning tells where it begins.
    var isToldByBeginning: Bool?
    /// The music of this ending was heard in another episode as well.
    var isAlike: Bool?
    /// Set only in memory for ready-made themes from another episode range of the same anime:
    /// lower priority than the episode's listed theme and never shared under this episode number.
    var isOtherEpisodeTheme: Bool?

    var hasSureOpening: Bool { opening != nil && isUnsure != true }
    /// Good enough for other viewers.
    var isCertain: Bool { hasSureOpening && sameIn == nil }

    /// Whether everything between the two times was heard.
    func covers(_ start: Double, _ end: Double) -> Bool {
        var reached = start
        for piece in pieces.sorted(by: { $0.start < $1.start }) where piece.end > reached {
            guard piece.start <= reached + 0.5 else { return false }
            reached = piece.end
            if reached >= end { return true }
        }
        return reached >= end
    }

    /// With what was heard of the same file before and is missing here.
    func filled(from before: HeardEpisode?) -> HeardEpisode {
        guard let before else { return self }
        var copy = self
        copy.pieces = (pieces + before.pieces.filter { !covers($0.start, $0.end) }).sorted { $0.start < $1.start }
        return copy
    }

    /// Seconds of the opening that were heard: what the next episodes are compared with.
    var heardOpeningSeconds: Double {
        guard let opening else { return 0 }
        return pieces.reduce(0) { $0 + max(0, min($1.end, opening.end) - max($1.start, opening.start)) }
    }

    /// Good enough for others: a part of the opening helps this Apple TV, but would take the place
    /// of a whole one in the database.
    var hasWholeOpening: Bool {
        guard let opening else { return false }
        return heardOpeningSeconds >= 0.9 * (opening.end - opening.start)
    }

    /// How the recap at `times` sounded: a part of it tells another release where all of it is. Nil when too little of it was heard.
    func recap(at times: HeardOpening) -> HeardEpisode? {
        var recap = HeardEpisode(episode: episode, pieces: pieces, opening: times).trimmed
        recap.pieces = Array(recap.pieces.sorted { $0.start < $1.start }.prefix(RecapMatcher.mostPieces))
        return recap.heardOpeningSeconds >= min(RecapMatcher.leastHeard, (times.end - times.start) / 2) ? recap : nil
    }

    /// Without the pieces the opening has no part in, once it is known.
    var trimmed: HeardEpisode {
        guard let opening else { return self }
        var copy = self
        copy.pieces = pieces.filter { $0.end > opening.start && $0.start < opening.end }
        return copy
    }
}

/// Tells an opening from the places where an episode sounds the same as another one.
struct OpeningMatcher {
    /// What is compared at once, and how often.
    static let window: Double = 3
    static let hop: Double = 1
    /// In noise, or while somebody talks, a longer piece is recognized where a window isn't: it begins
    /// that much earlier and ends with it.
    static let reach: Double = 3
    /// A window is still recognized with this much of the opening in it, which tells the edges.
    static let overlap: Double = 1
    /// Windows in a row before an opening another episode knows counts as found.
    static let hitsToKnow = 3
    /// …and before one that only two episodes told counts as heard in a third: a few seconds of the
    /// same music play in more places. Of a short opening it is most of it.
    static let hitsToProve: Double = 30
    /// The share of the windows that has to agree.
    static let mostHits = 0.6
    /// A longer silence between hits ends the stretch; speech over the music makes shorter ones.
    static let patience: Double = 6
    /// So much of an ending is its beginning, in seconds and as a share of it: the jingles come after that.
    static let beginning = (seconds: 25.0, share: 0.6)
    /// The player's sound arrives a few seconds late, so an opening right at the start is first
    /// heard from its middle. Heard this early, it is taken to have begun with the episode.
    static let lateStart: Double = 10
    /// Two episodes count as the same place when their times differ by the same amount.
    static let tolerance: Double = 0.35
    /// Some title sequences change in the middle from episode to episode, so what comes after it is
    /// that much earlier or later. The longest such middle…
    static let longestChange: Double = 15
    /// …the windows in a row that tell the part after it from music that only repeats…
    static let hitsToCorrect = 5
    /// …and the shortest part next to it, when nobody knows the opening yet.
    static let shortestPart: Double = 8

    /// The episode compared with (an index), and the time in it that sounds the same.
    struct Hit: Equatable {
        let episode: Int
        let time: Double
        /// How much earlier the piece begins that was recognized: what sounds the same may be over by now, and a few
        /// notes are enough. It tells that something goes on, not that it is there.
        var reach: Double = 0
    }

    /// What a finding stands on, the weakest first.
    enum Basis: Int, Comparable {
        /// Another season's opening that has begun here, or a part of it: where it ends isn't known yet.
        case guessed
        /// An episode whose own opening isn't sure.
        case unsure
        /// Two episodes that sound the same: mostly the opening, but it can be a scene played again.
        case repeated
        /// What two episodes told, heard in another one.
        case paired
        /// All of another season's opening, heard here too. This season may play more of it, which its
        /// next episode tells.
        case inherited
        case known

        static func < (a: Basis, b: Basis) -> Bool { a.rawValue < b.rawValue }
    }

    struct Finding: Equatable {
        let opening: HeardOpening
        let basis: Basis
        /// The episode that tells it (an index).
        let other: Int
        /// Set when the two episodes told it together: where it is in the other one.
        let taught: HeardOpening?
        /// The same opening as before, heard further: it ends elsewhere than it seemed.
        var isCorrection = false
        /// Matched a fallback theme from another episode range of the same anime.
        var isFallback = false
    }

    private struct Run {
        let episode: Int
        /// This episode's time less the other's.
        let shift: Double
        let first: Double
        /// The last window that surely has it, and the last one it was recognized with.
        var last: Double
        var heard: Double
        var hits = 1
        var hitsInOpening: Int
        var hitsBeforeOpening: Int
        /// Nothing was heard right before it, so it may have begun earlier.
        let isFirstHeard: Bool
        /// The opening it belongs to (an index), once it told one.
        var telling: Int?

        var length: Double { last - first }
    }

    /// An opening the other episode knows, as it goes on here.
    private struct Telling {
        let episode: Int
        let start: Double
        var end: Double
        /// Of the part heard last, and when that was.
        var shift: Double
        var last: Double
        var hits: Int
        var isProven = false
    }

    /// The same sound in two episodes, in one part or more.
    private struct Stretch {
        let first: Run
        var last: Run
        var shortest: Double
        var isTold = false
        /// Something goes on right after it: it is told once that is over too.
        var isHeld = false

        var start: Double { first.first + OpeningMatcher.window - OpeningMatcher.overlap }
        var end: Double { last.last + OpeningMatcher.overlap }
    }

    /// More may come while it runs, at the end only: runs know them by their index.
    var episodes: [HeardEpisode]
    private var runs: [Run] = []
    private var tellings: [Telling] = []
    private var stretches: [Stretch] = []
    /// Two episodes can tell it at once, and each of them counts.
    private var found: [Finding] = []
    /// The last window since the last gap in the sound.
    private var previous: Double?
    private var otherSeasons = OtherSeasonsMatcher()

    init(episodes: [HeardEpisode]) {
        self.episodes = episodes
    }

    /// The sound jumped (a seek, a lost buffer): what was going on has no known end.
    mutating func gap() {
        previous = nil
        runs.removeAll()
        stretches.removeAll()
        otherSeasons.gap()
        // Where they are is known, but what is heard twice proves nothing.
        for index in tellings.indices { tellings[index].hits = 0 }
    }

    /// Takes the window that begins at `time`; returns an opening when it tells one.
    mutating func add(at time: Double, hits: [Hit]) -> Finding? {
        let hits = hits.filter { episodes.indices.contains($0.episode) }
        found += otherSeasons.add(at: time, hits: hits.filter { isOfAnotherSeason($0) }, in: episodes)
        for hit in hits where !isOfAnotherSeason(hit) {
            let shift = time - hit.time
            if let index = runs.firstIndex(where: {
                $0.episode == hit.episode && abs($0.shift - shift) <= Self.tolerance && time - $0.heard <= Self.patience
            }) {
                if runs[index].heard < time {
                    runs[index].heard = time
                    runs[index].last = max(runs[index].last, time - hit.reach)
                    runs[index].hits += 1
                    if hit.reach == 0, isInsideOpening(hit) { runs[index].hitsInOpening += 1 }
                    if hit.reach == 0, isBeforeOpening(hit) { runs[index].hitsBeforeOpening += 1 }
                }
            } else {
                runs.append(Run(
                    episode: hit.episode, shift: shift, first: time, last: time, heard: time,
                    hitsInOpening: hit.reach == 0 && isInsideOpening(hit) ? 1 : 0,
                    hitsBeforeOpening: hit.reach == 0 && isBeforeOpening(hit) ? 1 : 0,
                    isFirstHeard: previous == nil
                ))
            }
        }
        previous = time

        for index in runs.indices where runs[index].heard == time {
            var run = runs[index]
            if let finding = known(&run) { found.append(finding) }
            runs[index] = run
        }
        let over = runs.filter { time - $0.heard > Self.patience }
        runs.removeAll { time - $0.heard > Self.patience }
        for run in over { join(run) }
        for index in stretches.indices where stretches[index].isHeld && !runs.contains(where: { mayGoOn(stretches[index], in: $0) }) {
            stretches[index].isHeld = false
            let isInherited = episodes[stretches[index].last.episode].isInherited == true
            if let finding = isInherited ? whole(stretches[index]) : repeated(stretches[index]) {
                found.append(finding)
                stretches[index].isTold = true
            }
        }
        return found.isEmpty ? nil : found.removeFirst()
    }

    /// How far another season's opening was heard, or infinity once it is over. Nil when none is there.
    func heardEnd(of opening: HeardOpening) -> Double? { otherSeasons.heardEnd(of: opening) }

    private func isOfAnotherSeason(_ hit: Hit) -> Bool { episodes[hit.episode].isOfAnotherSeason == true }

    private func isInsideOpening(_ hit: Hit) -> Bool {
        guard let opening = episodes[hit.episode].opening else { return false }
        return hit.time > opening.start - Self.overlap && hit.time < opening.end - Self.overlap
    }

    private func isBeforeOpening(_ hit: Hit) -> Bool {
        guard let opening = episodes[hit.episode].opening else { return false }
        return hit.time <= opening.start - Self.overlap
    }

    /// The other episode knows its opening, and this is it.
    private mutating func known(_ run: inout Run) -> Finding? {
        let other = episodes[run.episode]
        guard let opening = other.opening else { return nil }
        let neededHits: Double = run.hitsBeforeOpening >= Self.hitsToKnow
            ? min(Self.hitsToProve, Self.mostHits * (opening.end - opening.start) / Self.hop)
            : Double(Self.hitsToKnow)
        guard Double(run.hitsInOpening) >= neededHits else { return nil }
        let there = run.last - run.shift, end = opening.end + run.shift
        guard there > opening.start - Self.overlap, there < opening.end - Self.overlap, end > 0,
              other.isToldByBeginning != true
                || there <= opening.start + min(Self.beginning.seconds, Self.beginning.share * (opening.end - opening.start)) else { return nil }
        let isFallback = other.isOtherEpisodeTheme == true
        let basis: Basis = isFallback ? .paired : other.isInherited == true ? .inherited : other.isCertain ? .known : other.hasSureOpening ? .paired : .unsure
        func finding(_ index: Int, _ basis: Basis, isCorrection: Bool = false) -> Finding {
            Finding(
                opening: HeardOpening(start: tellings[index].start, end: tellings[index].end),
                basis: basis, other: run.episode, taught: nil, isCorrection: isCorrection, isFallback: isFallback
            )
        }

        guard let index = run.telling else {
            if let same = tellings.lastIndex(where: { $0.episode == run.episode && abs($0.shift - run.shift) <= Self.tolerance }) {
                // The same place once more, after a pause.
                tellings[same].hits += run.hitsInOpening
                tellings[same].last = run.last
                run.telling = same
                return nil
            }
            // A refrain tells places of its own for a few seconds; the opening is the one heard the longest.
            let longest = tellings.indices.filter { tellings[$0].episode == run.episode }.max { tellings[$0].hits < tellings[$1].hits }
            if let before = longest, goesOn(tellings[before], in: run) {
                guard run.hitsInOpening >= Self.hitsToCorrect else { return nil }
                tellings[before].hits += run.hitsInOpening
                (tellings[before].shift, tellings[before].last, tellings[before].end) = (run.shift, run.last, end)
                run.telling = before
                return finding(before, tellings[before].isProven ? .known : basis, isCorrection: true)
            }
            let projectedStart = opening.start + run.shift
            guard projectedStart >= -Self.lateStart else { return nil }
            tellings.append(Telling(
                episode: run.episode, start: max(0, projectedStart), end: end, shift: run.shift, last: run.last, hits: run.hitsInOpening
            ))
            run.telling = tellings.count - 1
            return finding(tellings.count - 1, basis)
        }
        guard abs(tellings[index].shift - run.shift) <= Self.tolerance else { return nil }
        tellings[index].hits += 1
        tellings[index].last = run.last
        // Enough of what two other episodes told was heard here as well.
        guard other.sameIn != nil, !tellings[index].isProven,
              Double(tellings[index].hits) >= min(Self.hitsToProve, Self.mostHits * (opening.end - opening.start) / Self.hop) else { return nil }
        tellings[index].isProven = true
        return finding(index, .known)
    }

    /// The rest of an opening after a middle that is longer or shorter here. The part before it has to
    /// be over: a refrain is in the other episode twice.
    private func goesOn(_ telling: Telling, in run: Run) -> Bool {
        let gap = run.first - telling.last
        return gap >= -Self.window && gap - (run.shift - telling.shift) >= -Self.window && abs(run.shift - telling.shift) <= Self.longestChange
    }

    /// The same sound in both episodes is over: a part of an opening nobody knows yet, or all of it.
    private mutating func join(_ run: Run) {
        let isInherited = episodes[run.episode].isInherited == true
        // A scene both play before it, with another one in between, is no part of an opening that is known.
        if isInherited, let opening = episodes[run.episode].opening, run.last - run.shift <= opening.start { return }
        guard isInherited || !episodes[run.episode].isCertain, run.telling.map({ tellings[$0].isProven }) != true,
              isInherited || !run.isFirstHeard || run.first <= Self.lateStart,
              // Most windows in between have to agree, not just a few.
              run.length >= Self.shortestPart, Double(run.hits) >= Self.mostHits * run.length / Self.hop else { return }
        var stretch = Stretch(first: run, last: run, shortest: run.length)
        if let before = stretches.indices.filter({ goesOn(stretches[$0], in: run) }).max(by: {
            stretches[$0].end - stretches[$0].start < stretches[$1].end - stretches[$1].start
        }) {
            stretch = stretches.remove(at: before)
            (stretch.last, stretch.shortest) = (run, min(stretch.shortest, run.length))
        }
        stretch.isHeld = true
        stretches.append(stretch)
    }

    /// Both episodes play the same sound for as long as an opening lasts.
    private func repeated(_ stretch: Stretch) -> Finding? {
        let other = episodes[stretch.last.episode]
        var start = stretch.start
        let otherBeginning = other.pieces.map(\.start).min() ?? 0
        let otherStartedLate = otherBeginning <= Self.lateStart
        if stretch.first.isFirstHeard || (otherStartedLate && start - stretch.first.shift <= otherBeginning + Self.window) {
            // As early as both episodes go.
            start = max(0, stretch.first.shift)
        }
        let end = stretch.end
        guard end - start >= OpeningSound.shortestRepeat, end - start <= PlaybackChapters.maxOpeningSeconds else { return nil }
        let there = HeardOpening(start: start - stretch.first.shift, end: end - stretch.last.shift)
        guard goesOn(other, past: there) else { return nil }
        return Finding(
            opening: HeardOpening(start: start, end: end), basis: .repeated, other: stretch.last.episode, taught: there,
            isCorrection: stretch.isTold
        )
    }

    /// Where only the sound of the other episode stops, the opening may not.
    private func goesOn(_ other: HeardEpisode, past there: HeardOpening) -> Bool {
        let beginning = other.pieces.map(\.start).min() ?? 0
        return there.start >= 0
            && other.covers(max(beginning <= Self.lateStart ? beginning : 0, there.start - Self.window), there.end + Self.window)
    }

    /// The opening another season told the other episode, as long as both episodes play it. What they
    /// both play right before it or after it belongs to it as well.
    private func whole(_ stretch: Stretch) -> Finding? {
        let other = episodes[stretch.last.episode], (first, last) = (stretch.first, stretch.last)
        guard let opening = other.opening, first.last - first.shift > opening.start,
              last.first - last.shift < opening.end + Self.window else { return nil }
        let start = opening.start + first.shift, end = opening.end + last.shift
        // After a skip it is heard from its end.
        guard first.isFirstHeard || stretch.start <= start + OtherSeasonsMatcher.quietEdge,
              stretch.end >= end - OtherSeasonsMatcher.quietEdge else { return nil }
        let here = HeardOpening(
            start: max(0, stretch.start < start - OpeningSound.sameTimes ? stretch.start : start),
            end: stretch.end > end + OpeningSound.sameTimes ? stretch.end : end
        )
        let there = HeardOpening(start: here.start - first.shift, end: here.end - last.shift)
        guard here.end - here.start <= PlaybackChapters.maxOpeningSeconds, goesOn(other, past: there) else { return nil }
        return Finding(opening: here, basis: .known, other: last.episode, taught: there)
    }

    /// Two parts of one opening, with a middle between them that isn't the same.
    private func goesOn(_ stretch: Stretch, in run: Run) -> Bool {
        gap(from: stretch, to: run).map { $0 <= min(stretch.shortest, run.length) / 2 } ?? false
    }

    /// The other part has only just begun, so its length says nothing yet.
    private func mayGoOn(_ stretch: Stretch, in run: Run) -> Bool {
        gap(from: stretch, to: run).map { $0 <= stretch.shortest / 2 } ?? false
    }

    /// How long the middle is where it is longer. Nil when it can't be one opening.
    private func gap(from stretch: Stretch, to run: Run) -> Double? {
        guard stretch.last.episode == run.episode, run.last + Self.overlap - stretch.start <= PlaybackChapters.maxOpeningSeconds else { return nil }
        let here = run.first - stretch.last.last, there = here - (run.shift - stretch.last.shift)
        return min(here, there) >= -Self.window && max(here, there) <= Self.longestChange ? max(here, there) : nil
    }
}

/// Tells where an episode's recap is from how the same episode sounded in another release. The two go alike from
/// one end to the other, so a few seconds of the recap in the same place say where all of it is.
struct RecapMatcher {
    static let hitsToKnow = 4
    /// What is kept of a recap, in minutes and in seconds.
    static let mostPieces = 2
    static let leastHeard: Double = 20

    private let recaps: [HeardOpening?]
    private var runs: [(recap: Int, shift: Double, last: Double, hits: Int)] = []

    init(sounds: [HeardEpisode]) { recaps = sounds.map(\.opening) }

    /// Takes the window that begins at `time`; returns the recap once it is certain.
    mutating func add(at time: Double, hits: [OpeningMatcher.Hit]) -> HeardOpening? {
        runs.removeAll { time - $0.last > OpeningMatcher.patience }
        for hit in hits where recaps.indices.contains(hit.episode) {
            // The scenes around it are in the pieces as well, but only the recap itself counts.
            guard let recap = recaps[hit.episode], hit.time >= recap.start - OpeningMatcher.window, hit.time < recap.end else { continue }
            let shift = time - hit.time
            guard let index = runs.firstIndex(where: { $0.recap == hit.episode && abs($0.shift - shift) <= OpeningMatcher.tolerance }) else {
                runs.append((hit.episode, shift, time, 1))
                continue
            }
            if runs[index].last < time { (runs[index].last, runs[index].hits) = (time, runs[index].hits + 1) }
            if runs[index].hits >= Self.hitsToKnow { return HeardOpening(start: max(0, recap.start + shift), end: recap.end + shift) }
        }
        return nil
    }
}

/// Listens to the beginning of an episode: keeps how it sounds and compares it with the
/// season's other episodes.
actor OpeningListener {
    static let pieceSeconds: Double = 60
    /// A shorter piece has little to compare with.
    static let shortestPiece: Double = 5
    /// How far ahead of the picture to listen, as far as the video is loaded: an opening that only
    /// two episodes together tell is known once it is over, and this can still be before it begins.
    static let lead: Double = 120
    /// Room for all of it, in the player's shortest buffers (a tenth of a second).
    static let bufferingCapacity = 1400
    /// Windows kept to be compared again, one a second.
    private static let maxWindows = 1200

    private var others: [HeardEpisode]
    private var matcher: OpeningMatcher
    private var session: SHSession?
    /// Called again when the opening turns out to end elsewhere.
    typealias Found = @Sendable (HeardOpening, OpeningMatcher.Basis) -> Void
    private var onFound: Found
    /// What the opening stands on, once there is one.
    private(set) var basis: OpeningMatcher.Basis?
    /// Episode number of the other recording that matched, once there is a finding.
    private(set) var matchedEpisode: Int?
    /// The viewer said it's none of these.
    private var refused: [HeardOpening] = []
    /// Ready-made openings are among the others.
    private(set) var hasReady = false
    /// One of the season's own openings is certain.
    var knowsSeason: Bool { others.contains { $0.isCertain && $0.isOfAnotherSeason != true } }

    private(set) var heard: HeardEpisode
    /// Openings of other episodes this one gave away, by episode number.
    private(set) var taught: [Int: HeardOpening] = [:]
    /// The episodes that sound the same there, this one included, when nothing else told the opening.
    private(set) var agreeing: Set<Int> = []
    /// While another season's opening goes on, how far it was heard: here it may be shorter. Read by
    /// the player at the moment of a skip.
    nonisolated let heardEnd = OSAllocatedUnfairLock<Double?>(initialState: nil)
    /// Whether the current finding matched a fallback theme from another episode range of the same anime.
    nonisolated let isFallbackTheme = OSAllocatedUnfairLock<Bool>(initialState: false)

    /// What was heard so far, for openings that come later: the sound can be well ahead by the time
    /// they are downloaded.
    private struct Window {
        let time: Double
        let signature: SHSignature
        /// Of the longer piece that ends with it. Nil right after a gap.
        let longer: SHSignature?
        let isAfterGap: Bool
    }

    private var windows: [Window] = []
    /// How this episode's recap sounded in other releases, until it is found.
    private var recap: (matcher: RecapMatcher, session: SHSession, onFound: @Sendable (HeardOpening) -> Void)?
    private var hasRecapToCompare = false
    private var isAfterGap = false
    private var hasMore = false

    private var generator = SHSignatureGenerator()
    private var pieceStart: Double?
    private var pieceEnd: Double = 0
    /// The last seconds of sound, for the next window.
    private var recent: [Float] = []
    /// So many of the samples are before the next window.
    private var past = 0
    private var recentStart: Double = 0
    private var expected: Double?
    private var rate: Double = 0
    /// The sound heard without a gap, and the last window of it.
    private var unbroken: (start: Double, end: Double, window: Double) = (0, 0, -1)

    init(episode: Int, others: [HeardEpisode], onFound: @escaping Found) {
        self.others = others
        self.onFound = onFound
        heard = HeardEpisode(episode: episode)
        matcher = OpeningMatcher(episodes: others)
        session = Self.session(comparingWith: others)
    }

    /// Goes on after a pause, with what was heard before it.
    func goOn(comparingWith others: [HeardEpisode], onFound: @escaping Found) {
        self.onFound = onFound
        hasReady = false
        self.others = others
        matcher = OpeningMatcher(episodes: others)
        session = Self.session(comparingWith: others)
        lookAgain(without: refused)
    }

    /// Once more through everything heard so far, for an opening at none of these places.
    func lookAgain(without refused: [HeardOpening]) {
        self.refused = refused
        forgetOpening()
        hasMore = !windows.isEmpty
    }

    /// What was found isn't it.
    func forgetOpening() {
        (heard.opening, heard.isUnsure, heard.isNewSong, heard.sameIn, heard.isInherited, basis) = (nil, nil, nil, nil, nil, nil)
        matchedEpisode = nil
        (taught, agreeing) = ([:], [])
        heardEnd.withLock { $0 = nil }
        isFallbackTheme.withLock { $0 = false }
    }

    /// Openings to compare with that come later, also with what was heard already: ready-made ones,
    /// or other seasons'.
    func add(_ more: [HeardEpisode]) {
        guard !more.isEmpty else { return }
        if more.contains(where: { $0.isOfAnotherSeason != true }) { hasReady = true }
        others += more
        matcher.episodes = others
        session = Self.session(comparingWith: others)
        hasMore = !windows.isEmpty
    }

    /// Looks for the recap as well, also in what was heard already.
    func listenForRecap(_ sounds: [HeardEpisode], onFound: @escaping @Sendable (HeardOpening) -> Void) {
        recap = Self.session(comparingWith: sounds).map { (RecapMatcher(sounds: sounds), $0, onFound) }
        hasRecapToCompare = recap != nil && !windows.isEmpty
    }

    private func compareWithRecap(_ window: Window) async {
        guard let session = recap?.session else { return }
        let hits = await Self.hits(of: window.signature, in: session)
        guard let found = recap?.matcher.add(at: window.time, hits: hits) else { return }
        recap?.onFound(found)
        recap = nil
    }

    private static func session(comparingWith others: [HeardEpisode]) -> SHSession? {
        let catalog = SHCustomCatalog()
        var isEmpty = true
        for (index, other) in others.enumerated() {
            for piece in other.pieces {
                guard let signature = try? SHSignature(dataRepresentation: piece.signature) else { continue }
                let item = SHMediaItem(properties: [.title: name(episode: index, start: piece.start)])
                guard (try? catalog.addReferenceSignature(signature, representing: [item])) != nil else { continue }
                isEmpty = false
            }
        }
        return isEmpty ? nil : SHSession(catalog: catalog)
    }

    func hear(_ tap: AudioTapBuffer) async {
        let sound = tap.buffer
        // The centre channel alone sounds different from the whole mix the others were heard in.
        guard tap.channels == .downmix, sound.frameLength > 0, let samples = sound.floatChannelData?[0] else { return }
        let sampleRate = sound.format.sampleRate
        if expected.map({ abs(tap.sourceTime - $0) > 0.05 }) ?? true || sampleRate != rate {
            closePiece()
            recent.removeAll(keepingCapacity: true)
            past = 0
            // A skip or a step back mostly lands in what was heard ahead, and the sound goes on from there.
            if sampleRate != rate || tap.sourceTime < unbroken.start || tap.sourceTime > unbroken.end {
                matcher.gap()
                isAfterGap = true
                unbroken = (tap.sourceTime, tap.sourceTime, -1)
            }
            rate = sampleRate
        }
        let end = tap.sourceTime + Double(sound.frameLength) / sampleRate
        expected = end
        unbroken.end = max(unbroken.end, end)
        keep(sound, from: tap.sourceTime, to: end)

        while hasMore { await compareAgain() }
        if hasRecapToCompare {
            hasRecapToCompare = false
            for window in windows { await compareWithRecap(window) }
        }
        if recent.isEmpty { recentStart = tap.sourceTime }
        recent.append(contentsOf: UnsafeBufferPointer(start: samples, count: Int(sound.frameLength)))
        let window = Int(OpeningMatcher.window * rate), hop = Int(OpeningMatcher.hop * rate), reach = Int(OpeningMatcher.reach * rate)
        while recent.count >= past + window {
            let time = recentStart, isNew = time > unbroken.window
            let signature = isNew ? Self.signature(of: recent[past..<past + window], rate: rate) : nil
            let longer = isNew && past == reach ? Self.signature(of: recent[..<(past + window)], rate: rate) : nil
            past += hop
            recentStart += OpeningMatcher.hop
            if past > reach {
                recent.removeFirst(past - reach)
                past = reach
            }
            guard let signature else { continue }
            unbroken.window = time
            let current = Window(time: time, signature: signature, longer: longer, isAfterGap: isAfterGap)
            isAfterGap = false
            if windows.count == Self.maxWindows { windows.removeFirst() }
            windows.append(current)
            await compare(current)
            await compareWithRecap(current)
        }
    }

    private func compare(_ window: Window) async {
        guard let session else { return }
        var hits = await Self.hits(of: window.signature, in: session)
        if let longer = window.longer {
            for hit in await Self.hits(of: longer, in: session) {
                let time = hit.time + OpeningMatcher.reach
                guard !hits.contains(where: { $0.episode == hit.episode && abs($0.time - time) <= OpeningMatcher.tolerance }) else { continue }
                hits.append(.init(episode: hit.episode, time: time, reach: OpeningMatcher.reach))
            }
        }
        if let finding = matcher.add(at: window.time, hits: hits) { take(finding) }
        let end = basis == .guessed ? heard.opening.map { matcher.heardEnd(of: $0) } : .some(nil)
        // Nobody follows it while everything is compared again.
        if let end, end != nil || basis != .guessed { heardEnd.withLock { $0 = end } }
    }

    /// From the beginning: an opening may go on from what was heard into what comes next.
    private func compareAgain() async {
        hasMore = false
        guard basis != .known else { return }
        matcher = OpeningMatcher(episodes: others)
        for window in windows {
            if window.isAfterGap { matcher.gap() }
            await compare(window)
        }
    }

    /// What was heard so far, with the piece that is still going on.
    func finish() -> HeardEpisode {
        closePiece()
        return heard
    }

    private func take(_ finding: OpeningMatcher.Finding) {
        // Where another season's opening ends is put right later, so its beginning is what was refused. That is put right too
        // when it was hard to hear.
        guard !refused.contains(where: {
            $0.isSame(as: finding.opening)
                || (finding.basis == .guessed && abs($0.start - finding.opening.start) < OpeningSound.sameTimes)
                || ((finding.basis == .guessed || finding.basis == .inherited) && OpeningSound.isSamePlace($0, finding.opening))
        }) else { return }
        let other = others[finding.other]
        // Its own sound from last time goes on just like it, wherever the opening ends.
        if finding.basis == .known, other.isInherited == true, other.episode == heard.episode { return }
        if finding.basis == .guessed, basis == .guessed, !finding.isCorrection, let part = heard.opening,
           part.end - part.start < OpeningSound.shortestRepeat, part.end < finding.opening.start {
            // What came before was only a part of the song in a scene.
            forgetOpening()
        }
        // One season may play less of it than the next one, and all of it is wanted.
        let isLonger = other.isOfAnotherSeason == true && heard.opening.map { finding.opening.end - $0.end > OpeningSound.sameTimes } == true
        if finding.isCorrection || isLonger, finding.basis == basis, let known = heard.opening, abs(known.start - finding.opening.start) <= OpeningSound.sameTimes {
            heard.opening = finding.opening
            if let there = finding.taught { taught[other.episode] = there }
            return onFound(finding.opening, finding.basis)
        }
        // The weaker one is good until a better one comes.
        let isBetter = basis.map { $0 < finding.basis } ?? true
        let isElsewhere = heard.opening.map { !OpeningSound.isSamePlace($0, finding.opening) } ?? false
        if isBetter, isElsewhere { taught = [:] }
        if isBetter || !isElsewhere, let there = finding.taught { taught[other.episode] = there }
        guard isBetter else { return }
        let told = finding.basis == .repeated ? [other.episode] : other.sameIn ?? []
        let together = finding.basis == .paired || told.isEmpty ? Set(told) : Set(told + [heard.episode])
        // One of the two watched again is no third episode.
        if finding.basis == .known, !told.isEmpty, together.count < 3 { return }
        basis = finding.basis
        matchedEpisode = other.episode
        agreeing = together
        isFallbackTheme.withLock { $0 = finding.isFallback }
        (heard.opening, heard.isUnsure) = (finding.opening, finding.basis <= .unsure ? true : nil)
        heard.sameIn = finding.basis == .known || together.isEmpty ? nil : together.sorted()
        heard.isInherited = finding.basis == .inherited ? true : nil
        heard.isNewSong = finding.basis == .repeated && hasReady ? true : nil
        onFound(finding.opening, finding.basis)
    }

    private func keep(_ sound: AVAudioPCMBuffer, from start: Double, to end: Double) {
        if pieceStart == nil {
            // Heard before a seek back: once is enough.
            guard !heard.covers(start, end) else { return }
            pieceStart = start
        }
        guard (try? generator.append(sound, at: nil)) != nil else { return closePiece() }
        pieceEnd = end
        if let pieceStart, end - pieceStart >= Self.pieceSeconds { closePiece() }
    }

    private func closePiece() {
        defer {
            pieceStart = nil
            generator = SHSignatureGenerator()
        }
        guard let start = pieceStart, pieceEnd - start >= Self.shortestPiece else { return }
        heard.pieces.append(.init(start: start, duration: pieceEnd - start, signature: generator.signature().dataRepresentation))
    }

    // MARK: ShazamKit

    /// ShazamKit hands back only what the reference was filed under.
    private static func name(episode: Int, start: Double) -> String { "\(episode)|\(start)" }

    private static func hits(of signature: SHSignature, in session: SHSession) async -> [OpeningMatcher.Hit] {
        guard case .match(let match) = await session.result(from: signature) else { return [] }
        return match.mediaItems.compactMap { item in
            let parts = item.title?.split(separator: "|") ?? []
            guard parts.count == 2, let episode = Int(parts[0]), let start = Double(parts[1]) else { return nil }
            return .init(episode: episode, time: start + item.matchOffset)
        }
    }

    private static func signature(of samples: ArraySlice<Float>, rate: Double) -> SHSignature? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let sound = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = sound.floatChannelData?[0] else { return nil }
        sound.frameLength = sound.frameCapacity
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        let generator = SHSignatureGenerator()
        guard (try? generator.append(sound, at: nil)) != nil else { return nil }
        return generator.signature()
    }
}

/// The heard episodes, a file for each season. In Caches: whatever tvOS throws away is heard again.
enum OpeningSoundStore {
    /// A season can have a second opening, so more than one stays.
    static let maxKnown = 4
    /// Without an opening they only wait for the next episode to be compared with.
    static let maxUnknown = 2
    static let maxSeasons = 200
    /// The last two of a season, and three seasons of them, are enough to try: most shows change
    /// their opening once or twice, if at all.
    static let maxOfAnotherSeason = 2
    static let maxOfOtherSeasons = 6

    static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("OpeningSounds", isDirectory: true)
    }

    static func load(show: String, season: Int, in folder: URL = folder) -> [HeardEpisode] {
        guard let data = try? Data(contentsOf: file(show: show, season: season, in: folder)) else { return [] }
        return (try? PropertyListDecoder().decode([HeardEpisode].self, from: data)) ?? []
    }

    /// The endings of a show without ready-made songs stand beside its openings.
    static func endings(of show: String) -> String { show + "#ending" }

    /// What the endings of this season and of the one before sounded like, for another episode to be compared with.
    static func loadEndings(show: String, season: Int, without episode: Int, in folder: URL = folder) -> [HeardEpisode] {
        [season, season - 1].filter { $0 > 0 }.flatMap { one in
            load(show: endings(of: show), season: one, in: folder).filter { $0.isCertain && (one != season || $0.episode != episode) }
        }.map {
            var one = $0.trimmed
            one.isToldByBeginning = true
            return one
        }
    }

    /// Whether a show's endings may be known by their music: many play another song after every episode. Two of them
    /// don't tell that yet, because some shows have two endings in turn.
    static func areEndingsAlike(_ songs: [HeardEpisode]) -> Bool { songs.count < 3 || songs.contains { $0.isAlike == true } }

    /// The other seasons' certain openings, the nearest season first.
    static func load(show: String, otherSeasons seasons: [Int], in folder: URL = folder) -> [HeardEpisode] {
        ofOtherSeasons(seasons) { load(show: show, season: $0, in: folder) }
    }

    static func ofOtherSeasons(_ seasons: [Int], openings: (Int) -> [HeardEpisode]) -> [HeardEpisode] {
        var found: [HeardEpisode] = []
        for season in seasons where found.count < maxOfOtherSeasons {
            found += openings(season).filter { $0.isCertain && $0.hasWholeOpening }.suffix(maxOfAnotherSeason).map {
                var one = $0
                (one.isOfAnotherSeason, one.isInherited) = (true, nil)
                return one
            }
        }
        return Array(found.prefix(maxOfOtherSeasons))
    }

    static func save(
        _ heard: HeardEpisode, taught: [Int: HeardOpening], proven: Set<Int> = [], show: String, season: Int, in folder: URL = folder
    ) {
        let episodes = merged(load(show: show, season: season, in: folder), with: heard, taught: taught, proven: proven)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard !episodes.isEmpty, let data = try? encoder.encode(episodes) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(show: show, season: season, in: folder), options: .atomic)
        prune(folder)
    }

    /// What was learned from an episode doesn't fit. When its sound told it, neither does what only
    /// two episodes told.
    static func forget(episode: Int, andPairs: Bool = false, show: String, season: Int, in folder: URL = folder) {
        let left = load(show: show, season: season, in: folder).filter { $0.episode != episode && !(andPairs && $0.sameIn != nil) }
        let place = file(show: show, season: season, in: folder)
        if left.isEmpty { try? FileManager.default.removeItem(at: place) }
        else { try? PropertyListEncoder().encode(left).write(to: place, options: .atomic) }
    }

    /// The season with this episode in it; the last ones come last. The opening of the `proven`
    /// episodes, told by two of them, is certain now.
    static func merged(
        _ stored: [HeardEpisode], with heard: HeardEpisode, taught: [Int: HeardOpening], proven: Set<Int> = []
    ) -> [HeardEpisode] {
        var episodes = stored
        for index in episodes.indices where !episodes[index].isCertain || episodes[index].isInherited == true {
            guard let opening = taught[episodes[index].episode] else { continue }
            (episodes[index].opening, episodes[index].isUnsure, episodes[index].sameIn) = (opening, nil, heard.sameIn)
            episodes[index].isInherited = nil
        }
        for index in episodes.indices where episodes[index].sameIn.map({ proven.isSuperset(of: $0) }) == true {
            episodes[index].sameIn = nil
        }
        // Watched again, or gone on from the middle: the time that says more about the opening stays.
        let before = episodes.first { $0.episode == heard.episode }
        episodes.removeAll { $0.episode == heard.episode }
        if let better = combined(before, with: heard) { episodes.append(better) }

        // What only two episodes or IntroDB told may be wrong or a few seconds off: the next one needs
        // the rest to find the real one. It needs what is around another season's opening too.
        var known = episodes.map { $0.isCertain && $0.isInherited != true ? $0.trimmed : $0 }.filter { $0.opening != nil && $0.heardOpeningSeconds >= OpeningListener.shortestPiece }
        while known.count > maxKnown {
            // Never the last one: it may be the first with the season's new opening.
            guard let poorest = known.dropLast().indices.min(by: {
                (known[$0].certainty, known[$0].heardOpeningSeconds) < (known[$1].certainty, known[$1].heardOpeningSeconds)
            }) else { break }
            known.remove(at: poorest)
        }
        return known + episodes.filter { $0.opening == nil }.suffix(maxUnknown)
    }

    private static let maxUnknownPieces = 20

    private static func combined(_ before: HeardEpisode?, with heard: HeardEpisode) -> HeardEpisode? {
        guard !heard.pieces.isEmpty else {
            return before?.pieces.isEmpty == false ? before : nil
        }
        guard let before, !before.pieces.isEmpty else {
            return heard
        }
        switch (before.opening, heard.opening) {
        case (nil, nil):
            let extra = before.pieces.filter { piece in
                !heard.covers(piece.start, piece.end)
                    && !heard.pieces.contains { $0.start <= piece.start + 0.5 && $0.end >= piece.end - 0.5 }
            }
            guard !extra.isEmpty else { return heard }
            var merged = heard
            var combinedPieces = heard.pieces + extra
            if combinedPieces.count > maxUnknownPieces {
                let keptHeard = Array(heard.pieces.suffix(maxUnknownPieces))
                let room = max(0, maxUnknownPieces - keptHeard.count)
                combinedPieces = keptHeard + extra.sorted { $0.start < $1.start }.suffix(room)
            }
            merged.pieces = combinedPieces.sorted { $0.start < $1.start }
            return merged
        case let (oldOpening?, newOpening?):
            if !OpeningSound.isSamePlace(oldOpening, newOpening),
               heard.heardOpeningSeconds >= OpeningListener.shortestPiece {
                return heard
            }
            if before.certainty != heard.certainty {
                return before.certainty < heard.certainty ? heard : before
            }
            return before.heardOpeningSeconds <= heard.heardOpeningSeconds ? heard : before
        case (_?, nil):
            return before
        case (nil, _?):
            return heard
        }
    }

    private static func file(show: String, season: Int, in folder: URL) -> URL {
        let digest = SHA256.hash(data: Data("\(show):\(season)".utf8))
        return folder.appendingPathComponent(digest.prefix(12).map { String(format: "%02x", $0) }.joined() + ".plist")
    }

    static func prune(_ folder: URL) {
        let key = URLResourceKey.contentModificationDateKey
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [key]),
              files.count > maxSeasons else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - maxSeasons) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

private extension HeardEpisode {
    var seconds: Double { pieces.reduce(0) { $0 + $1.duration } }
    var certainty: Int { isCertain ? (isInherited == true ? 2 : 3) : hasSureOpening ? 1 : 0 }
}
