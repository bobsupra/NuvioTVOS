import Foundation

/// The order of Search under "All": the closest name first, film or show, and the sources' own order
/// among equals. Sources list their films before their shows, so a show came after every film.
struct SearchResultOrder {
    /// A title has had focus since the words or the filter changed: those on screen keep their places,
    /// and those that arrive later follow them.
    private(set) var isHeld = false
    /// How close each title is to the last queries, 0 the closest, by the name its source gave: TMDB
    /// may translate it afterwards, which must not move the title.
    private var distances: [String: [String: Int]] = [:]
    private var queries: [String] = []

    /// People have their own row, which new titles don't move.
    mutating func focusMoved(to focusID: String) {
        if !focusID.hasPrefix("person:") { isHeld = true }
    }

    mutating func release() { isHeld = false }

    mutating func arrange(_ results: [NuvioMeta], for query: String, shown: [NuvioMeta]) -> [NuvioMeta] {
        guard !results.isEmpty else {
            release()
            return []
        }
        if distances[query] == nil {
            queries.append(query)
            // Twice the searches that the models keep.
            if queries.count > 24 { distances[queries.removeFirst()] = nil }
        }
        let keys = results.map(Self.key), words = Self.words(query)
        for (key, title) in zip(keys, results) where distances[query]?[key] == nil {
            distances[query, default: [:]][key] = Self.distance(of: Self.words(title.name), to: words)
        }
        let known = distances[query] ?? [:]
        let places = isHeld ? Dictionary(zip(shown.map(Self.key), shown.indices), uniquingKeysWith: min) : [:]
        return results.indices.map { (places[keys[$0]] ?? .max, known[keys[$0]] ?? .max, $0) }
            .sorted(by: <).map { results[$0.2] }
    }

    /// TMDB numbers its films and its shows separately.
    private static func key(_ title: NuvioMeta) -> String { "\(title.type):\(title.id)" }

    /// Without case, accents and punctuation: "oceans" is typed for "Ocean's".
    private static func words(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { !"'’".contains($0) }
            .components(separatedBy: .alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The whole name, its beginning, words of it, or none of these. "matrix" is the whole name of
    /// "The Matrix": without that, "Matrix of Evil" would come before it.
    private static func distance(of name: String, to query: String) -> Int {
        let names = [name, VoiceTitle.withoutArticle(name)]
        if names.contains(query) { return 0 }
        if names.contains(where: { $0.hasPrefix(query) }) { return 1 }
        return " \(name) ".contains(" \(query) ") ? 2 : 3
    }
}
