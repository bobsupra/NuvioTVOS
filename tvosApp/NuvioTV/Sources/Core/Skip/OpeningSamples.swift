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
        _ songs: [HeardEpisode], in episode: Int, at places: [Double], refused: [HeardOpening] = [],
        wants: @MainActor (Double) -> Bool = { _ in true }, sample: Sample, isRight: @Sendable (HeardOpening) -> Bool = { _ in true }
    ) async -> (heard: HeardEpisode, basis: OpeningMatcher.Basis)? {
        let listener = OpeningListener(episode: episode, others: songs) { _, _ in }
        await listener.lookAgain(without: refused)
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
                guard let basis = await listener.basis, basis >= .paired, let opening = await listener.heard.opening else { continue }
                if isRight(opening) { return (await listener.heard, basis) }
                await listener.forgetOpening()
            }
            if !left.isEmpty, (try? await Task.sleep(for: wait)) == nil { return nil }
        }
        return nil
    }
}
