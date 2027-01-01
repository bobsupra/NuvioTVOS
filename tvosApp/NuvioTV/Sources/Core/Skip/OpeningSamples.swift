import AetherEngine
import Foundation

/// Reads a file's sound in samples, beside its playback.
@MainActor
protocol OpeningSampler: AnyObject {
    /// About `OpeningSamples.seconds` of it, from the keyframe before `place` (seconds of the sound).
    func sample(at place: Double) async -> AudioSampler.Outcome
    func close()
}

/// Finds an episode's known songs without waiting for them: a song lasts about 90 seconds and a few of
/// them are enough to know it, so short samples from all over the episode tell where it is, minutes ahead.
enum OpeningSamples {
    static let seconds: Double = 8
    /// A sample begins at the keyframe before its place, so it can be this much earlier.
    static let keyframeDistance: Double = 10
    /// The credits of a season's episodes may differ by so many seconds.
    static let endingMoves: Double = 12
    /// Between two tries while the connection belongs to playback, or nothing more is loaded.
    static let wait: Duration = .seconds(2)

    typealias Sample = @Sendable (_ place: Double) async -> AudioSampler.Outcome

    /// A sample of a big file is read in requests this long, and nothing is read twice.
    static let requestBytes = 2 * 1024 * 1024
    static let keptBytes = 24 * 1024 * 1024

    /// Where to listen, the likely places first, then so close together that no song of `songSeconds`
    /// fits in between. An ending is looked for from the end.
    static func places(in stretch: ClosedRange<Double>, songSeconds: Double, likely: [Double] = [], fromTheEnd: Bool = false) -> [Double] {
        let step = max(20, songSeconds - keyframeDistance - seconds)
        let length = stretch.upperBound - stretch.lowerBound
        var steps = Array(stride(from: step, to: length - seconds, by: step))
        // What is left may hold a whole song too.
        if length - (steps.last ?? 0) >= songSeconds { steps.append(length - seconds) }
        if steps.isEmpty { steps = [length / 2] }
        let sweep = steps.map { fromTheEnd ? stretch.upperBound - $0 : stretch.lowerBound + $0 }
        var places: [Double] = []
        for place in likely where stretch.contains(place) && !places.contains(where: { abs($0 - place) < keyframeDistance }) {
            places.append(place)
        }
        return places + sweep
    }

    /// Where a show without ready-made songs would have its ending if it is as long as in these episodes: a few seconds
    /// into it. Nowhere else, because the picture finds it with less loaded than samples of the whole end would take.
    static func endingPlaces(like songs: [HeardEpisode], duration: Double) -> [Double] {
        var places: [Double] = []
        for ending in songs.compactMap(\.opening) {
            let start = max(duration / 2, duration - (ending.end - ending.start))
            // Somebody may speak over the first one.
            for place in [start + keyframeDistance, start + keyframeDistance + seconds]
            where place < duration - seconds && !places.contains(where: { abs($0 - place) < seconds / 2 }) { places.append(place) }
        }
        return places
    }

    /// Music that goes round and round may be taken for another of its rounds, but a season's credits are nearly equally long.
    static func isEndingPlace(_ start: Double, like songs: [HeardEpisode], duration: Double) -> Bool {
        songs.compactMap(\.opening).contains { abs(start - (duration - ($0.end - $0.start))) <= endingMoves }
    }

