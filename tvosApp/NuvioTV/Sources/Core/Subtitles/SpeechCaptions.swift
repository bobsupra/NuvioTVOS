import Foundation

/// Groups heard words into subtitle lines: a pause, a sentence end or the
/// length of two caption lines starts a new one.
nonisolated enum SpeechCaptions {

    struct Line: Equatable, Sendable {
        let start: Double
        let end: Double
        let text: String
    }

    /// Silence that ends a line after a sentence/clause, and silence that ends one anywhere.
    static let pause = 0.7
    static let clausePause = 0.35
    static let speakerTurnPause = 0.20
    static let longPause = 1.1
    /// Two lines' worth of characters, one line's, and when a trailing comma/semicolon cleanly splits forward.
    static let maxChars = 84
    static let lineChars = 42
    static let clauseBreakChars = 36
    static let shortSentenceMinChars = 10
    static let maxDuration = 5.0
    /// How long a line stays up after its last word, and its shortest life.
    static let hold = 0.7
    static let minDuration = 1.2
    private static let shortCueDurationFloor = 0.6
    private static let maximumStartDelay = 0.62
    private static let minimumCueDuration = 0.01
    private static let lineSeparation = 0.02

    static func lines(from words: [SpokenWord]) -> [Line] {
        var groups: [[SpokenWord]] = []
        for word in words where !word.text.isEmpty {
            guard let group = groups.last else {
                groups.append([word])
                continue
            }
            if shouldBreak(group, before: word) {
                groups.append([word])
            } else {
                groups[groups.count - 1].append(word)
            }
        }

        // Let a short turn stay readable by delaying its successor only as much as
        // needed. Work from actual group starts so delay falls away when audio gaps allow.
        let actualStarts = groups.map { $0[0].start }
        var latestStarts = actualStarts.map { $0 + maximumStartDelay }
        if groups.count > 1 {
            for index in stride(from: groups.count - 2, through: 0, by: -1) {
                latestStarts[index] = min(
                    latestStarts[index],
                    latestStarts[index + 1] - minimumCueDuration - lineSeparation
                )
            }
        }
        var displayStarts = actualStarts
        if groups.count > 1 {
            for index in 0..<(groups.count - 1) {
                let group = groups[index]
                let spokenDuration = group[group.count - 1].end - group[0].start
                let durationFloor = isVeryShort(group, spokenDuration: spokenDuration)
                    ? shortCueDurationFloor
                    : minimumCueDuration
                let neededStart = displayStarts[index] + durationFloor + lineSeparation
                let nextStart = max(actualStarts[index + 1], neededStart)
                displayStarts[index + 1] = min(nextStart, latestStarts[index + 1])
            }
        }

        return groups.indices.map { index in
            let group = groups[index]
            let start = displayStarts[index]
            let spoken = group[group.count - 1].end
            // Keep the original hold and minimum duration, measured from heard audio.
            let desiredEnd = max(spoken + hold, group[0].start + minDuration)
            // Never let an earlier line linger into or overlap the next displayed line.
            let nextLimit = index + 1 < groups.count ? displayStarts[index + 1] - lineSeparation : .infinity
            let end = min(desiredEnd, nextLimit)
            return Line(start: start, end: end, text: wrapped(group.map(\.text).joined(separator: " ")))
        }
    }

    /// Forward-only line break check: once words are placed into a group, later words
    /// never pull them backward out of an already-visible subtitle line.
    private static func shouldBreak(_ group: [SpokenWord], before word: SpokenWord) -> Bool {
        let last = group[group.count - 1]
        let chars = group.reduce(-1) { $0 + $1.text.count + 1 }
        let gap = word.start - last.end
        if gap > longPause || (gap > pause && ends(last, in: ".?!,;")) { return true }
        // A question mark is a clear speaker-turn boundary, even for one-word questions.
        if ends(last, in: "?") { return true }
        if startsCapitalized(word.text), group.count == 1, isCapitalizedBoundary(last),
           isStandaloneAnswer(word), gap >= 0.04 {
            return true
        }
        // Break on finished sentences for back-to-back dialogue, keeping tiny rapid interjections ("Yeah. No worries") together.
        if endsSentence(last) && (gap >= speakerTurnPause || group.count >= 2 || chars >= shortSentenceMinChars) {
            return true
        }
        // Proactively break after a clause boundary before the line grows too long.
        if ends(last, in: ",;") && (chars >= clauseBreakChars || (gap >= clausePause && chars >= lineChars / 2)) {
            return true
        }
        if chars + 1 + word.text.count > maxChars || word.end - group[0].start > maxDuration
            || (chars + 1 + word.text.count > lineChars && !fitsInTwoRows(group, appending: word)) {
            return true
        }
        return false
    }

    private static func isVeryShort(_ group: [SpokenWord], spokenDuration: Double) -> Bool {
        group.count <= 2 && spokenDuration <= 0.75
    }

    private static func isCapitalizedBoundary(_ word: SpokenWord) -> Bool {
        guard startsCapitalized(word.text) else { return false }
        let key = SpokenWordAlignment.key(word.text)
        return !["mr", "mrs", "ms", "dr", "st", "jr", "sr"].contains(key)
    }

    private static func startsCapitalized(_ text: String) -> Bool {
        text.first(where: \.isLetter)?.isUppercase == true
    }

    private static func isStandaloneAnswer(_ word: SpokenWord) -> Bool {
        let answer = SpokenWordAlignment.key(word.text)
        guard ["yes", "no", "yep", "nope"].contains(answer) else { return false }
        // Punctuation makes the answer standalone; bare "No worries" remains together.
        return ends(word, in: ".?!")
    }

    private static func fitsInTwoRows(_ group: [SpokenWord], appending word: SpokenWord) -> Bool {
        var firstRowChars = 0
        var secondRowChars = 0
        var secondRowStarted = false

        func append(_ item: SpokenWord) {
            let wordChars = item.text.count
            if secondRowStarted {
                secondRowChars += 1 + wordChars
                return
            }
            let candidate = firstRowChars + (firstRowChars == 0 ? 0 : 1) + wordChars
            if candidate <= lineChars {
                firstRowChars = candidate
            } else {
                secondRowStarted = true
                secondRowChars = wordChars
            }
        }

        for item in group { append(item) }
        append(word)
        return !secondRowStarted || secondRowChars <= lineChars
    }

    private static func ends(_ word: SpokenWord, in marks: String) -> Bool {
        word.text.last.map(marks.contains) ?? false
    }

    private static func endsSentence(_ word: SpokenWord) -> Bool {
        ends(word, in: ".?!") && !["mr", "mrs", "ms", "dr", "st", "jr", "sr"].contains(SpokenWordAlignment.key(word.text))
    }

    /// Wrap at a fixed point so later words cannot move the visible prefix.
    static func wrapped(_ text: String) -> String {
        guard text.count > lineChars else { return text }
        guard let split = text.prefix(lineChars + 1).lastIndex(of: " ") else { return text }
        return String(text[..<split]) + "\n" + String(text[text.index(after: split)...])
    }
}

