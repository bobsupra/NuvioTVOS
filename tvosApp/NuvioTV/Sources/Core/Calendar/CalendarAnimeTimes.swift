import Foundation

/// Moves Japanese anime onto the local day they actually air and adds the
/// broadcast time. TMDB dates anime by the Japanese broadcast day, so late
/// night shows land a day late here.
///
/// TMDB/IMDb id → AniList ids via arm-server (all seasons of the show), then
/// one AniList query for the airing schedule of all of them. Episodes are
/// matched by date, not number: AniList numbers each cour on its own while
/// TMDB counts per season. A date TMDB has wrong by a few days is put right by
/// the episode number. Shows left without a time are looked up once more, by
/// TheTVDB id and as the sequel of a season already known. Anything that
/// doesn't match keeps its TMDB date.
struct CalendarAnimeTimes: Sendable {
    let http: CalendarAnimeHTTPClient
    var timeZone: TimeZone = .current
    var cache: AniListIdCache = .shared
    static let maxConcurrent = 4
    static let maxPages = 20
    /// How far TMDB's date may be off for an episode found by its number:
    /// less than a week, so a weekly show's next episode never fits.
    static let numberTolerance = 6
    /// Later seasons followed from a known one: S1 known, S3 airing.
    static let sequelSteps = 2

    init(http: CalendarAnimeHTTPClient = CalendarAnimeURLSessionClient(),
         timeZone: TimeZone = .current,
         cache: AniListIdCache = .shared) {
        self.http = http
        self.timeZone = timeZone
        self.cache = cache
    }

    /// AniList ids per TMDB show, kept for the app session.
    actor AniListIdCache {
        static let shared = AniListIdCache()
        private var values: [Int: [Int]] = [:]
        /// Shows looked up by every way there is, whatever came out.
        private var exhausted = Set<Int>()
        func get(_ tmdbId: Int) -> [Int]? { values[tmdbId] }
        func set(_ tmdbId: Int, _ ids: [Int]) { values[tmdbId] = ids }
        func isExhausted(_ tmdbId: Int) -> Bool { exhausted.contains(tmdbId) }
        func markExhausted(_ tmdbId: Int) { exhausted.insert(tmdbId) }
    }

    struct Airing: Hashable, Sendable {
        let mediaId: Int
        let episode: Int?
        let at: Date
    }

    /// - Parameters:
    ///   - tvdbID: the TheTVDB id of a TMDB show, asked for only when the other
    ///     ids found no broadcast.
    ///   - previous: the entries of the last calendar by id. When AniList or
    ///     arm doesn't answer, their times stay instead of vanishing.
    func apply(
        to entries: [CalendarEntry],
        imdbByTmdb: [Int: String],
        first: CalendarDay,
        last: CalendarDay,
        tvdbID: (@Sendable (Int) async -> Int?)? = nil,
        previous: [String: CalendarEntry] = [:]
    ) async -> [CalendarEntry] {
        let animeShows = Set(entries.filter { $0.isAnime && $0.kind == .series }.map(\.tmdbId))
        guard !animeShows.isEmpty else { return entries }

        let anilist = await anilistIds(for: Array(animeShows), imdbByTmdb: imdbByTmdb)
        var showByMedia: [Int: Int] = [:]
        for (tmdb, ids) in anilist {
            for id in ids where showByMedia[id] == nil { showByMedia[id] = tmdb }
        }
        let unanswered = animeShows.subtracting(anilist.keys)

        // One day of margin on both sides of the period.
        let from = first.adding(days: -1).startDate(in: timeZone)
        let to = last.adding(days: 2).startDate(in: timeZone)
        var byShow: [Int: [Airing]] = [:]
        if !showByMedia.isEmpty {
            guard let airings = try? await schedule(mediaIds: Array(showByMedia.keys), from: from, to: to) else {
                return Self.keepingTimes(of: previous, in: entries, shows: animeShows)
            }
            for airing in airings {
                if let tmdb = showByMedia[airing.mediaId] { byShow[tmdb, default: []].append(airing) }
            }
        }
        let matched = Self.match(entries, airings: byShow, timeZone: timeZone)

        // Shows with episodes left over: other ids, and seasons their ids don't name yet.
        var missing: [Int] = []
        for show in Set(matched.filter { $0.isAnime && $0.kind == .series && $0.airTime == nil }.map(\.tmdbId)).sorted()
        where !unanswered.contains(show) {
            if await !cache.isExhausted(show) { missing.append(show) }
        }
        let (found, open) = await furtherIds(for: missing, known: anilist, tvdbID: tvdbID)
        for (show, ids) in found {
            for id in ids where showByMedia[id] == nil { showByMedia[id] = show }
        }
        let further = found.values.flatMap { $0 }.filter { anilistIdIsNew($0, in: anilist) }
        guard !further.isEmpty else {
            return Self.keepingTimes(of: previous, in: matched, shows: unanswered.union(open))
        }
        guard let airings = try? await schedule(mediaIds: further, from: from, to: to) else {
            return Self.keepingTimes(of: previous, in: matched, shows: unanswered.union(missing))
        }
        for airing in airings {
            if let tmdb = showByMedia[airing.mediaId] { byShow[tmdb, default: []].append(airing) }
        }
        return Self.keepingTimes(
            of: previous, in: Self.match(entries, airings: byShow, timeZone: timeZone), shows: unanswered.union(open)
        )
    }