    /// Midpoints of container chapters in `stretch` whose length fits an opening or an ending,
    /// closest to `songSeconds` first. Explicit recaps, previews, and chapters of the other song
    /// are left out so look-ahead tries likely song chapters before sweeping the whole stretch.
    static func chapterHints(
        in chapters: [PlaybackChapter],
        stretch: ClosedRange<Double>,
        songSeconds: Double,
        isOpening: Bool,
        duration: Double
    ) -> [Double] {
        guard !chapters.isEmpty else { return [] }
        let longest = isOpening ? PlaybackChapters.maxOpeningSeconds : OpeningSound.longestEnding(ofDuration: duration)
        let opposite: PlaybackChapters.Kind = isOpening ? .ending : .opening
        return chapters
            .filter { chapter in
                guard chapter.durationSeconds >= PlaybackChapters.minSegmentSeconds,
                      chapter.durationSeconds <= longest,
                      ChapterName.extra(chapter.name) == nil,
                      ChapterName(chapter.name)?.kind != opposite else { return false }
                let midpoint = (chapter.startSeconds + chapter.endSeconds) / 2
                return stretch.contains(midpoint)
            }
            .sorted { a, b in
                let deltaA = abs(a.durationSeconds - songSeconds)
                let deltaB = abs(b.durationSeconds - songSeconds)
                if abs(deltaA - deltaB) > 0.5 { return deltaA < deltaB }
                return isOpening ? a.startSeconds < b.startSeconds : a.startSeconds > b.startSeconds
            }
            .map { ($0.startSeconds + $0.endSeconds) / 2 }
    }

    /// Whether a sample at `place` is loaded whole. How far that reaches is worked out from bytes, so
    /// its last tenth isn't relied on.
    static func isLoaded(_ place: Double, playing: Double, until loaded: Double) -> Bool {
        place + seconds <= playing + (loaded - playing) * 0.9
    }

    /// Whether the disk cache holds a sample at `place`. Where in the file that is can only be guessed,
    /// so half a minute on both sides has to be there too.
    static func isCached(_ place: Double, in ranges: [Range<Int64>], of length: Int64, bytesPerSecond: Double) -> Bool {
        let first = max(0, place - 30) * bytesPerSecond, last = min(Double(length), (place + 30) * bytesPerSecond)
        return ranges.contains { Double($0.lowerBound) <= first && Double($0.upperBound) >= last }
    }

    /// The first of the songs heard at one of the places, as if the whole episode had been listened to.
    /// A place that can't be read yet lets the others go first, and one that isn't wanted any more is
    /// left out.
    static func find(
        _ songs: [HeardEpisode], unsure: [HeardEpisode] = [], in episode: Int, at places: [Double], refused: [HeardOpening] = [],
        wants: @MainActor (Double) -> Bool = { _ in true }, sample: Sample, isRight: @Sendable (HeardOpening) -> Bool = { _ in true }
    ) async -> (heard: HeardEpisode, basis: OpeningMatcher.Basis, isFallback: Bool)? {
        let listener = OpeningListener(episode: episode, others: songs) { _, _ in }
        await listener.lookAgain(without: refused)
        let normalizedUnsureSongs = normalizedUnsure(unsure)
        let unsureListener: OpeningListener? = normalizedUnsureSongs.isEmpty
            ? nil
            : OpeningListener(episode: episode, others: normalizedUnsureSongs) { _, _ in }
        var unsureRejected = refused
        if let unsureListener {
            await unsureListener.lookAgain(without: unsureRejected)
        }
        var left = places, misses = 0
        while !left.isEmpty {
            var next = 0
            while next < left.count {
                guard !Task.isCancelled else { return nil }
                let place = left[next]
                guard await wants(place) else {
                    left.remove(at: next)
                    continue
                }
                let outcome = await sample(place)
                if case .yielded = outcome {
                    next += 1
                    continue
                }
                left.remove(at: next)
                // A better place may be loaded by now.
                next = 0
                guard case .sound(let sound) = outcome else {
                    misses += 1
                    // The file can't be read a second time.
                    if misses > 1 { return nil }
                    continue
                }
                misses = 0
                for buffer in sound { await listener.hear(buffer) }
                if let basis = await listener.basis, basis >= .paired, let opening = await listener.heard.opening {
                    if isRight(opening) {
                        return (await listener.heard, basis, listener.isFallbackTheme.withLock { $0 })
                    }
                    await listener.forgetOpening()
                }
                if let unsureListener {
                    for buffer in sound { await unsureListener.hear(buffer) }
                    if let unsureBasis = await unsureListener.basis, unsureBasis >= .paired,
                       let candidate = await unsureListener.heard.opening {
                        if !isRight(candidate) {
                            await unsureListener.forgetOpening()
                        } else {
                            switch await confirmEdges(
                                candidate: candidate, sampleSound: sound, others: normalizedUnsureSongs,
                                in: episode, sample: sample, wants: wants, misses: &misses
                            ) {
                            case .confirmed:
                                return await unsureResult(from: unsureListener, episode: episode)
                            case .aborted:
                                return nil
                            case .rejected:
                                unsureRejected.append(candidate)
                                await unsureListener.lookAgain(without: unsureRejected)
                            }
                        }
                    }
                }
            }
            if !left.isEmpty, (try? await Task.sleep(for: wait)) == nil { return nil }
        }
        return nil
    }