/// Spoken stretches for timing alone: heard words joined until a pause, with no caption rules.
/// Speech Cohere hears is timed this way, whatever its language: Japanese and Chinese words are
/// pieces without spaces or sentence marks, so caption lines would join whole exchanges into one
/// line and blur when lines start.
nonisolated enum SpeechUtterances {
    /// Silence that starts a new stretch, the longest stretch, and the shortest one kept.
    static let pause = 0.3
    static let maxDuration = 8.0
    static let minDuration = 0.25
    /// Subtitles start a line a moment before the voice: heard stretches are placed that much
    /// earlier, where their subtitle would start. Measured over 7 anime episodes against their
    /// own subtitles, speech started 0.14 s after the line on average.
    static let leadIn = 0.15

    static func cues(from words: [SpokenWord]) -> [SubtitleTimingCue] {
        var cues: [SubtitleTimingCue] = []
        var start = -Double.infinity
        var end = -Double.infinity
        for word in words.sorted(by: { $0.start < $1.start }) where !word.text.isEmpty {
            if start.isFinite, word.start - end <= pause, word.end - start <= maxDuration {
                end = max(end, word.end)
                continue
            }
            if start.isFinite { cues.append(SubtitleTimingCue(start: start - leadIn, end: end - leadIn)) }
            start = word.start
            end = word.end
        }
        if start.isFinite { cues.append(SubtitleTimingCue(start: start - leadIn, end: end - leadIn)) }
        return cues.filter { $0.end - $0.start >= minDuration }
    }
}
