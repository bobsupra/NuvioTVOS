import Foundation

/// A word the on-device speech model heard, on the source time axis.
nonisolated struct SpokenWord: Sendable, Equatable {
    let text: String
    let start: Double
    let end: Double
    let confidence: Float
}

nonisolated enum SpokenWordAlignment {
    /// Letters and digits only, lowercased: "Don't!" and "dont" compare equal.
    static func key(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// `words` without a run at its start that repeats the end of `previous`:
    /// neighbouring windows can both hear the words at their seam.
    static func droppingSeamRepeat(_ words: [SpokenWord], after previous: [SpokenWord]) -> [SpokenWord] {
        guard let first = words.first, let last = previous.last, first.start < last.end + 0.5 else { return words }
        let repeated = (1...min(4, words.count, previous.count)).last { count in
            zip(previous.suffix(count), words.prefix(count)).allSatisfy { key($0.text) == key($1.text) }
        } ?? 0
        return Array(words.dropFirst(repeated))
    }
}

/// The words heard so far in one title, and which stretches of audio they cover.
nonisolated struct SpokenWordStore: Sendable {
    private(set) var words: [SpokenWord] = []
    /// Transcribed stretches, sorted and merged.
    private(set) var heard: [ClosedRange<Double>] = []

    /// Replace whatever was heard in `range` with `newWords`.
    mutating func add(_ newWords: [SpokenWord], covering range: ClosedRange<Double>) {
        words.removeAll { range.contains(($0.start + $0.end) / 2) }
        words.append(contentsOf: newWords)
        words.sort { $0.start < $1.start }
        var spans = heard + [range]
        spans.sort { $0.lowerBound < $1.lowerBound }
        heard = spans.reduce(into: []) { out, span in
            if let last = out.last, span.lowerBound <= last.upperBound + 0.05 {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                out.append(span)
            }
        }
    }

    func covers(_ range: ClosedRange<Double>) -> Bool {
        heardUntil(from: range.lowerBound).map { $0 >= range.upperBound } ?? false
    }

    /// How far transcription runs on, unbroken, from `time`; nil when `time` isn't heard yet.
    func heardUntil(from time: Double) -> Double? {
        heard.first { $0.contains(time) }?.upperBound
    }

    func words(in range: ClosedRange<Double>) -> [SpokenWord] {
        words.filter { $0.end > range.lowerBound && $0.start < range.upperBound }
    }

    mutating func reset() {
        words = []
        heard = []
    }
}
