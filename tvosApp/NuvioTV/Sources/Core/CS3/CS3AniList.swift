import Foundation

/// Anime sites (Animasu, AnimeIndo, Anoboy…) name and number their pages as AniList does: one
/// page per AniList entry (a season, a cour, an arc), episodes from 1 within it. For an anime
/// extension, an episode is first looked for that way: the AniList entry and episode from the
/// offline tables (TheTVDB's numbering, which Cinemeta's `tt…:season:episode` follows, or an
/// `anilist:` / `mal:` / `kitsu:` id), the page by that entry's names, then the episode by its
/// number on it. What isn't found there goes on by TMDB's names and numbering
/// (`CS3Streams.anyTitle`).
enum CS3AniList {
    /// CloudStream's types of an anime extension.
    static let animeTypes: Set<String> = ["anime", "animemovie", "ova"]
    static let maxNames = 8
    static let namesTTL: TimeInterval = 7 * 24 * 3600

    struct Episode: Equatable, Sendable {
        let entryID: Int
        let episode: Int
    }

    static func isAnimeExtension(_ provider: CS3Plugins.Provider) -> Bool {
        provider.types.contains { animeTypes.contains($0.lowercased()) }
    }

    /// The AniList entry and its own episode number for a stream request's video id.
    static func episode(videoID: String) async -> Episode? {
        let parts = videoID.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3, let id = Int(parts[1]), let number = Int(parts[2]), number > 0 {
            let maps = AniListOfflineMaps.shared
            switch parts[0].lowercased() {
            case "anilist": return Episode(entryID: id, episode: number)
            case "mal": return await maps.aniListID(mal: id).map { Episode(entryID: $0, episode: number) }
            case "kitsu": return await maps.aniListID(kitsu: id).map { Episode(entryID: $0, episode: number) }
            default: break
            }
        }
        guard let cinemeta = MALEpisodeRatings.cinemetaEpisode(videoID),
              let found = await AniListOfflineMaps.shared.aniListEpisode(
                  imdb: cinemeta.imdb, tmdbTV: nil, season: cinemeta.season, episode: cinemeta.episode
              ),
              found.episode > 0 else { return nil }
        return Episode(entryID: found.aniListID, episode: found.episode)
    }

    private static let namesQuery = """
    query ($id: Int) {
      Media(id: $id, type: ANIME) {
        id title { romaji english } synonyms
      }
    }
    """

    private struct NamesResponse: Decodable {
        struct DataField: Decodable {
            struct Media: Decodable {
                struct Title: Decodable {
                    let romaji: String?
                    let english: String?
                }
                let title: Title?
                let synonyms: [String]?
            }
            let Media: Media?
        }
        let data: DataField?
    }

    /// The entry's names as AniList has them (romaji, English, then the Latin-script synonyms),
    /// kept a week.
    static func names(of entryID: Int) async -> [String] {
        let data = try? await AniListClient.$isInteractive.withValue(true) {
            try await AniListClient.shared.query(namesQuery, variables: ["id": entryID], ttl: namesTTL, notesStatus: false)
        }
        guard let data,
              let media = (try? JSONDecoder().decode(NamesResponse.self, from: data))?.data?.Media else { return [] }
        var names: [String] = []
        for name in [media.title?.romaji, media.title?.english] + (media.synonyms ?? []).map(Optional.some) {
            guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  CS3Titles.isLatinScript(name),
                  !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { continue }
            names.append(name)
            if names.count == maxNames { break }
        }
        return names
    }

    /// The result whose name is closest to one of the entry's names. Its season and part must be
    /// the entry's (by its romaji and English names, none meaning the first): a long name with
    /// " 2nd" or " Part 2" added is still close to the first season's page.
    static func closestPage(_ items: [CS3SearchItem], names: [String]) -> CS3Streams.Match? {
        let wanted = names.map(plainName).filter { !$0.isEmpty }
        let ownNames = Array(names.prefix(2))
        let seasons = Set(ownNames.map(seasonNumber))
        let parts = Set(ownNames.map(partNumber))
        var best: (match: CS3Streams.Match, score: Double)?
        for item in items {
            let name = plainName(item.name)
            guard !name.isEmpty, seasons.contains(seasonNumber(item.name)), parts.contains(partNumber(item.name)) else { continue }
            let score = wanted.map { wantedName -> Double in
                if wantedName == name { return 1 }
                let distance = CS3Streams.levenshtein(Array(name), Array(wantedName))
                return 1 - Double(distance) / Double(max(name.count, wantedName.count))
            }.max() ?? 0
            guard score >= minSimilarity else { continue }
            if best == nil || score > best!.score {
                best = (CS3Streams.Match(name: item.name, url: item.url), score)
            }
        }
        return best?.match
    }

    static let minSimilarity = 0.9

    /// The season a name gives ("Season 2", "2nd Season", "2nd", "II", a last digit); 1 without.
    /// A part is left out first: "Shingeki no Kyojin 3 Part 2" is the third season.
    static func seasonNumber(_ name: String) -> Int {
        let withoutPart = name.lowercased()
            .replacingOccurrences(of: partPattern, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if let marker = CS3Streams.seasonMarker(withoutPart, titles: []) { return marker.season }
        return firstNumber(in: withoutPart, pattern: "\\b(\\d{1,2})(?:st|nd|rd|th)\\b") ?? 1
    }

    private static let partPattern = "\\b(?:part|cour)\\s*(\\d{1,2})\\b"

    /// The part or cour a name gives ("Part 2", "Cour 2"); 1 without.
    static func partNumber(_ name: String) -> Int {
        firstNumber(in: name.lowercased(), pattern: partPattern) ?? 1
    }

    private static func firstNumber(in text: String, pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(found.range(at: 1), in: text) else { return nil }
        return Int(text[range])
    }

    /// Lowercased, without punctuation, a year in brackets, or what Indonesian sites add
    /// ("Sub Indo", "Subtitle Indonesia").
    static func plainName(_ text: String) -> String {
        var name = text.lowercased()
        for pattern in ["\\(\\d{4}\\)", "\\b(sub(title)?\\s*indo(nesia)?|subbed|dubbed)\\b"] {
            name = name.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return name
            .replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
