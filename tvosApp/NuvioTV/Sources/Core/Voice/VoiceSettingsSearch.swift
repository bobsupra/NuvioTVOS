import Foundation

/// Finds what was said among the settings.
enum VoiceSettingsSearch {
    struct Answer {
        /// The words to show results for.
        let query: String
        /// The setting called exactly that, when there is one.
        let entry: SettingsSearchEntry?
        let results: [SettingsSearchResult]
    }

    /// The page of Settings called that: "Playback".
    static func category(_ query: String?) -> SettingsCategory? {
        guard let said = query.map(VoiceTitle.key), !said.isEmpty else { return nil }
        let names: [String: SettingsCategory] = ["account": .account, "layout": .layout, "account and profile": .account, "discovery": .layout]
        return names[said] ?? SettingsCategory.allCases.first { VoiceTitle.key($0.rawValue) == said }
    }

    /// - Parameter queries: the likeliest words, then fuller ones that only count as a whole name.
    /// - Returns: nil to open Settings as they are.
    static func answer(_ queries: [String]) -> Answer? {
        let index = SettingsSearchIndex.shared
        // The most complete words first: a setting may be called "Show Calendar".
        for query in queries.sorted(by: { $0.count > $1.count }) {
            let named = named(query)
            guard let first = named.first else { continue }
            let results = SettingsSearchEngine.results(for: first.localizedTitle, in: index)
            return Answer(query: first.localizedTitle, entry: named.count == 1 ? first : nil, results: results)
        }
        guard let query = queries.first, !query.isEmpty else { return nil }
        for candidate in variants(of: query) {
            let results = SettingsSearchEngine.results(for: candidate, in: index)
            if !results.isEmpty { return Answer(query: candidate, entry: nil, results: results) }
        }
        return Answer(query: query, entry: nil, results: [])
    }

    /// The settings with this very name in English.
    static func named(_ query: String) -> [SettingsSearchEntry] {
        let said = VoiceTitle.key(query).replacingOccurrences(of: " ", with: "")
        return (names.entries[said] ?? []).map { SettingsSearchIndex.shared.entries[$0] }
    }

    /// The English names of the settings, read once.
    private struct Names {
        /// Positions in the index by name, without spaces.
        var entries: [String: [Int]] = [:]
        /// Every word in the settings' names and keywords.
        var vocabulary: Set<String> = []

        init(_ index: SettingsSearchIndex) {
            for (position, entry) in index.entries.enumerated() {
                let english = entry.title.map { L10n.englishString($0, fallback: entry.titleText) } ?? entry.titleText
                // Nobody says what is in brackets: "Set Up From Phone (QR)".
                let short = english.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
                if !entry.isAside {
                    for name in Set([english, short].map { VoiceTitle.key($0).replacingOccurrences(of: " ", with: "") }) {
                        entries[name, default: []].append(position)
                    }
                }
                vocabulary.formUnion(SearchText.words(english))
                vocabulary.formUnion(SearchText.words(entry.groupText ?? ""))
                for keyword in entry.keywords ?? [] { vocabulary.formUnion(SearchText.words(keyword)) }
            }
        }
    }

    private static let names = Names(.shared)

    /// The words as said, then as dictation should have written them: "play back" → "playback",
    /// "use net" → "usenet", "track" → "trakt"; last, only the words any setting has.
    private static func variants(of query: String) -> [String] {
        let words = SearchText.words(query)
        guard !words.isEmpty else { return [query] }
        let vocabulary = names.vocabulary
        var variants = [query]
        for i in words.indices.dropLast() where vocabulary.contains(words[i] + words[i + 1]) {
            variants.append((words[..<i] + [words[i] + words[i + 1]] + words[(i + 2)...]).joined(separator: " "))
        }
        let singular = words.map { word in
            word.count > 3 && word.hasSuffix("s") && !vocabulary.contains(word) ? String(word.dropLast()) : word
        }
        variants.append(singular.joined(separator: " "))
        let corrected = singular.map { word -> String in
            guard word.count >= 4, !vocabulary.contains(where: { $0.hasPrefix(word) }) else { return word }
            let letters = Array(word)
            let near = vocabulary.filter { $0.first == word.first && abs($0.count - word.count) <= 1 }
                .map { (word: $0, off: VoiceTitle.distance(letters, Array($0))) }
                .filter { $0.off <= 2 }
                .min { ($0.off, $0.word) < ($1.off, $1.word) }
            return near?.word ?? word
        }
        variants.append(corrected.joined(separator: " "))
        let known = corrected.filter { word in word.count > 2 && vocabulary.contains { $0.hasPrefix(word) } }
        if !known.isEmpty { variants.append(known.joined(separator: " ")) }
        for word in known.sorted(by: { $0.count > $1.count }) { variants.append(word) }
        var seen: Set<String> = []
        return variants.filter { seen.insert($0.lowercased()).inserted }
    }
}
