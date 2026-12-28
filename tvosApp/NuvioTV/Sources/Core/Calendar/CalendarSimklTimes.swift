import Foundation

/// Adds the air time to episodes neither AniList nor TVmaze has one for:
/// mostly those of streaming services, which release at a set hour TVmaze
/// leaves out, and anime AniList can't be matched to.
///
/// The source is Simkl's public calendar: two files for everybody (series and
/// anime, from yesterday to a month ahead), rebuilt every six hours, and one
/// per month for the days before. No sign-in; Simkl asks for the client ID,
/// so it's used only once the viewer has entered theirs in Settings, and is
/// named where its times are shown.
struct CalendarSimklTimes: Sendable {
    let http: CalendarAnimeHTTPClient
    let clientID: String
    var timeZone: TimeZone
    var cache: CalendarSimklCache

    static let baseURL = URL(string: "https://data.simkl.in/calendar/v2")!
    /// The days the files cover, counted from today.
    static let coveredDays = -1...33

    init(http: CalendarAnimeHTTPClient = CalendarAnimeURLSessionClient(),
         clientID: String = SimklConfig.clientID,
         timeZone: TimeZone = .current,
         cache: CalendarSimklCache = .shared) {
        self.http = http
        self.clientID = clientID
        self.timeZone = timeZone
        self.cache = cache
    }

    enum List: String, Codable, CaseIterable, Sendable {
        case tv
        case anime
    }

    struct Airing: Codable, Hashable, Sendable {
        /// Simkl numbers anime per title, as AniList does: no season.
        let season: Int?
        let number: Int
        /// The date in the show's own country ("2026-10-22"), as TMDB has it.
        let airdate: String
        /// nil when Simkl has the day only.
        let at: Date?
    }

    struct Show: Codable, Hashable, Sendable {
        let simkl: Int
        var tmdb: Int?
        var imdb: String?
        var airings: [Airing]
    }

    /// A month's file. They hold every show there is (several MB), so one is
    /// asked for only when a followed show lacks a time in it.
    struct Month: Hashable, Sendable {
        let year: Int
        let month: Int

        /// The months an episode of that day can be in: the file goes by the
        /// time, which is a day later for an evening in America.
        static func of(_ day: CalendarDay) -> Set<Month> {
            let next = day.adding(days: 1)
            return [Month(year: day.year, month: day.month), Month(year: next.year, month: next.month)]
        }
    }

    static func isEligible(_ entry: CalendarEntry) -> Bool {
        entry.kind == .series && entry.airTime == nil && entry.episodeNumber != nil && !entry.isFromAniList
    }

    /// - Parameter imdbByTmdb: the library's IMDb ids, for shows Simkl has
    ///   without a TMDB id.
    func apply(to entries: [CalendarEntry], imdbByTmdb: [Int: String], today: CalendarDay) async -> [CalendarEntry] {
        guard !clientID.isEmpty else { return entries }
        let eligible = entries.filter(Self.isEligible)
        let followed = Set(entries.map(\.tmdbId))
        var result = entries
        for list in List.allCases {
            let wanted = eligible.filter { $0.isAnime == (list == .anime) }
            guard !wanted.isEmpty else { continue }
            var shows = await cache.shows(list)
            if wanted.contains(where: { Self.coveredDays.contains(today.days(until: $0.date)) }) {
                shows = await self.shows(list, keeping: followed)
            }
            // Earlier days: what the file had when they were ahead, then their month's.
            let past = wanted.filter { today.days(until: $0.date) < Self.coveredDays.lowerBound }
            let known = Self.airings(of: Set(past.map(\.tmdbId)), in: shows, imdbByTmdb: imdbByTmdb)
            var missing: [Month: Set<Int>] = [:]
            for entry in past where !(known[entry.tmdbId] ?? []).contains(where: { airing in
                airing.number == entry.episodeNumber && (airing.season == nil || airing.season == entry.seasonNumber)
            }) {
                for month in Month.of(entry.date) { missing[month, default: []].insert(entry.tmdbId) }
            }
            for (month, ids) in missing {
                await addMonth(month, list, for: ids, imdbByTmdb: imdbByTmdb)
            }
            shows += await cache.monthShows(list)
            guard !shows.isEmpty else { continue }
            let byTmdb = Self.airings(of: Set(wanted.map(\.tmdbId)), in: shows, imdbByTmdb: imdbByTmdb)
            switch list {
            case .tv:
                result = CalendarTvmazeTimes.match(
                    result,
                    airings: byTmdb.mapValues { found in
                        found.compactMap { airing in
                            airing.season.map {
                                CalendarTvmazeTimes.Airing(season: $0, number: airing.number, airdate: airing.airdate, at: airing.at)
                            }
                        }
                    },
                    timeZone: timeZone, source: .simkl
                )
            case .anime:
                result = CalendarAnimeTimes.match(
                    result,
                    airings: byTmdb.mapValues { found in
                        found.compactMap { airing in
                            airing.at.map { CalendarAnimeTimes.Airing(mediaId: 0, episode: airing.number, at: $0) }
                        }
                    },
                    timeZone: timeZone, source: .simkl
                )
            }
        }
        await cache.flush()
        return result
    }

