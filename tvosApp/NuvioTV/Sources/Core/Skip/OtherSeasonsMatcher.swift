import Foundation

/// Follows other seasons' openings in an episode of a season nobody knows yet.
///
/// A new season often plays the same recording, but not always all of it: a shorter cut, a middle that
/// is longer, or another speed of the picture. So it is told as soon as it begins, and its end is put
/// right as it goes on.
struct OtherSeasonsMatcher {
    /// Windows that agree before an opening counts as begun, when it begins like there…
    static let hitsToBegin = 5
    /// …and when it begins from the middle: a few seconds of the song may only play in a scene.
    static let hitsToBeginInside = 20
    /// The first and the last seconds are often too quiet to be recognized.
    static let quietEdge: Double = 5

    /// The same sound here and there, without a jump.
    private struct Run {
        let episode: Int
        let first: Double
        /// This episode's time less the other's, at the first window and at the last one. They differ
        /// when one of the two plays faster.
        let firstShift: Double
        var shift: Double
        /// The last window that surely has it, and the last one it was recognized with.
        var last: Double
        var heard: Double
        /// The last one recognized by itself, and how many were.
        var sure: Double
        var sureHits: Int
        var hits = 1
        /// The longest time in it without a hit: somebody talks over the music.
        var silence: Double = 0
        /// Nothing was heard right before it, so it may have begun earlier.
        let isFirstHeard: Bool
        /// The opening it belongs to (an index).
        var play: Int?

        /// Most windows in between have to agree, not just a few.
        var isDense: Bool { Double(hits) >= OpeningMatcher.mostHits * (last - first) / OpeningMatcher.hop }
    }

    /// Another season's opening as it plays here, in one part or more.
    private struct Play {
        let episode: Int
        var start: Double
        /// It begins like there, at `beginning`.
        var isWhole: Bool
        let beginning: Double
        var shift: Double
        var last: Double
        var heard: Double
        var silence: Double
        /// As it was told last.
        var end: Double
        var isOver = false
        /// The sound jumped, so nobody knows where it ends.
        var isCutOff = false
    }

    private var runs: [Run] = []
    private var plays: [Play] = []
    private var previous: Double?

    /// The sound jumped (a seek, a lost buffer).
    mutating func gap() {
        previous = nil
        runs.removeAll()
        for index in plays.indices where !plays[index].isOver { plays[index].isCutOff = true }
    }

    /// Takes the window that begins at `time`, with the hits in the other seasons' `episodes`.
    mutating func add(at time: Double, hits: [OpeningMatcher.Hit], in episodes: [HeardEpisode]) -> [OpeningMatcher.Finding] {
        for hit in hits {
            // What plays around the opening in both seasons, a logo or a recap, is no part of it.
            guard let opening = episodes[hit.episode].opening, hit.time > opening.start - OpeningMatcher.window + OpeningMatcher.overlap,
                  hit.time < opening.end - OpeningMatcher.overlap else { continue }
            note(hit, at: time)
        }
        previous = time

        var found: [OpeningMatcher.Finding] = []
        for index in runs.indices where runs[index].heard == time {
            guard let opening = episodes[runs[index].episode].opening else { continue }
            if let play = runs[index].play ?? playGoingOn(in: runs[index]) {
                runs[index].play = play
                if let finding = goOn(play, with: runs[index], opening) { found.append(finding) }
            } else if let finding = begin(index, opening) {
                found.append(finding)
            }
        }
        for index in plays.indices where !plays[index].isOver && !plays[index].isCutOff && time - plays[index].heard > OpeningMatcher.patience {
            // The next part may have just begun.
            guard !runs.contains(where: { $0.play == nil && mayBelong($0, to: plays[index]) }) else { continue }
            plays[index].isOver = true
            if let opening = episodes[plays[index].episode].opening, let finding = end(index, opening) { found.append(finding) }
        }
        runs.removeAll { time - $0.heard > OpeningMatcher.patience }
        return found
    }

    /// How far the opening was heard, or infinity once it is over. Nil when it isn't one of these.
    func heardEnd(of opening: HeardOpening) -> Double? {
        let same = plays.filter { abs($0.start - opening.start) <= OpeningSound.sameTimes }, going = same.filter { !$0.isOver }
        return same.isEmpty ? nil : going.map { $0.last + OpeningMatcher.overlap }.max() ?? .infinity
    }

    private mutating func note(_ hit: OpeningMatcher.Hit, at time: Double) {
        let shift = time - hit.time
        guard let index = runs.firstIndex(where: {
            $0.episode == hit.episode && abs($0.shift - shift) <= OpeningMatcher.tolerance && time - $0.heard <= OpeningMatcher.patience
        }) else {
            return runs.append(Run(
                episode: hit.episode, first: time, firstShift: shift, shift: shift, last: time, heard: time, sure: time, sureHits: hit.reach == 0 ? 1 : 0,
                isFirstHeard: previous == nil
            ))
        }
        guard runs[index].heard < time else { return }
        // The longer pieces bridge it, but it still tells how hard it is to hear.
        if hit.reach == 0 {
            runs[index].silence = max(runs[index].silence, time - runs[index].sure - OpeningMatcher.hop)
            runs[index].sure = time
            runs[index].sureHits += 1
        }
        (runs[index].shift, runs[index].last, runs[index].heard) = (shift, max(runs[index].last, time - hit.reach), time)
        runs[index].hits += 1
    }

