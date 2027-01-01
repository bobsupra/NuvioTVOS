import Foundation

/// The order of Search under "All". Sources list their films before their shows, so the show that was
/// typed came after every film: it now goes above the films whose names match less well. Every other
/// title keeps its place, as a source may have found it by another name than the one it shows.
@MainActor
struct SearchResultOrder {
    /// A title has had focus since the words or the filter changed: no other show is moved above it.
    private(set) var isHeld = false
    /// The show that was moved up.
    private var lifted: String?
    /// How close each title is to the last queries, 0 the closest, by the name its source gave: TMDB
    /// may translate it afterwards, which must not move the title.
    private var distances: [String: [String: Int]] = [:]
    private var queries: [String] = []

    /// People have their own row, which new titles don't move.
    mutating func focusMoved(to focusID: String) {
        if !focusID.hasPrefix("person:") { isHeld = true }
    }

    mutating func release() { isHeld = false }

    mutating func arrange(_ results: [NuvioMeta], for query: String) -> [NuvioMeta] {
        guard !results.isEmpty else {
            release()
            return []
        }
        if !isHeld { lifted = closestShow(in: results, for: query).map(Self.key) }
        let keys = results.map(Self.key), known = distances(of: results, to: query)
        guard let lifted, let place = keys.firstIndex(of: lifted), let above = results[..<place].indices.first(where: {
            results[$0].type == "movie" && known[$0] > known[place] && !SearchResultEnrichment.isAniListCard(results[$0])
        }) else { return results }
        var arranged = results
        arranged.insert(arranged.remove(at: place), at: above)
        return arranged
    }

    /// The show to move up: one at most, and none when a film's name is closer.
    mutating func closestShow(in results: [NuvioMeta], for query: String) -> NuvioMeta? {
        let known = distances(of: results, to: query)
        guard let closest = known.min(), closest < Self.unlike else { return nil }
        return results.indices.first { results[$0].type != "movie" && known[$0] == closest }.map { results[$0] }
    }

    private mutating func distances(of results: [NuvioMeta], to query: String) -> [Int] {
        guard !results.isEmpty else { return [] }
        if distances[query] == nil {
            queries.append(query)
            // Twice the searches that the models keep.
            if queries.count > 24 { distances[queries.removeFirst()] = nil }
        }
        let keys = results.map(Self.key), words = Self.words(query)
        for (key, title) in zip(keys, results) where distances[query]?[key] == nil {
            distances[query, default: [:]][key] = Self.distance(of: Self.words(title.name), to: words)
        }
        return keys.map { distances[query]?[$0] ?? Self.unlike }
    }

    /// TMDB numbers its films and its shows separately.
    private static func key(_ title: NuvioMeta) -> String { "\(title.type):\(title.id)" }

    /// Without case, accents and punctuation: "oceans" is typed for "Ocean's".
    private static func words(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { !"'’".contains($0) }
            .components(separatedBy: .alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static let unlike = 2

    /// The whole name, its beginning, or neither. "matrix" is the whole name of "The Matrix".
    private static func distance(of name: String, to query: String) -> Int {
        let names = [name, VoiceTitle.withoutArticle(name)]
        if names.contains(query) { return 0 }
        return names.contains { $0.hasPrefix(query) } ? 1 : unlike
    }
}