    private func anilistIdIsNew(_ id: Int, in known: [Int: [Int]]) -> Bool {
        !known.values.contains { $0.contains(id) }
    }

    /// Entries of `shows` nothing is known about this time, with the day and
    /// time the last calendar had for them.
    static func keepingTimes(
        of previous: [String: CalendarEntry], in entries: [CalendarEntry], shows: Set<Int>
    ) -> [CalendarEntry] {
        guard !previous.isEmpty, !shows.isEmpty else { return entries }
        return entries.map { entry in
            guard entry.isAnime, entry.airTime == nil, shows.contains(entry.tmdbId),
                  let old = previous[entry.id], old.airTime != nil, old.airTimeSource == .anilist,
                  abs(old.date.days(until: entry.date)) <= numberTolerance else { return entry }
            var kept = entry
            kept.date = old.date
            kept.airTime = old.airTime
            kept.airTimeSource = old.airTimeSource
            return kept
        }
    }

    /// For each anime episode take an unused airing of the same show on the
    /// TMDB day or the day before (Japan is ahead of Europe and America),
    /// preferring the same episode number, then the closer day. An episode
    /// with none takes the airing of its own number up to
    /// `numberTolerance` days away: TMDB's date is wrong then.
    static func match(
        _ entries: [CalendarEntry], airings: [Int: [Airing]], timeZone: TimeZone, source: CalendarTimeSource = .anilist
    ) -> [CalendarEntry] {
        var used = Set<Airing>()
        var result = entries
        func take(_ airing: Airing, for index: Int) {
            used.insert(airing)
            result[index].date = CalendarDay(date: airing.at, timeZone: timeZone)
            result[index].airTime = airing.at
            result[index].airTimeSource = source
        }
        let order = result.indices
            .filter { result[$0].isAnime && result[$0].airTime == nil && airings[result[$0].tmdbId] != nil }
            .sorted { (result[$0].date, result[$0].episodeNumber ?? 0) < (result[$1].date, result[$1].episodeNumber ?? 0) }
        for index in order {
            let entry = result[index]
            let candidates = (airings[entry.tmdbId] ?? []).filter { airing in
                guard !used.contains(airing) else { return false }
                let local = CalendarDay(date: airing.at, timeZone: timeZone)
                return local == entry.date || local == entry.date.adding(days: -1)
            }
            let best = candidates.min { a, b in
                let aSame = a.episode == entry.episodeNumber
                let bSame = b.episode == entry.episodeNumber
                if aSame != bSame { return aSame }
                let aDay = CalendarDay(date: a.at, timeZone: timeZone) == entry.date
                let bDay = CalendarDay(date: b.at, timeZone: timeZone) == entry.date
                if aDay != bDay { return aDay }
                return a.at < b.at
            }
            if let best { take(best, for: index) }
        }
        for index in order where result[index].airTime == nil {
            let entry = result[index]
            func gap(_ airing: Airing) -> Int {
                abs(CalendarDay(date: airing.at, timeZone: timeZone).days(until: entry.date))
            }
            let best = (airings[entry.tmdbId] ?? [])
                .filter { $0.episode != nil && $0.episode == entry.episodeNumber && !used.contains($0) && gap($0) <= numberTolerance }
                .min { (gap($0), $0.at) < (gap($1), $1.at) }
            if let best { take(best, for: index) }
        }
        return result
    }

    // MARK: - arm-server

