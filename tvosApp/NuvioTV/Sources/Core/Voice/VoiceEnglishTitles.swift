import Foundation

/// English names of titles, the only ones that can be said: a catalog in another language lists
/// "The Godfather" as "Kmotr". Cinemeta knows them, and how popular a title is, whatever add-ons the
/// viewer uses.
enum VoiceEnglishTitles {
    struct Title: Decodable {
        let id: String
        let type: String
        let name: String
        let releaseInfo: String?

        var year: Int? { releaseInfo.flatMap { Int($0.prefix(4)) } }
    }

    /// A title that can be opened.
    struct Match {
        let id: String
        let type: String
        let name: String
        let candidate: VoiceTitle.Candidate
        /// Its IMDb id, when Cinemeta has it.
        let englishID: String?
    }

    private struct Details: Decodable {
        struct Meta: Decodable {
            struct Popularities: Decodable { let trakt: Double? }
            let popularity: Double?
            let popularities: Popularities?
            let released: String?
            let runtime: String?
            let genre: [String]?

            var score: Double { VoiceTitle.popularity(looked: popularity, watched: popularities?.trakt) }
        }
        let meta: Meta
    }

    private static let base = "https://v3-cinemeta.strem.io"
    static var today: String { Date.now.formatted(.iso8601.year().month().day()) }

    private static func load<Answer: Decodable>(_ path: String) async -> Answer? {
        guard let url = URL(string: base + path) else { return nil }
        guard let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 3)) else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: data)
    }

    /// Films, then series, each with the best known first; nil when Cinemeta does not answer.
    static func search(_ text: String) async -> [Title]? {
        struct Answer: Decodable { let metas: [Title] }
        guard let query = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics), !query.isEmpty else { return [] }
        async let films: Answer? = load("/catalog/movie/top/search=\(query).json")
        async let series: Answer? = load("/catalog/series/top/search=\(query).json")
        let (inFilms, inSeries) = await (films, series)
        guard inFilms != nil || inSeries != nil else { return nil }
        return (inFilms?.metas ?? []) + (inSeries?.metas ?? [])
    }

    /// "movie" or "series" for an IMDb id, which doesn't say it itself; nil when it is neither.
    static func type(of id: String) async -> String? {
        struct Answer: Decodable {
            struct Meta: Decodable { let imdb_id: String? }
            let meta: Meta?
        }
        async let film: Answer? = load("/meta/movie/\(id).json")
        async let series: Answer? = load("/meta/series/\(id).json")
        let (inFilms, inSeries) = await (film, series)
        // Among films Cinemeta has something for every id. For an episode it is without the id.
        if inSeries?.meta?.imdb_id != nil { return "series" }
        return inFilms?.meta?.imdb_id == nil ? nil : "movie"
    }

    /// The titles of `english` that `listed` does not have, after it.
    static func matches(_ listed: [Match], english: [Title]) -> [Match] {
        let ranks = ranks(english), known = Set(listed.compactMap(\.englishID))
        return listed + english.filter { !known.contains($0.id) }.map { title in
            Match(
                id: title.id, type: title.type, name: title.name,
                candidate: VoiceTitle.Candidate(name: title.name, isSeries: title.type == "series", year: title.year, rank: ranks[title.id]),
                englishID: title.id
            )
        }
    }

    /// Each title's place among those of its type.
    static func ranks(_ english: [Title]) -> [String: Int] {
        var ranks: [String: Int] = [:]
        for type in ["movie", "series"] {
            for (rank, title) in english.filter({ $0.type == type }).enumerated() { ranks[title.id] = rank }
        }
        return ranks
    }

    /// The title that was asked for; nil when there is none, or the viewer has to choose.
    /// - Parameter picksBestKnown: with several of one name, the best known of them.
    static func pick(_ request: VoiceTitleRequest, picksBestKnown: Bool, in matches: [Match]) async -> Match? {
        if let part = request.part { return await film(part, of: request.title, in: matches) }
        let candidates = matches.map(\.candidate)
        var contenders = VoiceTitle.contenders(request.title, kind: request.kind, year: request.year, in: candidates)
        if contenders.isEmpty, request.kind != nil { contenders = VoiceTitle.contenders(request.title, kind: nil, year: request.year, in: candidates) }
        // Add-ons that list files have one called "Harry-Potter-2".
        let known = contenders.filter { $0.indices.contains { matches[$0].englishID != nil } }
        if VoiceTitle.isNamed(known) { contenders = known }
        // That is no film's name, and "Rocky four" does not find "Rocky IV".
        if !VoiceTitle.isNamed(known), request.kind != .series, let (title, number) = VoiceTitle.numbered(request.title),
           let film = await film(.number(number), of: title, in: Self.matches(matches, english: await search(title) ?? [])) {
            return film
        }
        contenders = Array(contenders.prefix(20))
        if contenders.count == 1 { return matches[contenders[0].indices[0]] }
        guard picksBestKnown, !contenders.isEmpty else { return nil }
        let details = await details(contenders.map { contender in
            contender.indices.lazy.compactMap { matches[$0].englishID }.first.map { ($0, contender.isSeries) }
        })
        return VoiceTitle.best(of: contenders, popularity: details.map { $0?.score ?? 0 }).map { matches[contenders[$0].indices[0]] }
    }

    private static func film(_ part: VoiceTitleRequest.Part, of title: String, in matches: [Match]) async -> Match? {
        let films = Array(matches.filter { !$0.candidate.isSeries && $0.englishID != nil }.prefix(40))
        let details = await details(films.map { ($0.englishID!, false) })
        let all = zip(films, details).map { film, details in
            VoiceTitle.Film(
                names: [film.candidate.englishName ?? film.name], popularity: details?.score ?? 0, released: details?.released,
                minutes: details?.runtime.flatMap { Int($0.prefix { $0.isNumber }) }, genres: details?.genre ?? []
            )
        }
        return VoiceTitle.film(part, of: title, in: all, today: today).map { films[$0] }
    }

    private static func details(_ titles: [(id: String, isSeries: Bool)?]) async -> [Details.Meta?] {
        await withTaskGroup(of: (Int, Details.Meta?).self) { group in
            for case (let index, let title?) in titles.enumerated() {
                group.addTask {
                    let answer: Details? = await load("/meta/\(title.isSeries ? "series" : "movie")/\(title.id).json")
                    return (index, answer?.meta)
                }
            }
            var all = [Details.Meta?](repeating: nil, count: titles.count)
            for await (index, meta) in group { all[index] = meta }
            return all
        }
    }
}