    /// A TMDB show's airings; a show split into several titles gets them all.
    /// An episode listed twice for a title counts where it comes first.
    static func airings(of ids: Set<Int>, in shows: [Show], imdbByTmdb: [Int: String]) -> [Int: [Airing]] {
        var tmdbByImdb: [String: Int] = [:]
        for id in ids { if let imdb = imdbByTmdb[id] { tmdbByImdb[imdb] = id } }
        var result: [Int: [Airing]] = [:]
        var listed = Set<[Int]>()
        for show in shows {
            guard let id = show.tmdb.flatMap({ ids.contains($0) ? $0 : nil }) ?? show.imdb.flatMap({ tmdbByImdb[$0] }) else {
                continue
            }
            result[id, default: []] += show.airings.filter {
                listed.insert([show.simkl, $0.season ?? -1, $0.number]).inserted
            }
        }
        return result
    }

    // MARK: - The files

    /// The file's shows, downloaded when the kept ones are older than Simkl's
    /// own six hours. Without an answer the kept ones do.
    private func shows(_ list: List, keeping followed: Set<Int>) async -> [Show] {
        if await cache.isFresh(list) { return await cache.shows(list) }
        guard let data = await download(list) else { return await cache.shows(list) }
        let found = Self.parse(data, list: list)
        guard !found.isEmpty else { return await cache.shows(list) }
        return await cache.replace(list, with: found, keeping: followed)
    }

    /// Adds a past month's times of the given shows, once for each of them.
    private func addMonth(_ month: Month, _ list: List, for ids: Set<Int>, imdbByTmdb: [Int: String]) async {
        let new = ids.subtracting(await cache.askedShows(month, list))
        guard !new.isEmpty, let data = await download(list, month: month) else { return }
        let all = Self.parse(data, list: list)
        guard !all.isEmpty else { return }
        let imdbs = Set(new.compactMap { imdbByTmdb[$0] })
        let found = all.filter { show in
            show.tmdb.map(new.contains) == true || show.imdb.map(imdbs.contains) == true
        }
        await cache.addMonth(month, list, shows: found, asked: new)
    }

    private func download(_ list: List, month: Month? = nil) async -> Data? {
        let folder = month.map { "\($0.year)/\($0.month)/" } ?? ""
        var components = URLComponents(
            url: Self.baseURL.appendingPathComponent("\(folder)\(list.rawValue).json"), resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "app-name", value: SimklConfig.appName),
            URLQueryItem(name: "app-version", value: SimklConfig.appVersion),
        ]
        guard let url = components.url, !Task.isCancelled,
              let response = try? await http.getWithoutRedirect(
                url, headers: ["User-Agent": SimklConfig.userAgent, "Accept": "application/json"]
              ),
              response.1 == 200 else { return nil }
        return response.0
    }

    /// `has_time` false means only the day is known. The day is then the one
    /// in New York, and in Tokyo for anime, as Simkl writes them.
    static func parse(_ data: Data, list: List) -> [Show] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let calendar = root["calendar"] as? [[String: Any]],
              let metadata = root["metadata"] as? [String: Any] else { return [] }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let home = TimeZone(identifier: list == .anime ? "Asia/Tokyo" : "America/New_York") ?? .gmt
        var airings: [Int: [Airing]] = [:]
        for item in calendar {
            guard let simkl = number(item["simkl_id"]),
                  let episode = item["episode"] as? [String: Any], let number = number(episode["episode"]),
                  let date = (item["date"] as? String).flatMap(formatter.date(from:)) else { continue }
            airings[simkl, default: []].append(Airing(
                season: Self.number(episode["season"]),
                number: number,
                airdate: CalendarDay(date: date, timeZone: home).iso,
                at: (item["has_time"] as? Bool) == false ? nil : date
            ))
        }
        return airings.compactMap { simkl, list -> Show? in
            guard let ids = (metadata[String(simkl)] as? [String: Any])?["ids"] as? [String: Any] else { return nil }
            let tmdb = number(ids["tmdb"])
            let imdb = (ids["imdb"] as? String).flatMap { NuvioMeta.canonicalImdbID(from: $0) }
            guard tmdb != nil || imdb != nil else { return nil }
            return Show(simkl: simkl, tmdb: tmdb, imdb: imdb, airings: list)
        }.sorted { $0.simkl < $1.simkl }
    }

    /// Simkl writes ids as text in some places and as numbers in others.
    private static func number(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? String).flatMap(Int.init)
    }
}