    func anilistIds(for shows: [Int], imdbByTmdb: [Int: String]) async -> [Int: [Int]] {
        var result: [Int: [Int]] = [:]
        var pending: [Int] = []
        for show in shows {
            if let cached = await cache.get(show) { result[show] = cached } else { pending.append(show) }
        }
        await withTaskGroup(of: (Int, [Int]?).self) { group in
            var index = 0
            while index < min(Self.maxConcurrent, pending.count) {
                let show = pending[index]
                let imdb = imdbByTmdb[show]
                group.addTask { (show, await lookup(tmdbId: show, imdbId: imdb)) }
                index += 1
            }
            while let pair = await group.next() {
                if let ids = pair.1 {
                    result[pair.0] = ids
                    await cache.set(pair.0, ids)
                }
                if index < pending.count {
                    let show = pending[index]
                    let imdb = imdbByTmdb[show]
                    group.addTask { (show, await lookup(tmdbId: show, imdbId: imdb)) }
                    index += 1
                }
            }
        }
        return result
    }

    /// The AniList offline tables first (no request; anibridge knows new seasons arm doesn't),
    /// then arm-server. nil = arm didn't answer (try again next load); [] = arm doesn't know it.
    func lookup(tmdbId: Int, imdbId: String?) async -> [Int]? {
        let offline = await AniListOfflineMaps.shared.aniListIDs(tmdbTV: tmdbId, imdb: imdbId.flatMap(NuvioMeta.canonicalImdbID(from:)))
        if !offline.isEmpty { return offline }
        let byTmdb = await armIds(path: "themoviedb", id: String(tmdbId))
        if let byTmdb, !byTmdb.isEmpty { return byTmdb }
        guard let imdbId, imdbId.hasPrefix("tt") else { return byTmdb }
        let byImdb = await armIds(path: "imdb", id: imdbId)
        if let byImdb { return byImdb }
        return byTmdb
    }

    /// AniList ids for shows none of whose known ids has a broadcast, on top of
    /// the known ones: by TheTVDB id (arm knows some new shows by that alone),
    /// then the seasons after the known ones. Each show is tried once per
    /// session; one that got no answer (`open`) is tried again next time.
    func furtherIds(
        for shows: [Int], known: [Int: [Int]], tvdbID: (@Sendable (Int) async -> Int?)?
    ) async -> (ids: [Int: [Int]], open: Set<Int>) {
        guard !shows.isEmpty else { return ([:], []) }
        var ids: [Int: [Int]] = [:]
        var answered = Set(shows)
        await withTaskGroup(of: (Int, [Int]?).self) { group in
            var waiting = shows[...]
            func next() {
                guard let show = waiting.popFirst() else { return }
                group.addTask { (show, await byTvdb(show: show, tvdbID: tvdbID)) }
            }
            for _ in 0..<Self.maxConcurrent { next() }
            while let (show, found) = await group.next() {
                if found == nil { answered.remove(show) }
                var all = known[show] ?? []
                for id in found ?? [] where !all.contains(id) { all.append(id) }
                ids[show] = all
                next()
            }
        }

        var pending: [Int: Int] = [:]
        for (show, all) in ids { for id in all { pending[id] = show } }
        for _ in 0..<Self.sequelSteps where !pending.isEmpty {
            guard let sequels = await sequels(of: Array(pending.keys)) else {
                answered = []
                break
            }
            var next: [Int: Int] = [:]
            for (id, later) in sequels {
                guard let show = pending[id] else { continue }
                for sequel in later where ids[show]?.contains(sequel) != true {
                    ids[show, default: []].append(sequel)
                    next[sequel] = show
                }
            }
            pending = next
        }

        for show in answered {
            await cache.set(show, ids[show] ?? [])
            await cache.markExhausted(show)
        }
        return (ids, Set(shows).subtracting(answered))
    }

    /// nil = no answer; [] = TMDB or arm has no TheTVDB id for it.
    private func byTvdb(show: Int, tvdbID: (@Sendable (Int) async -> Int?)?) async -> [Int]? {
        guard let tvdb = await tvdbID?(show) else { return [] }
        let offline = await AniListOfflineMaps.shared.aniListIDs(tvdb: tvdb)
        return offline.isEmpty ? await armIds(path: "thetvdb", id: String(tvdb)) : offline
    }

    private func armIds(path: String, id: String) async -> [Int]? {
        var components = URLComponents(string: "https://arm.haglund.dev/api/v2/\(path)")!
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        guard let url = components.url,
              let response = try? await http.getWithoutRedirect(url, headers: ["Accept": "application/json"]) else {
            return nil
        }
        if response.1 == 404 { return [] }
        guard (200..<300).contains(response.1) else { return nil }
        return Self.parseArmIds(response.0)
    }

