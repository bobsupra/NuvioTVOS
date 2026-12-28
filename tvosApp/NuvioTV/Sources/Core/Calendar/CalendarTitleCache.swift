import Foundation

/// TMDB's last answer for each title of the calendar, on disk, so a load asks
/// only for the ones that may have changed since. The calendar loads often
/// (each finished episode changes its sources), and a big library is hundreds
/// of requests each time.
///
/// Holds TMDB's data, not entries: the period, the region and the names in
/// the library are applied anew every time.
actor CalendarTitleCache {
    static let shared = CalendarTitleCache(fileURL: FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("calendar-tmdb-v1.json"))

    /// What the calendar needs of one title.
    struct Title: Codable, Sendable {
        var show: CalendarTmdb.TvDetails?
        /// Of the seasons in `seasons`, from `first` on.
        var episodes: [CalendarTmdb.Episode] = []
        var seasons: Set<Int> = []
        var movie: CalendarTmdb.MovieDetails?
    }

    private struct Record: Codable {
        var fetchedAt: Date
        var language: String
        /// Movies: the region whose dates were kept.
        var region: String
        /// Episodes before this day were left out.
        var first: CalendarDay
        var title: Title
    }

    /// Nothing is trusted for longer; titles no longer followed go then.
    private static let keptFor: TimeInterval = 14 * 24 * 3600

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

    // MARK: When a title is asked for again

    /// How long an answer is good for:
    /// - with an episode in the last days or the coming ones, six hours: dates
    ///   move and names come in around the broadcast;
    /// - a show that has ended, or a movie long out, a week;
    /// - anything else (a new season or a disc date may be announced), a day.
    static func lifetime(of title: Title, today: CalendarDay) -> TimeInterval {
        let hour: TimeInterval = 3600
        if let show = title.show {
            let days = (title.episodes + [show.lastEpisodeToAir, show.nextEpisodeToAir].compactMap { $0 })
                .compactMap { CalendarDay(iso: $0.airDate) }
                .map { today.days(until: $0) }
            if days.contains(where: { (-3...10).contains($0) }) { return 6 * hour }
            let isOver = ["ended", "canceled"].contains(show.status?.lowercased() ?? "")
            return isOver && !days.contains { $0 > 0 } ? 7 * 24 * hour : 24 * hour
        }
        let releases = (title.movie?.releaseDates?.results ?? []).flatMap { $0.releaseDates ?? [] }
        let days = (releases.map(\.releaseDate) + [title.movie?.releaseDate])
            .compactMap { CalendarDay(iso: $0) }
            .map { today.days(until: $0) }
        // A digital or disc date usually follows within months of the cinema.
        guard let latest = days.max(), latest < -180 else { return 24 * hour }
        return 7 * 24 * hour
    }

    /// Titles fetched together shouldn't all come due together.
    private static func spread(_ key: String) -> Double {
        let sum = key.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 1009 }
        return 0.85 + 0.3 * Double(sum % 31) / 30
    }

    // MARK: Store

    /// The answer kept for a title, while it's good and covers the period.
    func title(
        _ key: String, language: String, region: String, first: CalendarDay, last: CalendarDay
    ) -> Title? {
        loadIfNeeded()
        guard let record = store[key], record.language == language, record.first <= first,
              record.title.movie == nil || record.region == region else { return nil }
        let now = now()
        let age = now.timeIntervalSince(record.fetchedAt)
        let lifetime = Self.lifetime(of: record.title, today: CalendarDay(date: now))
        guard age >= 0, age < lifetime * Self.spread(key) else { return nil }
        // A new month can bring in a season not read yet.
        if let show = record.title.show {
            let needed = CalendarBuilder.seasonsToFetch(for: show, first: first, last: last)
            guard record.title.seasons.isSuperset(of: needed) else { return nil }
        }
        return record.title
    }

    /// A show's IMDb and TheTVDB ids. Those don't change: its age doesn't matter.
    func externalIds(tmdbShow: Int) -> CalendarTmdb.ExternalIds? {
        loadIfNeeded()
        return store["\(CalendarMediaKind.series.rawValue):\(tmdbShow)"]?.title.show?.externalIds
    }

    func set(_ key: String, _ title: Title, language: String, region: String, first: CalendarDay) {
        loadIfNeeded()
        var title = title
        title.episodes = title.episodes.filter { episode in
            CalendarDay(iso: episode.airDate).map { $0 >= first } == true
        }
        title.show = title.show?.trimmed
        title.movie = title.movie?.trimmed(to: [region.uppercased(), CalendarBuilder.fallbackRegion])
        store[key] = Record(fetchedAt: now(), language: language, region: region, first: first, title: title)
        dirty = true
    }

    /// The answer no longer holds: TMDB doesn't have the title any more.
    func remove(_ key: String) {
        loadIfNeeded()
        if store.removeValue(forKey: key) != nil { dirty = true }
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
        let now = now()
        store = store.filter { now.timeIntervalSince($0.value.fetchedAt) < Self.keptFor }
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