    /// Finds an opening from another season in short samples and confirms both its start and end
    /// edges so shortened cuts or brief musical cues are never falsely skipped.
    static func findInherited(
        _ songs: [HeardEpisode], in episode: Int, at places: [Double], refused: [HeardOpening] = [],
        wants: @MainActor (Double) -> Bool = { _ in true }, sample: Sample, isRight: @Sendable (HeardOpening) -> Bool = { _ in true }
    ) async -> (heard: HeardEpisode, basis: OpeningMatcher.Basis, isFallback: Bool)? {
        let normalized = songs.map { song -> HeardEpisode in
            var copy = song
            copy.isOfAnotherSeason = nil
            return copy
        }
        guard let match = await findVerified(
            normalized, in: episode, at: places, refused: refused, wants: wants, sample: sample, isRight: isRight
        ) else { return nil }
        var heard = match.heard
        heard.isInherited = true
        heard.sameIn = nil
        return (heard, .inherited, false)
    }

    /// Finds an opening taught by another episode in the same season whose times were not confirmed
    /// yet (e.g., IntroDB on Episode 1), verifying both start and end edges so an inaccurate mark or
    /// brief cue is never falsely skipped.
    static func findUnsure(
        _ songs: [HeardEpisode], in episode: Int, at places: [Double], refused: [HeardOpening] = [],
        wants: @MainActor (Double) -> Bool = { _ in true }, sample: Sample, isRight: @Sendable (HeardOpening) -> Bool = { _ in true }
    ) async -> (heard: HeardEpisode, basis: OpeningMatcher.Basis, isFallback: Bool)? {
        let normalized = normalizedUnsure(songs)
        guard let match = await findVerified(
            normalized, in: episode, at: places, refused: refused, wants: wants, sample: sample, isRight: isRight
        ) else { return nil }
        var heard = match.heard
        heard.isUnsure = nil
        heard.isInherited = nil
        let pair = Set([match.matchedEpisode, episode].compactMap { $0 }).sorted()
        heard.sameIn = pair.count >= 2 ? pair : nil
        return (heard, .repeated, false)
    }

    private static func normalizedUnsure(_ songs: [HeardEpisode]) -> [HeardEpisode] {
        songs.map { song in
            var copy = song
            copy.isUnsure = nil
            copy.sameIn = nil
            copy.isOfAnotherSeason = nil
            return copy
        }
    }

    private static func unsureResult(
        from listener: OpeningListener, episode: Int
    ) async -> (heard: HeardEpisode, basis: OpeningMatcher.Basis, isFallback: Bool) {
        var heard = await listener.heard
        heard.isUnsure = nil
        heard.isInherited = nil
        let pair = Set([await listener.matchedEpisode, episode].compactMap { $0 }).sorted()
        heard.sameIn = pair.count >= 2 ? pair : nil
        return (heard, .repeated, false)
    }

    private enum EdgeConfirmation {
        case confirmed
        case rejected
        case aborted
    }