    /// AniList ids from an arm answer: an array of mapping objects (or one).
    static func parseArmIds(_ data: Data) -> [Int] {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return [] }
        let list: [[String: Any]]
        if let array = object as? [[String: Any]] {
            list = array
        } else if let single = object as? [String: Any] {
            list = [single]
        } else {
            return []
        }
        var seen = Set<Int>()
        return list.compactMap { $0["anilist"] as? Int }.filter { seen.insert($0).inserted }
    }

    // MARK: - AniList

    static let query = """
    query ($page: Int, $ids: [Int], $from: Int, $to: Int) {
      Page(page: $page, perPage: 50) {
        pageInfo { hasNextPage }
        airingSchedules(mediaId_in: $ids, airingAt_greater: $from, airingAt_lesser: $to, sort: TIME) {
          airingAt
          episode
          mediaId
        }
      }
    }
    """

    static let sequelsQuery = """
    query ($page: Int, $ids: [Int]) {
      Page(page: $page, perPage: 50) {
        pageInfo { hasNextPage }
        media(id_in: $ids, type: ANIME) {
          id
          relations { edges { relationType node { id type format } } }
        }
      }
    }
    """

    private struct SequelsResponse: Decodable {
        struct DataBlock: Decodable { let Page: PageBlock? }
        struct PageBlock: Decodable {
            let pageInfo: ScheduleResponse.PageInfo?
            let media: [Media]?
        }
        struct Media: Decodable {
            let id: Int
            let relations: CalendarAnimeToday.AniList.Relations?
        }
        let data: DataBlock?
    }

    /// The next seasons of AniList entries (no films or specials); nil when
    /// AniList didn't answer.
    private func sequels(of ids: [Int]) async -> [Int: [Int]]? {
        var result: [Int: [Int]] = [:]
        for page in 1...Self.maxPages {
            let variables: [String: Any] = ["page": page, "ids": ids.sorted()]
            guard let body = try? JSONSerialization.data(withJSONObject: ["query": Self.sequelsQuery, "variables": variables]),
                  let (data, status) = try? await http.post(CalendarAnimeToday.AniList.endpoint, json: body),
                  (200..<300).contains(status),
                  let block = try? JSONDecoder().decode(SequelsResponse.self, from: data).data?.Page else { return nil }
            for media in block.media ?? [] {
                result[media.id] = (media.relations?.edges ?? []).compactMap { edge in
                    guard edge.relationType == "SEQUEL", let node = edge.node, node.type == nil || node.type == "ANIME",
                          node.format.map(CalendarAnimeToday.AniList.seasonFormats.contains) ?? true else { return nil }
                    return node.id
                }
            }
            if block.pageInfo?.hasNextPage != true { break }
        }
        return result
    }

    struct ScheduleResponse: Decodable {
        struct DataBlock: Decodable { let Page: PageBlock? }
        struct PageBlock: Decodable {
            let pageInfo: PageInfo?
            let airingSchedules: [Item]?
        }
        struct PageInfo: Decodable { let hasNextPage: Bool? }
        struct Item: Decodable {
            let airingAt: Int
            let episode: Int?
            let mediaId: Int
        }
        let data: DataBlock?
    }

    func schedule(mediaIds: [Int], from: Date, to: Date) async throws -> [Airing] {
        var result: [Airing] = []
        for page in 1...Self.maxPages {
            let variables: [String: Any] = [
                "page": page,
                "ids": mediaIds.sorted(),
                "from": Int(from.timeIntervalSince1970) - 1,
                "to": Int(to.timeIntervalSince1970),
            ]
            let body = try JSONSerialization.data(withJSONObject: ["query": Self.query, "variables": variables])
            let (data, status) = try await http.post(CalendarAnimeToday.AniList.endpoint, json: body)
            guard (200..<300).contains(status) else { throw CalendarTmdbError.http(status) }
            let decoded = try JSONDecoder().decode(ScheduleResponse.self, from: data)
            let block = decoded.data?.Page
            for item in block?.airingSchedules ?? [] {
                result.append(Airing(mediaId: item.mediaId, episode: item.episode,
                                     at: Date(timeIntervalSince1970: TimeInterval(item.airingAt))))
            }
            if block?.pageInfo?.hasNextPage != true { break }
        }
        return result
    }
}