/// Simkl's two calendar files as last downloaded, on disk, with the earlier
/// airings of followed shows the files have dropped since, and those found in
/// the files of past months.
actor CalendarSimklCache {
    static let shared = CalendarSimklCache(fileURL: FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("calendar-simkl-v1.json"))

    /// Simkl rebuilds the files every six hours.
    static let lifetime: TimeInterval = 6 * 3600
    /// The calendar goes back to the first day of last month.
    static let keptDays = 62

    private struct Record: Codable {
        var fetchedAt: Date
        var shows: [CalendarSimklTimes.Show]
        /// The shows a month's file was read for (TMDB ids).
        var asked: Set<Int>?
    }

    private let fileURL: URL?
    private let now: @Sendable () -> Date
    private var store: [String: Record] = [:]
    private var loaded = false
    private var dirty = false

    /// `fileURL` nil keeps everything in memory (tests).
    init(fileURL: URL?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.now = now
    }

    func isFresh(_ list: CalendarSimklTimes.List) -> Bool {
        loadIfNeeded()
        guard let record = store[list.rawValue] else { return false }
        return now().timeIntervalSince(record.fetchedAt) < Self.lifetime
    }

    func shows(_ list: CalendarSimklTimes.List) -> [CalendarSimklTimes.Show] {
        loadIfNeeded()
        return store[list.rawValue]?.shows ?? []
    }

    /// Takes a new file; the shows in `followed` keep their airings from
    /// before its first day.
    func replace(
        _ list: CalendarSimklTimes.List, with shows: [CalendarSimklTimes.Show], keeping followed: Set<Int>
    ) -> [CalendarSimklTimes.Show] {
        loadIfNeeded()
        let firstDay = shows.flatMap(\.airings).map(\.airdate).min() ?? ""
        let oldest = CalendarDay(date: now()).adding(days: -Self.keptDays).iso
        var merged = shows
        var index = Dictionary(uniqueKeysWithValues: shows.indices.map { (shows[$0].simkl, $0) })
        for old in store[list.rawValue]?.shows ?? [] where old.tmdb.map(followed.contains) == true {
            let position = index[old.simkl]
            // An episode the new file has was moved: its old date is no longer right.
            let listed = Set((position.map { merged[$0].airings } ?? []).map { [$0.season ?? -1, $0.number] })
            let earlier = old.airings.filter {
                $0.at != nil && $0.airdate < firstDay && $0.airdate >= oldest
                    && !listed.contains([$0.season ?? -1, $0.number])
            }
            guard !earlier.isEmpty else { continue }
            if let position {
                merged[position].airings = earlier + merged[position].airings
            } else {
                index[old.simkl] = merged.count
                merged.append(CalendarSimklTimes.Show(simkl: old.simkl, tmdb: old.tmdb, imdb: old.imdb, airings: earlier))
            }
        }
        store[list.rawValue] = Record(fetchedAt: now(), shows: merged)
        dirty = true
        return merged
    }

    private static func key(_ month: CalendarSimklTimes.Month, _ list: CalendarSimklTimes.List) -> String {
        "\(list.rawValue)-" + CalendarDay(year: month.year, month: month.month, day: 1).iso
    }

    func askedShows(_ month: CalendarSimklTimes.Month, _ list: CalendarSimklTimes.List) -> Set<Int> {
        loadIfNeeded()
        return store[Self.key(month, list)]?.asked ?? []
    }

    func monthShows(_ list: CalendarSimklTimes.List) -> [CalendarSimklTimes.Show] {
        loadIfNeeded()
        return store.keys.filter { $0.hasPrefix("\(list.rawValue)-") }.sorted().flatMap { store[$0]?.shows ?? [] }
    }

    func addMonth(
        _ month: CalendarSimklTimes.Month, _ list: CalendarSimklTimes.List,
        shows: [CalendarSimklTimes.Show], asked: Set<Int>
    ) {
        loadIfNeeded()
        let oldest = CalendarDay(date: now()).adding(days: -2 * Self.keptDays).iso
        store = store.filter { key, _ in !key.hasPrefix("\(list.rawValue)-") || key.dropFirst(list.rawValue.count + 1) >= oldest }
        var record = store[Self.key(month, list)] ?? Record(fetchedAt: now(), shows: [], asked: [])
        record.fetchedAt = now()
        record.shows += shows
        record.asked = (record.asked ?? []).union(asked)
        store[Self.key(month, list)] = record
        dirty = true
    }

    /// Settings → Clear cache.
    func clear() {
        store = [:]
        loaded = true
        dirty = false
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    func flush() {
        guard dirty, let fileURL else { return }
        if let data = try? JSONEncoder().encode(store) { try? data.write(to: fileURL, options: .atomic) }
        dirty = false
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Record].self, from: data) else { return }
        store = decoded
    }
}
