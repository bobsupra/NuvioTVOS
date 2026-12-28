import Foundation
import UIKit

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

    /// A midpoint belongs to the cut that ends there, not the one that starts there.
    static func owns(midpoint: Double, in range: ClosedRange<Double>) -> Bool {
        midpoint > range.lowerBound && midpoint <= range.upperBound
    }

    /// `words` without a run at its start that repeats the end of `previous`:
    /// neighbouring windows can both hear the words at their seam.
    static func droppingSeamRepeat(
        _ words: [SpokenWord],
        after previous: [SpokenWord],
        leftContext: [SpokenWord]? = nil
    ) -> [SpokenWord] {
        guard !words.isEmpty, let last = previous.last else { return words }
        let repeated = (1...min(4, words.count, previous.count)).last { count in
            let oldPhrase = Array(previous.suffix(count))
            let newPhrase = Array(words.prefix(count))
            if count == 1 {
                let lhs = key(oldPhrase[0].text)
                let rhs = key(newPhrase[0].text)
                if lhs == rhs, !lhs.isEmpty {
                    if meaningfullyOverlaps(oldPhrase[0], newPhrase[0]) {
                        return true
                    }
                    if isProvenSecondOccurrence(matching: oldPhrase[0], in: leftContext) {
                        return false
                    }
                    return isExactSeamDuplicate(
                        oldPhrase[0],
                        newPhrase[0],
                        hasLeftContext: leftContext != nil
                    )
                }
                return meaningfullyOverlaps(oldPhrase[0], newPhrase[0]) && similar(lhs, rhs)
            }
            let matches = zip(oldPhrase, newPhrase).allSatisfy {
                let lhs = key($0.text)
                let rhs = key($1.text)
                return lhs == rhs || (meaningfullyOverlaps($0, $1) && similar(lhs, rhs))
            }
            guard matches else { return false }
            let overlapStart = max(oldPhrase[0].start, newPhrase[0].start)
            let overlapEnd = min(oldPhrase[count - 1].end, newPhrase[count - 1].end)
            if overlapEnd > overlapStart {
                return true
            }
            guard !isProvenSecondOccurrence(matching: oldPhrase[count - 1], in: leftContext) else {
                return false
            }
            return newPhrase[0].start <= oldPhrase[count - 1].end + 0.25
                && abs(newPhrase[0].start - oldPhrase[0].start) <= 0.45
        } ?? 0
        var trimmed = Array(words.dropFirst(repeated))
        // Drop any leading word that occupies the exact same seam audio as `last`
        // even if the two windows split/spelled it differently ("you're" vs "your", "some" vs "something").
        let lastKey = key(last.text)
        while let next = trimmed.first {
            let nextKey = key(next.text)
            let relatedText = !lastKey.isEmpty && !nextKey.isEmpty && (
                similar(lastKey, nextKey) || nextKey.hasPrefix(lastKey) || lastKey.hasPrefix(nextKey)
            )
            guard relatedText && meaningfullyOverlaps(last, next) else { break }
            trimmed.removeFirst()
        }
        return trimmed
    }

    private static func endsWithPausePunctuation(_ word: SpokenWord) -> Bool {
        word.text.last.map(".?!,;:".contains) ?? false
    }

    private static func isProvenSecondOccurrence(
        matching previousWord: SpokenWord,
        in leftContext: [SpokenWord]?
    ) -> Bool {
        guard let contextLast = leftContext?.last else { return false }
        let targetKey = key(previousWord.text)
        guard !targetKey.isEmpty, key(contextLast.text) == targetKey else { return false }
        let contextMid = (contextLast.start + contextLast.end) / 2
        let previousMid = (previousWord.start + previousWord.end) / 2
        return abs(contextMid - previousMid) <= 0.35
    }

    private static func isExactSeamDuplicate(
        _ a: SpokenWord,
        _ b: SpokenWord,
        hasLeftContext: Bool
    ) -> Bool {
        let overlap = min(a.end, b.end) - max(a.start, b.start)
        if overlap > 0 { return true }
        let gap = b.start - a.end
        guard gap >= 0 else { return true }
        let startDelta = abs(b.start - a.start)
        let centerDelta = abs(((b.start + b.end) / 2) - ((a.start + a.end) / 2))
        if hasLeftContext {
            return gap <= 0.32 && startDelta <= 0.45
        }
        return (gap <= 0.16 && centerDelta <= 0.26)
            || (!endsWithPausePunctuation(a) && gap <= 0.12 && centerDelta <= 0.32)
    }

    /// Ignore minor alignment jitter while requiring a real shared audio span.
    private static func meaningfullyOverlaps(_ a: SpokenWord, _ b: SpokenWord) -> Bool {
        let overlap = min(a.end, b.end) - max(a.start, b.start)
        let shorterDuration = min(a.end - a.start, b.end - b.start)
        return overlap > 0.04 && overlap >= shorterDuration / 2
    }

    static func similar(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        guard min(a.count, b.count) >= 4, abs(a.count - b.count) <= 1 else { return false }
        return editDistance(Array(a), Array(b)) <= 1
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        editDistance(Array(a), Array(b))
    }

    private static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let current = row[j]
                row[j] = a[i - 1] == b[j - 1] ? previous : min(previous, row[j], row[j - 1]) + 1
                previous = current
            }
        }
        return row[b.count]
    }
}