    /// Nothing told it yet, and this is it. The button doesn't wait for its end.
    private mutating func begin(_ index: Int, _ opening: HeardOpening) -> OpeningMatcher.Finding? {
        let run = runs[index], start = opening.start + run.firstShift, heard = run.first + OpeningMatcher.window - OpeningMatcher.overlap
        let isWhole = heard - start <= Self.quietEdge, end = opening.end + run.shift
        // A refrain is there twice, and the opening goes on in the place where it was found first.
        guard run.isDense, run.sureHits >= (isWhole || run.isFirstHeard ? Self.hitsToBegin : Self.hitsToBeginInside),
              !plays.contains(where: { $0.episode == run.episode && !$0.isOver && !$0.isCutOff }) else { return nil }
        let begins = max(0, isWhole || run.isFirstHeard ? start : heard)
        guard end > begins, end - begins <= PlaybackChapters.maxOpeningSeconds else { return nil }
        plays.append(Play(
            episode: run.episode, start: begins, isWhole: isWhole || (run.isFirstHeard && run.first <= OpeningMatcher.lateStart),
            beginning: max(0, start), shift: run.shift, last: run.last, heard: run.heard, silence: run.silence, end: end
        ))
        runs[index].play = plays.count - 1
        return finding(plays.count - 1, .guessed, isCorrection: false)
    }

    private mutating func goOn(_ index: Int, with run: Run, _ opening: HeardOpening) -> OpeningMatcher.Finding? {
        let wasOver = plays[index].isOver
        let between = isSamePlace(run, plays[index]) ? run.first - plays[index].heard - OpeningMatcher.hop : 0
        plays[index].silence = max(plays[index].silence, run.silence, between)
        (plays[index].shift, plays[index].last, plays[index].heard) = (run.shift, run.last, run.heard)
        (plays[index].isOver, plays[index].isCutOff) = (false, false)
        let end = opening.end + run.shift
        guard wasOver || abs(end - plays[index].end) > OpeningSound.sameTimes else { return nil }
        plays[index].end = end
        return finding(index, .guessed, isCorrection: true)
    }

    /// Where it ended here: like there, or where the sound stopped being the same.
    private mutating func end(_ index: Int, _ opening: HeardOpening) -> OpeningMatcher.Finding? {
        // What is hard to hear in the middle isn't heard at the edges for longer.
        let quietEdge = Self.quietEdge + min(plays[index].silence, OpeningMatcher.patience)
        if !plays[index].isWhole, plays[index].start - plays[index].beginning <= quietEdge {
            (plays[index].start, plays[index].isWhole) = (plays[index].beginning, true)
        }
        let play = plays[index], last = opening.end + play.shift, heard = play.last + OpeningMatcher.overlap
        let hasEnd = last - heard <= quietEdge
        plays[index].end = hasEnd ? last : heard
        // A third season plays more of the same opening, and so does this one.
        let isPartOfLonger = plays.contains {
            $0.episode != play.episode && !$0.isOver && $0.start <= play.start + OpeningSound.sameTimes && $0.last > play.last + OpeningSound.sameTimes
        }
        guard !isPartOfLonger else { return nil }
        return finding(index, hasEnd && play.isWhole ? .inherited : .guessed, isCorrection: true)
    }

    private func finding(_ index: Int, _ basis: OpeningMatcher.Basis, isCorrection: Bool) -> OpeningMatcher.Finding {
        .init(
            opening: HeardOpening(start: plays[index].start, end: plays[index].end), basis: basis,
            other: plays[index].episode, taught: nil, isCorrection: isCorrection
        )
    }

    /// The opening this run is the next part of, once enough of it was heard after the last one.
    private func playGoingOn(in run: Run) -> Int? {
        plays.indices.last {
            mayBelong(run, to: plays[$0])
                && (isSamePlace(run, plays[$0]) || run.last - max(run.first, plays[$0].last) >= Double(OpeningMatcher.hitsToCorrect) * OpeningMatcher.hop)
        }
    }

    private func mayBelong(_ run: Run, to play: Play) -> Bool {
        guard run.episode == play.episode, run.last > play.last, run.last - play.start <= PlaybackChapters.maxOpeningSeconds else { return false }
        // The same place once more, after somebody talked over it.
        if isSamePlace(run, play) { return true }
        // Another part of it: a middle was left out, or another one put in.
        let begins = max(run.first, play.last), there = begins - run.shift
        return begins - play.last <= OpeningMatcher.longestChange && there - (play.last - play.shift) >= -OpeningMatcher.longestChange
    }

    private func isSamePlace(_ run: Run, _ play: Play) -> Bool { abs(run.firstShift - play.shift) <= OpeningMatcher.tolerance }
}