    private static func confirmEdges(
        candidate: HeardOpening, sampleSound: [AudioTapBuffer], others: [HeardEpisode],
        in episode: Int, sample: Sample, wants: @MainActor (Double) -> Bool, misses: inout Int
    ) async -> EdgeConfirmation {
        let sampleStart = sampleSound.first?.sourceTime ?? .infinity
        let sampleEnd = sampleSound.last.map {
            $0.sourceTime + Double($0.buffer.frameLength) / $0.buffer.format.sampleRate
        } ?? -.infinity
        var edgePlaces: [Double] = []
        if sampleStart > candidate.start + OtherSeasonsMatcher.quietEdge {
            let startPlace = candidate.end - candidate.start > keyframeDistance + seconds
                ? min(candidate.end - seconds, candidate.start + keyframeDistance)
                : candidate.start
            edgePlaces.append(startPlace)
        }
        if sampleEnd < candidate.end - OtherSeasonsMatcher.quietEdge {
            let endPlace = candidate.end - candidate.start >= 30
                ? max(candidate.start, candidate.end - seconds - OtherSeasonsMatcher.quietEdge)
                : max(candidate.start, candidate.end - seconds)
            edgePlaces.append(endPlace)
        }
        for edgePlace in edgePlaces {
            var edgeSound: [AudioTapBuffer]?
            while !Task.isCancelled {
                guard await wants(edgePlace) else { return .aborted }
                let edgeOutcome = await sample(edgePlace)
                switch edgeOutcome {
                case .yielded:
                    if (try? await Task.sleep(for: wait)) == nil { return .aborted }
                case .unavailable:
                    misses += 1
                    if misses > 1 { return .aborted }
                    return .rejected
                case .sound(let buffers):
                    misses = 0
                    edgeSound = buffers
                }
                if edgeSound != nil { break }
            }
            guard !Task.isCancelled else { return .aborted }
            guard let edgeSound, !edgeSound.isEmpty else { return .rejected }
            let edgeListener = OpeningListener(episode: episode, others: others) { _, _ in }
            for buffer in edgeSound { await edgeListener.hear(buffer) }
            guard let edgeBasis = await edgeListener.basis, edgeBasis >= .paired,
                  let confirmed = await edgeListener.heard.opening,
                  candidate.isSame(as: confirmed) else {
                return .rejected
            }
        }
        return .confirmed
    }

    private static func findVerified(
        _ songs: [HeardEpisode], in episode: Int, at places: [Double], refused: [HeardOpening],
        wants: @MainActor (Double) -> Bool, sample: Sample, isRight: @Sendable (HeardOpening) -> Bool
    ) async -> (heard: HeardEpisode, matchedEpisode: Int?)? {
        var rejected = refused
        let listener = OpeningListener(episode: episode, others: songs) { _, _ in }
        await listener.lookAgain(without: rejected)
        var left = places, misses = 0
        while !left.isEmpty {
            var next = 0
            while next < left.count {
                guard !Task.isCancelled else { return nil }
                let place = left[next]
                guard await wants(place) else {
                    left.remove(at: next)
                    continue
                }
                let outcome = await sample(place)
                if case .yielded = outcome {
                    next += 1
                    continue
                }
                left.remove(at: next)
                next = 0
                guard case .sound(let sound) = outcome else {
                    misses += 1
                    if misses > 1 { return nil }
                    continue
                }
                misses = 0
                for buffer in sound { await listener.hear(buffer) }
                guard let basis = await listener.basis, basis >= .paired,
                      let candidate = await listener.heard.opening else { continue }
                guard isRight(candidate) else {
                    await listener.forgetOpening()
                    continue
                }
                switch await confirmEdges(
                    candidate: candidate, sampleSound: sound, others: songs,
                    in: episode, sample: sample, wants: wants, misses: &misses
                ) {
                case .confirmed:
                    return (await listener.heard, await listener.matchedEpisode)
                case .aborted:
                    return nil
                case .rejected:
                    rejected.append(candidate)
                    await listener.lookAgain(without: rejected)
                }
            }
            if !left.isEmpty, (try? await Task.sleep(for: wait)) == nil { return nil }
        }
        return nil
    }
}