/// The words heard so far in one title, and which stretches of audio they cover.
nonisolated struct SpokenWordStore: Sendable {
    private(set) var words: [SpokenWord] = []
    /// Transcribed stretches, sorted and merged.
    private(set) var heard: [ClosedRange<Double>] = []

    /// Replace whatever was heard in `range` with `newWords`.
    mutating func add(
        _ newWords: [SpokenWord],
        covering range: ClosedRange<Double>,
        leftContext: [SpokenWord]? = nil
    ) {
        words.removeAll {
            SpokenWordAlignment.owns(midpoint: ($0.start + $0.end) / 2, in: range)
        }
        let precedingWords = Array(
            words.reversed().lazy
                .filter { ($0.start + $0.end) / 2 <= range.lowerBound }
                .prefix(4)
                .reversed()
        )
        let dedupedNewWords = SpokenWordAlignment.droppingSeamRepeat(
            newWords,
            after: precedingWords,
            leftContext: leftContext
        )
        if !dedupedNewWords.isEmpty {
            let followingIndices = Array(
                words.indices
                    .filter { (words[$0].start + words[$0].end) / 2 > range.upperBound }
                    .prefix(4)
            )
            if !followingIndices.isEmpty {
                let followingWords = followingIndices.map { words[$0] }
                let dedupedFollowing = SpokenWordAlignment.droppingSeamRepeat(
                    followingWords,
                    after: dedupedNewWords
                )
                let dropCount = followingWords.count - dedupedFollowing.count
                if dropCount > 0 {
                    for index in followingIndices.prefix(dropCount).reversed() {
                        words.remove(at: index)
                    }
                }
            }
        }
        words.append(contentsOf: dedupedNewWords)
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

    @MainActor
    @discardableResult
    mutating func applyNameCorrection(using corrector: SpeechCastNameCorrector) -> Bool {
        let corrected = corrector.correct(words)
        guard corrected != words else { return false }
        words = corrected
        return true
    }

    mutating func reset() {
        words = []
        heard = []
    }
}

// MARK: - InSight Cast Name Correction

@MainActor
protocol SpeechEnglishWordChecking {
    func isKnownEnglishWord(_ lowercasedWord: String) -> Bool
}

@MainActor
final class SystemEnglishWordChecker: SpeechEnglishWordChecking {
    static let shared = SystemEnglishWordChecker()

    /// High-frequency English words and common short-name collisions that must never be
    /// rewritten by single-word fuzzy matching.
    nonisolated static let protectedCommonWords: Set<String> = [
        "a", "about", "above", "across", "act", "after", "again", "against", "age", "ago", "all",
        "almost", "alone", "along", "already", "also", "always", "am", "an", "and", "angry",
        "another", "answer", "any", "anyone", "anything", "are", "around", "art", "as", "ask",
        "asked", "asking", "asks", "at", "away", "baby", "back", "bad", "base", "be", "bear",
        "beat", "because", "been", "before", "began", "begin", "behind", "being", "best", "better",
        "between", "big", "bill", "black", "blue", "body", "book", "both", "boy", "break", "bring",
        "brother", "build", "built", "burn", "but", "by", "call", "called", "came", "can", "cant",
        "care", "case", "cast", "casts", "cause", "chance", "change", "check", "child", "city",
        "clean", "clear", "close", "cloud", "cold", "come", "comes", "coming", "cool", "cost",
        "could", "course", "cover", "cut", "dark", "day", "days", "dead", "deal", "dear", "deep",
        "did", "didnt", "die", "died", "do", "does", "doesnt", "dog", "doing", "done", "dont",
        "door", "down", "draw", "dream", "drive", "drop", "each", "early", "earth", "east", "easy",
        "eat", "eight", "else", "end", "enough", "even", "ever", "every", "everyone", "everything",
        "eye", "eyes", "face", "fact", "fair", "faith", "fall", "family", "far", "fast", "faster",
        "father", "fear", "feel", "feet", "fell", "few", "field", "fight", "fill", "filled",
        "final", "find", "fine", "fire", "first", "five", "fly", "follow", "food", "foot", "for",
        "force", "form", "found", "four", "frank", "free", "friend", "from", "front", "full",
        "fun", "game", "gave", "get", "gets", "getting", "girl", "give", "given", "gives", "go",
        "god", "goes", "going", "gold", "gone", "good", "got", "grace", "great", "green", "ground",
        "group", "grow", "guess", "guy", "guys", "had", "half", "hand", "hands", "hang", "happen",
        "happy", "hard", "has", "have", "having", "he", "head", "hear", "heard", "heart", "heavy",
        "hell", "hello", "help", "her", "here", "hey", "hi", "high", "him", "himself", "his",
        "hit", "hold", "home", "hope", "hot", "hour", "house", "how", "however", "huge", "human",
        "hundred", "hurt", "i", "idea", "if", "ill", "im", "important", "in", "inside", "instead",
        "into", "iron", "is", "isnt", "it", "its", "ive", "job", "just", "keep", "kept", "key",
        "kid", "kids", "kill", "kind", "king", "knew", "know", "known", "knows", "land", "large",
        "last", "late", "later", "laugh", "law", "lay", "lead", "learn", "least", "leave", "left",
        "less", "let", "lets", "letter", "lie", "life", "light", "like", "likely", "line", "list",
        "listen", "little", "live", "lived", "lives", "long", "look", "looked", "looking", "looks",
        "lord", "lose", "lost", "lot", "loud", "love", "low", "lucky", "made", "main", "make",
        "makes", "making", "man", "many", "mark", "master", "matter", "may", "maybe", "me", "mean",
        "means", "meet", "men", "met", "might", "mile", "mind", "mine", "miss", "moment", "money",
        "month", "moon", "more", "morning", "most", "mother", "move", "much", "must", "my",
        "myself", "name", "near", "need", "never", "new", "news", "next", "nice", "night", "nine",
        "no", "nobody", "none", "nope", "nor", "north", "not", "nothing", "notice", "now",
        "number", "of", "off", "often", "oh", "okay", "old", "on", "once", "one", "ones", "only",
        "open", "or", "order", "other", "others", "our", "out", "outside", "over", "own", "page",
        "pain", "part", "party", "pass", "passed", "past", "pasta", "pay", "people", "person",
        "pick", "picture", "piece", "place", "plan", "play", "please", "point", "poor", "possible",
        "post", "power", "present", "pretty", "price", "prince", "probably", "problem", "pull",
        "push", "put", "queen", "question", "quick", "quiet", "quite", "rain", "ran", "rather",
        "reach", "read", "ready", "real", "really", "reason", "red", "remember", "rest", "return",
        "rich", "ride", "right", "ring", "rise", "river", "road", "rock", "room", "rose", "round",
        "rule", "run", "running", "runs", "safe", "said", "same", "save", "saw", "say", "saying",
        "says", "scar", "school", "sea", "second", "see", "seem", "seems", "seen", "self", "send",
        "sense", "sent", "serious", "serve", "set", "seven", "several", "shall", "share", "she",
        "ship", "short", "shot", "should", "show", "shown", "shows", "shut", "side", "sign",
        "silver", "simple", "since", "sing", "single", "sister", "sit", "six", "size", "sleep",
        "slow", "small", "smile", "snow", "so", "some", "somebody", "someone", "something",
        "sometimes", "son", "song", "soon", "sorry", "sort", "sound", "south", "speak", "special",
        "speed", "spend", "spirit", "stand", "star", "stark", "start", "state", "stay", "steel",
        "step", "still", "stop", "storm", "story", "straight", "strange", "street", "strong",
        "study", "stuff", "such", "suddenly", "summer", "sun", "sure", "sweet", "system", "table",
        "take", "taken", "takes", "taking", "talk", "talking", "tall", "taste", "teach", "team",
        "tell", "telling", "tells", "ten", "test", "than", "thank", "thanks", "that", "thats",
        "the", "their", "them", "themselves", "then", "there", "theres", "these", "they", "theyre",
        "thing", "things", "think", "thinking", "thinks", "third", "this", "those", "though",
        "thought", "thousand", "three", "through", "throw", "thus", "time", "times", "to", "today",
        "together", "told", "tomorrow", "too", "took", "top", "touch", "toward", "town", "track",
        "train", "tree", "tried", "tries", "true", "trust", "truth", "try", "trying", "turn",
        "turned", "two", "type", "uncle", "under", "understand", "until", "up", "upon", "us",
        "use", "used", "using", "usual", "usually", "vast", "very", "view", "voice", "wait",
        "waiting", "walk", "wall", "want", "wanted", "wants", "war", "warm", "was", "wasnt",
        "watch", "water", "way", "ways", "we", "wear", "week", "well", "went", "were", "werent",
        "west", "what", "whats", "whatever", "when", "where", "whether", "which", "while",
        "white", "who", "whole", "whom", "whose", "why", "wide", "wife", "will", "win", "wind",
        "window", "wish", "with", "within", "without", "woman", "women", "wonder", "word",
        "words", "work", "worked", "working", "works", "world", "worried", "worry", "worse",
        "worst", "worth", "would", "wouldnt", "write", "written", "wrong", "wrote", "yeah",
        "year", "years", "yep", "yes", "yesterday", "yet", "you", "youd", "youll", "young",
        "your", "youre", "yours", "yourself", "youve", "yummy", "zero"
    ]

    private let checker = UITextChecker()
    private let hasDictionary: Bool
    private var cache: [String: Bool] = [:]

    private init() {
        let probe = "xqzvjkl"
        let range = NSRange(location: 0, length: probe.utf16.count)
        let misspelled = checker.rangeOfMisspelledWord(
            in: probe,
            range: range,
            startingAt: 0,
            wrap: false,
            language: "en_US"
        )
        hasDictionary = misspelled.location != NSNotFound
    }

    func isKnownEnglishWord(_ lowercasedWord: String) -> Bool {
        if Self.protectedCommonWords.contains(lowercasedWord) {
            return true
        }
        if let cached = cache[lowercasedWord] {
            return cached
        }
        guard hasDictionary, !lowercasedWord.isEmpty else {
            return false
        }
        let range = NSRange(location: 0, length: lowercasedWord.utf16.count)
        let misspelled = checker.rangeOfMisspelledWord(
            in: lowercasedWord,
            range: range,
            startingAt: 0,
            wrap: false,
            language: "en_US"
        )
        let known = misspelled.location == NSNotFound
        cache[lowercasedWord] = known
        return known
    }
}

nonisolated struct SpeechCastVocabulary: Equatable, Sendable {
    struct SingleWordTarget: Equatable, Sendable {
        let display: String
        let key: String
        let phonetic: String
        let order: Int
    }

    struct PhraseTarget: Equatable, Sendable {
        let displayWords: [String]
        let keys: [String]
        let joinedKey: String
        let joinedPhonetic: String
        let hasDistinctiveToken: Bool
        let order: Int
    }

    let singleWords: [SingleWordTarget]
    let phrases: [PhraseTarget]

    var isEmpty: Bool {
        singleWords.isEmpty && phrases.isEmpty
    }

    private static let leadingRolePrefixes: [String] = [
        "wizard king",
        "young", "old", "little", "teen", "child", "adult", "kid", "baby",
        "detective", "agent", "doctor", "dr.", "professor", "prof.",
        "captain", "commander", "general", "colonel", "sergeant", "lieutenant",
        "officer", "inspector", "king", "queen", "prince", "princess",
        "lord", "lady", "sir", "master", "emperor", "chief", "president",
        "mayor", "judge", "father", "sister", "brother", "uncle", "aunt",
        "mr.", "mrs.", "ms.", "miss"
    ]

    private static let genericRoleWords: Set<String> = [
        "narrator", "voice", "voices", "additional", "self", "himself", "herself", "themselves",
        "guard", "soldier", "student", "villager", "citizen", "crowd", "man", "woman",
        "boy", "girl", "child", "kid", "baby", "person", "stranger", "announcer",
        "reporter", "anchor", "host", "doctor", "nurse", "officer", "cop", "detective",
        "agent", "thug", "bandit", "pirate", "knight", "wizard", "mage", "demon",
        "monster", "spirit", "angel", "devil", "god", "captain", "commander", "general",
        "leader", "boss", "chief", "teacher", "sensei", "master", "mother", "father",
        "friend", "assistant", "waiter", "bartender", "driver", "pilot", "scientist",
        "clerk", "merchant", "shopkeeper", "extra", "background", "uncredited", "young",
        "old", "little", "teen", "adult", "member", "villagers", "soldiers", "guards"
    ]

    @MainActor
    static func extract(
        from candidates: [SceneCastCandidate],
        checker: (any SpeechEnglishWordChecking)? = nil
    ) -> SpeechCastVocabulary {
        let checker = checker ?? SystemEnglishWordChecker.shared
        var singleByKey: [String: SingleWordTarget] = [:]
        var phraseByKey: [String: PhraseTarget] = [:]

        for candidate in candidates.prefix(40) {
            guard let rawCharacter = candidate.character?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawCharacter.isEmpty else { continue }

            let strippedNotes = stripParentheticalNotes(rawCharacter)
            for alias in splitAliases(strippedNotes) {
                if alias.contains(where: \.isNumber) { continue }
                let cleanedAlias = stripLeadingPrefixes(alias)
                let tokens = cleanedAlias
                    .split(whereSeparator: { $0.isWhitespace })
                    .map(String.init)
                    .filter { !$0.isEmpty }
                guard !tokens.isEmpty else { continue }

                let tokenPairs: [(display: String, key: String)] = tokens.compactMap { raw in
                    let trimmed = raw.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                    let key = asciiLettersOnly(trimmed)
                    guard !trimmed.isEmpty, !key.isEmpty else { return nil }
                    return (trimmed, key)
                }
                guard !tokenPairs.isEmpty else { continue }
                guard tokenPairs.contains(where: { !genericRoleWords.contains($0.key) }) else { continue }

                if (2...3).contains(tokenPairs.count) {
                    let keys = tokenPairs.map(\.key)
                    let joinedKey = keys.joined()
                    let hasSubstantive = keys.contains { $0.count >= 3 && !genericRoleWords.contains($0) }
                    if joinedKey.count >= 7, hasSubstantive {
                        let hasDistinctive = keys.contains {
                            $0.count >= 3 && !genericRoleWords.contains($0) && !checker.isKnownEnglishWord($0)
                        }
                        let phrase = PhraseTarget(
                            displayWords: tokenPairs.map(\.display),
                            keys: keys,
                            joinedKey: joinedKey,
                            joinedPhonetic: SpeechCastNameCorrector.phoneticKey(joinedKey),
                            hasDistinctiveToken: hasDistinctive,
                            order: candidate.order
                        )
                        if let existing = phraseByKey[joinedKey] {
                            if candidate.order < existing.order {
                                phraseByKey[joinedKey] = phrase
                            }
                        } else {
                            phraseByKey[joinedKey] = phrase
                        }
                    }
                }

                for pair in tokenPairs {
                    guard pair.key.count >= 4,
                          !genericRoleWords.contains(pair.key),
                          !checker.isKnownEnglishWord(pair.key) else { continue }
                    let target = SingleWordTarget(
                        display: pair.display,
                        key: pair.key,
                        phonetic: SpeechCastNameCorrector.phoneticKey(pair.key),
                        order: candidate.order
                    )
                    if let existing = singleByKey[pair.key] {
                        if candidate.order < existing.order {
                            singleByKey[pair.key] = target
                        }
                    } else {
                        singleByKey[pair.key] = target
                    }
                }
            }
        }

        return SpeechCastVocabulary(
            singleWords: singleByKey.values.sorted {
                $0.order == $1.order ? $0.key < $1.key : $0.order < $1.order
            },
            phrases: phraseByKey.values.sorted {
                $0.order == $1.order ? $0.joinedKey < $1.joinedKey : $0.order < $1.order
            }
        )
    }

    private static func stripParentheticalNotes(_ text: String) -> String {
        var result = text
        for pattern in [#"\([^)]*\)"#, #"\[[^\]]*\]"#] {
            result = result.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return result
    }

    private static func splitAliases(_ text: String) -> [String] {
        var normalized = text
        for separator in [" / ", "/", " & ", " and ", ",", ";"] {
            normalized = normalized.replacingOccurrences(
                of: separator,
                with: "\n",
                options: .caseInsensitive
            )
        }
        return normalized
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func stripLeadingPrefixes(_ text: String) -> String {
        var current = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            let lower = current.lowercased()
            for prefix in leadingRolePrefixes {
                if lower.hasPrefix(prefix + " ") {
                    current = String(current.dropFirst(prefix.count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                    break
                }
            }
        }
        return current
    }

    nonisolated static func asciiLettersOnly(_ text: String) -> String {
        String(
            text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                .lowercased()
                .filter { $0.isASCII && $0.isLetter }
        )
    }
}

@MainActor
final class SpeechCastNameCorrector {
    let vocabulary: SpeechCastVocabulary
    private let checker: any SpeechEnglishWordChecking

    init(
        vocabulary: SpeechCastVocabulary,
        checker: (any SpeechEnglishWordChecking)? = nil
    ) {
        self.vocabulary = vocabulary
        self.checker = checker ?? SystemEnglishWordChecker.shared
    }

    convenience init(
        candidates: [SceneCastCandidate],
        checker: (any SpeechEnglishWordChecking)? = nil
    ) {
        let checker = checker ?? SystemEnglishWordChecker.shared
        self.init(
            vocabulary: SpeechCastVocabulary.extract(from: candidates, checker: checker),
            checker: checker
        )
    }

    func correct(_ words: [SpokenWord], precedingWord: SpokenWord? = nil) -> [SpokenWord] {
        guard !vocabulary.isEmpty, !words.isEmpty else { return words }
        var output: [SpokenWord] = []
        output.reserveCapacity(words.count)
        var previousWord = precedingWord
        var index = 0

        while index < words.count {
            if let (matchedPhrase, parsedTokens) = matchPhrase(at: index, in: words, previousWord: previousWord) {
                let count = parsedTokens.count
                for offset in 0..<count {
                    let original = words[index + offset]
                    let parsed = parsedTokens[offset]
                    let leading = offset == 0 ? parsed.leadingPunctuation : ""
                    let possessive = offset == count - 1 ? parsed.possessiveSuffix : ""
                    let trailing = offset == count - 1 ? parsed.trailingPunctuation : ""
                    let replaced = SpokenWord(
                        text: leading + matchedPhrase.displayWords[offset] + possessive + trailing,
                        start: original.start,
                        end: original.end,
                        confidence: original.confidence
                    )
                    output.append(replaced)
                    previousWord = replaced
                }
                index += count
                continue
            }

            let corrected = correctSingleWord(words[index], previousWord: previousWord)
            output.append(corrected)
            previousWord = corrected
            index += 1
        }

        return output
    }

    private struct ParsedWordToken {
        let leadingPunctuation: String
        let core: String
        let coreKey: String
        let possessiveSuffix: String
        let trailingPunctuation: String
        let hasDigits: Bool
        let startsUppercase: Bool

        init(_ text: String) {
            hasDigits = text.contains(where: \.isNumber)
            let chars = Array(text)
            var start = 0
            while start < chars.count && !chars[start].isLetter && !chars[start].isNumber {
                start += 1
            }
            var end = chars.count
            while end > start && !chars[end - 1].isLetter && !chars[end - 1].isNumber {
                end -= 1
            }
            leadingPunctuation = String(chars[0..<start])
            trailingPunctuation = String(chars[end..<chars.count])
            var inner = String(chars[start..<end])
            if inner.hasSuffix("'s") || inner.hasSuffix("’s") {
                possessiveSuffix = String(inner.suffix(2))
                inner = String(inner.dropLast(2))
            } else {
                possessiveSuffix = ""
            }
            core = inner
            coreKey = SpeechCastVocabulary.asciiLettersOnly(inner)
            startsUppercase = inner.first(where: \.isLetter)?.isUppercase == true
        }

        func formatted(with display: String) -> String {
            leadingPunctuation + display + possessiveSuffix + trailingPunctuation
        }
    }

    private func matchPhrase(
        at index: Int,
        in words: [SpokenWord],
        previousWord: SpokenWord?
    ) -> (SpeechCastVocabulary.PhraseTarget, [ParsedWordToken])? {
        guard !vocabulary.phrases.isEmpty else { return nil }
        for count in [3, 2] {
            guard index + count <= words.count else { continue }
            let parsed = (0..<count).map { ParsedWordToken(words[index + $0].text) }
            guard parsed.allSatisfy({ !$0.hasDigits && !$0.coreKey.isEmpty }) else { continue }
            let joinedKey = parsed.map(\.coreKey).joined()
            guard joinedKey.count >= 6 else { continue }
            let joinedPhonetic = Self.phoneticKey(joinedKey)
            let anyOOVOrMidSentenceCap = parsed.enumerated().contains { offset, token in
                if !checker.isKnownEnglishWord(token.coreKey) { return true }
                let prior = offset == 0 ? previousWord : words[index + offset - 1]
                return token.startsUppercase && isMidSentence(after: prior)
            }
            let allProtected = parsed.allSatisfy {
                SystemEnglishWordChecker.protectedCommonWords.contains($0.coreKey)
            }

            var best: (phrase: SpeechCastVocabulary.PhraseTarget, dist: Double)?
            for phrase in vocabulary.phrases where phrase.displayWords.count == count {
                if joinedKey == phrase.joinedKey {
                    return (phrase, parsed)
                }
                let dist = Self.weightedPhoneticDistance(joinedPhonetic, phrase.joinedPhonetic)
                let maxLen = max(joinedPhonetic.count, phrase.joinedPhonetic.count)
                let norm = Double(maxLen) > 0 ? dist / Double(maxLen) : 1.0
                guard dist <= 1.5, norm <= 0.18 else { continue }
                if allProtected && dist > 0.4 { continue }
                guard phrase.hasDistinctiveToken || (dist <= 0.8 && anyOOVOrMidSentenceCap) else { continue }
                if let current = best {
                    if (dist, phrase.order) < (current.dist, current.phrase.order) {
                        best = (phrase, dist)
                    }
                } else {
                    best = (phrase, dist)
                }
            }
            if let best {
                return (best.phrase, parsed)
            }
        }
        return nil
    }

    private func correctSingleWord(_ word: SpokenWord, previousWord: SpokenWord?) -> SpokenWord {
        let parsed = ParsedWordToken(word.text)
        guard !parsed.hasDigits, parsed.coreKey.count >= 3 else { return word }

        let coreKey = parsed.coreKey
        if let exact = vocabulary.singleWords.first(where: { $0.key == coreKey }) {
            let formatted = parsed.formatted(with: exact.display)
            guard formatted != word.text else { return word }
            return SpokenWord(text: formatted, start: word.start, end: word.end, confidence: word.confidence)
        }

        let isKnown = checker.isKnownEnglishWord(coreKey)
        let isProtected = SystemEnglishWordChecker.protectedCommonWords.contains(coreKey)
        if isProtected { return word }

        let isMidSentenceCap = parsed.startsUppercase && isMidSentence(after: previousWord)
        let wordPhonetic = Self.phoneticKey(coreKey)

        var best: (target: SpeechCastVocabulary.SingleWordTarget, phoneticDist: Double, rawEdit: Int)?
        for target in vocabulary.singleWords {
            let targetLen = target.key.count
            guard abs(coreKey.count - targetLen) <= (targetLen >= 7 ? 3 : 2) else { continue }
            let rawEdit = SpokenWordAlignment.editDistance(coreKey, target.key)
            let phoneticDist = Self.weightedPhoneticDistance(wordPhonetic, target.phonetic)

            let matches: Bool
            if !isKnown {
                if targetLen == 4 {
                    let lcs = Self.longestCommonSubstringLength(coreKey, target.key)
                    matches = rawEdit <= 2 && (phoneticDist <= 0.6 || (phoneticDist <= 1.0 && lcs >= 3))
                } else if targetLen <= 6 {
                    let lcs = Self.longestCommonSubstringLength(coreKey, target.key)
                    matches = (rawEdit <= 2 && phoneticDist <= 1.4)
                        || (rawEdit <= 3 && phoneticDist <= 0.6 && lcs >= 3)
                } else {
                    let maxLen = max(wordPhonetic.count, target.phonetic.count)
                    let norm = maxLen > 0 ? phoneticDist / Double(maxLen) : 1.0
                    matches = rawEdit <= 3 && phoneticDist <= 2.0 && norm <= 0.30
                }
            } else {
                let lowConfidenceExactPhonetic = word.confidence < 0.70 && phoneticDist == 0.0
                matches = (isMidSentenceCap || lowConfidenceExactPhonetic)
                    && phoneticDist <= 0.45
                    && rawEdit <= 2
            }

            guard matches else { continue }
            if let current = best {
                if (phoneticDist, rawEdit, target.order) < (current.phoneticDist, current.rawEdit, current.target.order) {
                    best = (target, phoneticDist, rawEdit)
                }
            } else {
                best = (target, phoneticDist, rawEdit)
            }
        }

        guard let best else { return word }
        let formatted = parsed.formatted(with: best.target.display)
        guard formatted != word.text else { return word }
        return SpokenWord(text: formatted, start: word.start, end: word.end, confidence: word.confidence)
    }

    private func isMidSentence(after previousWord: SpokenWord?) -> Bool {
        guard let previousWord else { return false }
        return !(previousWord.text.last.map(".?!".contains) ?? false)
    }

    nonisolated static func phoneticKey(_ lowercased: String) -> String {
        var s = SpeechCastVocabulary.asciiLettersOnly(lowercased)
        guard !s.isEmpty else { return "" }

        s = s.replacingOccurrences(of: "tch", with: "c")
        s = s.replacingOccurrences(of: "sh", with: "x")
        s = s.replacingOccurrences(of: "ch", with: "x")
        s = s.replacingOccurrences(of: "ph", with: "f")
        s = s.replacingOccurrences(of: "ck", with: "k")
        s = s.replacingOccurrences(of: "qu", with: "kw")
        s = s.replacingOccurrences(of: "ce", with: "se")
        s = s.replacingOccurrences(of: "ci", with: "si")
        s = s.replacingOccurrences(of: "cy", with: "si")
        s = s.replacingOccurrences(of: "c", with: "k")
        s = s.replacingOccurrences(of: "q", with: "k")

        s = s.replacingOccurrences(of: "au", with: "a")
        s = s.replacingOccurrences(of: "aw", with: "a")
        s = s.replacingOccurrences(of: "oo", with: "u")
        s = s.replacingOccurrences(of: "ee", with: "i")
        s = s.replacingOccurrences(of: "ea", with: "i")
        s = s.replacingOccurrences(of: "ie", with: "i")
        s = s.replacingOccurrences(of: "ei", with: "i")
        s = s.replacingOccurrences(of: "ay", with: "e")
        s = s.replacingOccurrences(of: "ey", with: "e")
        s = s.replacingOccurrences(of: "ai", with: "e")
        s = s.replacingOccurrences(of: "y", with: "i")

        if s.count >= 4 {
            for suffix in ["ah", "uh", "er", "or", "ar"] where s.hasSuffix(suffix) {
                s = String(s.dropLast(2)) + "a"
                break
            }
        }

        var collapsed = ""
        collapsed.reserveCapacity(s.count)
        for ch in s where ch != collapsed.last {
            collapsed.append(ch)
        }

        if collapsed.count >= 4, collapsed.last == "e" {
            let beforeLast = collapsed[collapsed.index(collapsed.endIndex, offsetBy: -2)]
            if !"aeiou".contains(beforeLast) {
                collapsed.removeLast()
            }
        }

        return collapsed
    }

    nonisolated static func weightedPhoneticDistance(_ a: String, _ b: String) -> Double {
        let lhs = Array(a)
        let rhs = Array(b)
        if lhs.isEmpty { return rhs.reduce(0) { $0 + insertionCost($1) } }
        if rhs.isEmpty { return lhs.reduce(0) { $0 + insertionCost($1) } }

        var row = Array(repeating: 0.0, count: rhs.count + 1)
        for j in 1...rhs.count {
            row[j] = row[j - 1] + insertionCost(rhs[j - 1])
        }

        for i in 1...lhs.count {
            var previous = row[0]
            row[0] += insertionCost(lhs[i - 1])
            for j in 1...rhs.count {
                let current = row[j]
                let sub = previous + substitutionCost(lhs[i - 1], rhs[j - 1])
                let del = row[j] + insertionCost(lhs[i - 1])
                let ins = row[j - 1] + insertionCost(rhs[j - 1])
                row[j] = min(sub, min(del, ins))
                previous = current
            }
        }
        return row[rhs.count]
    }

    private nonisolated static func isVowel(_ ch: Character) -> Bool {
        "aeiou".contains(ch)
    }

    private nonisolated static func insertionCost(_ ch: Character) -> Double {
        isVowel(ch) ? 0.5 : 1.0
    }

    private nonisolated static func substitutionCost(_ a: Character, _ b: Character) -> Double {
        if a == b { return 0.0 }
        if isVowel(a) && isVowel(b) { return 0.4 }
        let pair: (Character, Character) = a < b ? (a, b) : (b, a)
        switch pair {
        case ("d", "t"), ("b", "p"), ("g", "k"), ("s", "z"), ("f", "v"), ("l", "r"), ("m", "n"), ("i", "j"):
            return 0.4
        default:
            return 1.0
        }
    }

    nonisolated static func longestCommonSubstringLength(_ a: String, _ b: String) -> Int {
        let lhs = Array(a)
        let rhs = Array(b)
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        var row = Array(repeating: 0, count: rhs.count + 1)
        var best = 0
        for i in 1...lhs.count {
            for j in stride(from: rhs.count, through: 1, by: -1) {
                if lhs[i - 1] == rhs[j - 1] {
                    row[j] = row[j - 1] + 1
                    if row[j] > best { best = row[j] }
                } else {
                    row[j] = 0
                }
            }
        }
        return best
    }
}
