import Foundation

struct RecapPosterArtwork: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let posterUrl: String?
    let fallbackPosterUrl: String?
}

struct RecapTitleRank: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let watchCount: Int
    let watchSeconds: Double
    let year: Int?
    let posterUrl: String?
    let fallbackPosterUrl: String?
    let backgroundUrl: String?
}

struct RecapSeriesRank: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let episodesWatched: Int
    let watchSeconds: Double
    let year: Int?
    let posterUrl: String?
    let fallbackPosterUrl: String?
    let backgroundUrl: String?
}

struct RecapGenreStat: Identifiable, Equatable, Sendable {
    var id: String { name.lowercased() }
    let name: String
    let watchSeconds: Double
    let share: Double
    let itemCount: Int
}

struct RecapLiveChannelRank: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let group: String?
    let watchSeconds: Double
    let sessionCount: Int
    let logoUrl: String?
    let topProgrammeTitle: String?
}

struct RecapLiveProgrammeRank: Identifiable, Equatable, Sendable {
    var id: String { "\(channelName)|\(title)" }
    let title: String
    let channelName: String
    let watchSeconds: Double
    let sessionCount: Int
}

struct RecapMonthStat: Identifiable, Equatable, Sendable {
    var id: Int { month }
    let month: Int // 1...12
    let shortLabel: String
    let fullLabel: String
    let movieSeconds: Double
    let seriesSeconds: Double
    let liveTVSeconds: Double

    var totalSeconds: Double { movieSeconds + seriesSeconds + liveTVSeconds }
}

struct RecapTitleEra: Equatable, Sendable {
    let title: String
    let year: Int
}

struct RecapPersona: Equatable, Sendable {
    let badgeTitle: String
    let headline: String
    let detail: String
    let symbolName: String
}

struct YearRecapData: Equatable, Sendable {
    let year: Int
    let availableYears: [Int]
    let totalWatchSeconds: Double
    let movieWatchSeconds: Double
    let seriesWatchSeconds: Double
    let liveTVWatchSeconds: Double
    let moviesWatchedCount: Int
    let uniqueMoviesCount: Int
    let episodesWatchedCount: Int
    let uniqueSeriesCount: Int
    let liveTVSessionsCount: Int
    let uniqueLiveChannelsCount: Int
    let topMovies: [RecapTitleRank]
    let topSeries: [RecapSeriesRank]
    let topGenres: [RecapGenreStat]
    let topLiveChannels: [RecapLiveChannelRank]
    let topLiveCategories: [RecapGenreStat]
    let topLiveProgrammes: [RecapLiveProgrammeRank]
    let monthlyBreakdown: [RecapMonthStat]
    let peakMonth: RecapMonthStat?
    let activeDaysCount: Int
    let longestStreakDays: Int
    let viewingPersona: RecapPersona
    let peakHour: Int?
    let weekendShare: Double
    let averageReleaseYear: Int?
    let oldestTitle: RecapTitleEra?
    let newestTitle: RecapTitleEra?
    let heroPosters: [RecapPosterArtwork]
    let heroBackdropURLs: [String]

    var isEmpty: Bool {
        moviesWatchedCount == 0
            && episodesWatchedCount == 0
            && liveTVSessionsCount == 0
            && totalWatchSeconds < 60
    }

    var hasVODActivity: Bool {
        moviesWatchedCount > 0 || episodesWatchedCount > 0 || movieWatchSeconds > 0 || seriesWatchSeconds > 0
    }

    var hasLiveTVActivity: Bool {
        liveTVSessionsCount > 0 && liveTVWatchSeconds >= 10
    }
}

enum YearRecapBuilder {
    private static let defaultMovieDurationSeconds: Double = 105 * 60
    private static let defaultEpisodeDurationSeconds: Double = 42 * 60

    static func defaultTargetYear(now: Date = Date(), calendar: Calendar = .current) -> Int {
        calendar.component(.year, from: now)
    }

    static func load(
        year: Int? = nil,
        profileId: String? = nil,
        now: Date = Date()
    ) async -> YearRecapData {
        let resolvedProfileId = profileId ?? WatchedStore.activeProfileId
        let targetYear = year ?? defaultTargetYear(now: now)
        let settingsStore = ProfileSettings.store(for: resolvedProfileId)
        let activeSource = TraktSettingsStore.watchProgressSource(in: settingsStore)
        let customPosterPattern = settingsStore.string(forKey: SettingsKey.customPosterURLPattern) ?? ""
        let customPosterEnabledScreens = settingsStore.string(forKey: SettingsKey.customPosterEnabledScreens)

        return await Task.detached(priority: .userInitiated) {
            let watchedItems = WatchedStore.items(profileId: resolvedProfileId)
            let ledgerRecords = WatchProgressLedger.records(profileId: resolvedProfileId)
            let sessionEvents = WatchSessionLogStore.load(profileId: resolvedProfileId)
            return build(
                year: targetYear,
                watchedItems: watchedItems,
                ledgerRecords: ledgerRecords,
                sessionEvents: sessionEvents,
                activeSource: activeSource,
                customPosterPattern: customPosterPattern,
                customPosterEnabledScreens: customPosterEnabledScreens,
                now: now
            )
        }.value
    }

    static func availableYears(
        watchedItems: [WatchedStoreItem],
        ledgerRecords: [WatchProgressRecord],
        sessionEvents: [WatchSessionEvent],
        activeSource: TraktWatchProgressSource = .nuvioSync,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [Int] {
        var years = Set<Int>([defaultTargetYear(now: now, calendar: calendar)])

        func insertIfValid(_ date: Date) {
            let y = calendar.component(.year, from: date)
            if y >= 2000 && y <= 2100 {
                years.insert(y)
            }
        }

        for event in sessionEvents {
            insertIfValid(event.endedAt)
        }
        for item in watchedItems where item.isVisible(under: activeSource) {
            insertIfValid(effectiveWatchedDate(for: item, activeSource: activeSource))
        }
        for record in ledgerRecords where !WatchProgressLedger.isKnownRegressionFixture(contentId: record.contentId) {
            if record.position >= WatchProgressLedger.minimumTrackableSeconds {
                insertIfValid(record.lastWatchedAt)
            }
        }

        return years.sorted(by: >)
    }

    static func build(
        year: Int,
        watchedItems: [WatchedStoreItem],
        ledgerRecords: [WatchProgressRecord],
        sessionEvents: [WatchSessionEvent],
        activeSource: TraktWatchProgressSource = .nuvioSync,
        customPosterPattern: String = "",
        customPosterEnabledScreens: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> YearRecapData {
        let allYears = availableYears(
            watchedItems: watchedItems,
            ledgerRecords: ledgerRecords,
            sessionEvents: sessionEvents,
            activeSource: activeSource,
            now: now,
            calendar: calendar
        )

        // Index progress ledger records for runtime fallback and in-progress contributions.
        var ledgerByEpisodeKey: [String: WatchProgressRecord] = [:]
        var ledgerByTitleKey: [String: WatchProgressRecord] = [:]
        for record in ledgerRecords where !WatchProgressLedger.isKnownRegressionFixture(contentId: record.contentId) {
            let normId = normalizeContentId(record.contentId)
            let canonicalType = record.isSeries ? "series" : "movie"
            if let s = record.season, let e = record.episode {
                let key = "\(canonicalType)|\(normId)|s\(s)e\(e)"
                if let existing = ledgerByEpisodeKey[key], existing.lastWatchedAt >= record.lastWatchedAt {
                    continue
                }
                ledgerByEpisodeKey[key] = record
            } else {
                let key = "\(canonicalType)|\(normId)"
                if let existing = ledgerByTitleKey[key], existing.lastWatchedAt >= record.lastWatchedAt {
                    continue
                }
                ledgerByTitleKey[key] = record
            }
        }

        // Accumulators
        var movieSeconds: Double = 0
        var seriesSeconds: Double = 0
        var liveTVSeconds: Double = 0

        var moviesWatchedCount = 0
        var episodesWatchedCount = 0
        var liveTVSessionsCount = 0

        struct MovieAggregate {
            var id: String
            var rawContentId: String
            var imdbId: String?
            var tmdbId: Int?
            var title: String
            var watchCount: Int = 0
            var watchSeconds: Double = 0
            var year: Int?
            var posterUrl: String?
            var backgroundUrl: String?
        }

        struct SeriesAggregate {
            var id: String
            var rawContentId: String
            var imdbId: String?
            var tmdbId: Int?
            var title: String
            var episodeKeys: Set<String> = []
            var episodePlays: Int = 0
            var watchSeconds: Double = 0
            var year: Int?
            var posterUrl: String?
            var backgroundUrl: String?
        }

        struct GenreAggregate {
            var displayName: String
            var watchSeconds: Double = 0
            var contentIds: Set<String> = []
        }

        struct LiveChannelAggregate {
            var id: String
            var name: String
            var group: String?
            var watchSeconds: Double = 0
            var sessionCount: Int = 0
            var logoUrl: String?
            var programmeSeconds: [String: Double] = [:]
        }

        struct LiveProgrammeAggregate {
            var title: String
            var channelName: String
            var watchSeconds: Double = 0
            var sessionCount: Int = 0
        }

        var movieAggs: [String: MovieAggregate] = [:]
        var seriesAggs: [String: SeriesAggregate] = [:]
        var genreAggs: [String: GenreAggregate] = [:]
        var liveChannelAggs: [String: LiveChannelAggregate] = [:]
        var liveCategoryAggs: [String: GenreAggregate] = [:]
        var liveProgrammeAggs: [String: LiveProgrammeAggregate] = [:]

        var monthMovieSeconds = [Double](repeating: 0, count: 12)
        var monthSeriesSeconds = [Double](repeating: 0, count: 12)
        var monthLiveSeconds = [Double](repeating: 0, count: 12)

        var activeDayKeys = Set<Date>()
        var hourSeconds = [Double](repeating: 0, count: 24)
        var weekendSeconds: Double = 0
        var weekdaySeconds: Double = 0

        var releaseYearsByTitle: [String: (title: String, year: Int)] = [:]
        var backdropCandidates: [String] = []
        var seenBackdrops = Set<String>()

        func addBackdrop(_ candidate: String?) {
            guard let url = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !url.isEmpty,
                  seenBackdrops.insert(url).inserted else { return }
            backdropCandidates.append(url)
        }

        func recordCadence(date: Date, seconds: Double, kind: WatchSessionKind) {
            guard calendar.component(.year, from: date) == year, seconds > 0 else { return }
            let monthIdx = max(0, min(11, calendar.component(.month, from: date) - 1))
            switch kind {
            case .movie: monthMovieSeconds[monthIdx] += seconds
            case .series: monthSeriesSeconds[monthIdx] += seconds
            case .liveTV: monthLiveSeconds[monthIdx] += seconds
            }

            let dayStart = calendar.startOfDay(for: date)
            activeDayKeys.insert(dayStart)

            let hour = max(0, min(23, calendar.component(.hour, from: date)))
            hourSeconds[hour] += seconds

            if calendar.isDateInWeekend(date) {
                weekendSeconds += seconds
            } else {
                weekdaySeconds += seconds
            }
        }

        func addGenres(_ genres: [String], contentKey: String, seconds: Double) {
            for raw in genres {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let key = trimmed.lowercased()
                var agg = genreAggs[key] ?? GenreAggregate(displayName: trimmed)
                agg.watchSeconds += seconds
                agg.contentIds.insert(contentKey)
                genreAggs[key] = agg
            }
        }

        // Track keys already represented by rich WatchSessionEvent records so WatchedStore/Ledger don't double-count.
        var sessionCoveredMovieIds = Set<String>()
        var sessionCoveredEpisodeKeys = Set<String>()
        var sessionCoveredSeriesIds = Set<String>()

        // 1. Process append-only WatchSessionEvent records (Movies, Series, Live TV)
        for event in sessionEvents {
            let eventDate = event.endedAt
            guard calendar.component(.year, from: eventDate) == year else { continue }
            let seconds = max(0, event.watchedSeconds)
            guard seconds >= WatchSessionLogStore.minimumTrackableSeconds else { continue }

            switch event.kind {
            case .movie:
                let normId = normalizeContentId(event.contentId)
                sessionCoveredMovieIds.insert(normId)
                movieSeconds += seconds
                moviesWatchedCount += 1

                var agg = movieAggs[normId] ?? MovieAggregate(
                    id: normId,
                    rawContentId: event.contentId,
                    imdbId: NuvioMeta.canonicalImdbID(from: event.contentId),
                    tmdbId: nil,
                    title: event.title,
                    year: event.year,
                    posterUrl: event.posterUrl,
                    backgroundUrl: event.backgroundUrl
                )
                agg.watchCount += 1
                agg.watchSeconds += seconds
                if agg.posterUrl == nil { agg.posterUrl = event.posterUrl }
                if agg.backgroundUrl == nil { agg.backgroundUrl = event.backgroundUrl }
                movieAggs[normId] = agg

                addGenres(event.genres, contentKey: "movie|\(normId)", seconds: seconds)
                if let y = event.year, y > 1880 && y <= year + 1 {
                    releaseYearsByTitle["movie|\(normId)"] = (event.title, y)
                }
                addBackdrop(event.backgroundUrl ?? event.posterUrl)
                recordCadence(date: event.startedAt, seconds: seconds, kind: .movie)

            case .series:
                let normId = normalizeContentId(event.contentId)
                sessionCoveredSeriesIds.insert(normId)
                if let s = event.season, let e = event.episode {
                    sessionCoveredEpisodeKeys.insert("\(normId)|s\(s)e\(e)")
                }
                seriesSeconds += seconds
                episodesWatchedCount += 1

                var agg = seriesAggs[normId] ?? SeriesAggregate(
                    id: normId,
                    rawContentId: event.contentId,
                    imdbId: NuvioMeta.canonicalImdbID(from: event.contentId),
                    tmdbId: nil,
                    title: event.title,
                    year: event.year,
                    posterUrl: event.posterUrl,
                    backgroundUrl: event.backgroundUrl
                )
                if let s = event.season, let e = event.episode {
                    agg.episodeKeys.insert("s\(s)e\(e)")
                }
                agg.episodePlays += 1
                agg.watchSeconds += seconds
                if agg.posterUrl == nil { agg.posterUrl = event.posterUrl }
                if agg.backgroundUrl == nil { agg.backgroundUrl = event.backgroundUrl }
                seriesAggs[normId] = agg

                addGenres(event.genres, contentKey: "series|\(normId)", seconds: seconds)
                if let y = event.year, y > 1880 && y <= year + 1 {
                    releaseYearsByTitle["series|\(normId)"] = (event.title, y)
                }
                addBackdrop(event.backgroundUrl ?? event.posterUrl)
                recordCadence(date: event.startedAt, seconds: seconds, kind: .series)

            case .liveTV:
                let normId = normalizeContentId(event.contentId)
                liveTVSeconds += seconds
                liveTVSessionsCount += 1

                let group = event.genres.first?.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanGroup = (group?.isEmpty == false) ? group : nil

                var channelAgg = liveChannelAggs[normId] ?? LiveChannelAggregate(
                    id: normId,
                    name: event.title,
                    group: cleanGroup,
                    logoUrl: event.posterUrl
                )
                channelAgg.watchSeconds += seconds
                channelAgg.sessionCount += 1
                if channelAgg.group == nil { channelAgg.group = cleanGroup }
                if channelAgg.logoUrl == nil { channelAgg.logoUrl = event.posterUrl }
                if let prog = event.episodeTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !prog.isEmpty {
                    channelAgg.programmeSeconds[prog, default: 0] += seconds
                    let progKey = "\(event.title.lowercased())|\(prog.lowercased())"
                    var progAgg = liveProgrammeAggs[progKey] ?? LiveProgrammeAggregate(
                        title: prog,
                        channelName: event.title
                    )
                    progAgg.watchSeconds += seconds
                    progAgg.sessionCount += 1
                    liveProgrammeAggs[progKey] = progAgg
                }
                liveChannelAggs[normId] = channelAgg

                if let cleanGroup {
                    let gKey = cleanGroup.lowercased()
                    var cat = liveCategoryAggs[gKey] ?? GenreAggregate(displayName: cleanGroup)
                    cat.watchSeconds += seconds
                    cat.contentIds.insert(normId)
                    liveCategoryAggs[gKey] = cat
                }

                recordCadence(date: event.startedAt, seconds: seconds, kind: .liveTV)
            }
        }

        // 2. Fold in WatchedStore items for this year (avoiding double counting items already in WatchSessionEvent)
        var watchedCoveredMovieIds = sessionCoveredMovieIds
        var watchedCoveredEpisodeKeys = sessionCoveredEpisodeKeys
        var watchedCoveredSeriesIds = sessionCoveredSeriesIds

        for item in watchedItems where item.isVisible(under: activeSource) {
            let watchedDate = effectiveWatchedDate(for: item, activeSource: activeSource)
            guard calendar.component(.year, from: watchedDate) == year else { continue }
            guard !WatchProgressLedger.isKnownRegressionFixture(contentId: item.meta.id) else { continue }

            let normId = normalizeContentId(item.meta.id)
            let isSeries = item.meta.isSeries || (item.season != nil && item.episode != nil)
            let watchCount = max(1, resolvedWatchCount(for: item, activeSource: activeSource))

            if isSeries {
                let isWholeShowMark = item.season == nil && item.episode == nil
                if let s = item.season, let e = item.episode {
                    let epKey = "\(normId)|s\(s)e\(e)"
                    if sessionCoveredEpisodeKeys.contains(epKey) { continue }
                    watchedCoveredEpisodeKeys.insert(epKey)
                    watchedCoveredSeriesIds.insert(normId)

                    let ledger = ledgerByEpisodeKey["series|\(normId)|s\(s)e\(e)"]
                    let unitSeconds = resolvedUnitDuration(
                        meta: item.meta,
                        ledger: ledger,
                        fallback: defaultEpisodeDurationSeconds
                    )
                    let totalItemSeconds = unitSeconds * Double(watchCount)
                    seriesSeconds += totalItemSeconds
                    episodesWatchedCount += watchCount

                    var agg = seriesAggs[normId] ?? SeriesAggregate(
                        id: normId,
                        rawContentId: item.meta.id,
                        imdbId: item.meta.imdbId,
                        tmdbId: item.meta.tmdbId,
                        title: item.meta.name,
                        year: item.meta.year,
                        posterUrl: item.meta.posterUrl,
                        backgroundUrl: item.meta.backdropUrl
                    )
                    if agg.imdbId == nil { agg.imdbId = item.meta.imdbId }
                    if agg.tmdbId == nil { agg.tmdbId = item.meta.tmdbId }
                    if agg.posterUrl == nil { agg.posterUrl = item.meta.posterUrl }
                    if agg.backgroundUrl == nil { agg.backgroundUrl = item.meta.backdropUrl }
                    agg.episodeKeys.insert("s\(s)e\(e)")
                    agg.episodePlays += watchCount
                    agg.watchSeconds += totalItemSeconds
                    seriesAggs[normId] = agg

                    addGenres(item.meta.genres ?? [], contentKey: "series|\(normId)", seconds: totalItemSeconds)
                    if let y = item.meta.year, y > 1880 && y <= year + 1 {
                        releaseYearsByTitle["series|\(normId)"] = (item.meta.name, y)
                    }
                    addBackdrop(item.meta.backdropUrl)
                    recordCadence(date: watchedDate, seconds: totalItemSeconds, kind: .series)
                } else if isWholeShowMark {
                    if sessionCoveredSeriesIds.contains(normId) { continue }
                    watchedCoveredSeriesIds.insert(normId)
                    let unitSeconds = resolvedUnitDuration(
                        meta: item.meta,
                        ledger: ledgerByTitleKey["series|\(normId)"],
                        fallback: defaultEpisodeDurationSeconds
                    )
                    let totalItemSeconds = unitSeconds * Double(watchCount)
                    seriesSeconds += totalItemSeconds
                    episodesWatchedCount += watchCount

                    var agg = seriesAggs[normId] ?? SeriesAggregate(
                        id: normId,
                        rawContentId: item.meta.id,
                        imdbId: item.meta.imdbId,
                        tmdbId: item.meta.tmdbId,
                        title: item.meta.name,
                        year: item.meta.year,
                        posterUrl: item.meta.posterUrl,
                        backgroundUrl: item.meta.backdropUrl
                    )
                    if agg.imdbId == nil { agg.imdbId = item.meta.imdbId }
                    if agg.tmdbId == nil { agg.tmdbId = item.meta.tmdbId }
                    if agg.posterUrl == nil { agg.posterUrl = item.meta.posterUrl }
                    if agg.backgroundUrl == nil { agg.backgroundUrl = item.meta.backdropUrl }
                    agg.episodePlays += watchCount
                    agg.watchSeconds += totalItemSeconds
                    seriesAggs[normId] = agg

                    addGenres(item.meta.genres ?? [], contentKey: "series|\(normId)", seconds: totalItemSeconds)
                    if let y = item.meta.year, y > 1880 && y <= year + 1 {
                        releaseYearsByTitle["series|\(normId)"] = (item.meta.name, y)
                    }
                    addBackdrop(item.meta.backdropUrl)
                    recordCadence(date: watchedDate, seconds: totalItemSeconds, kind: .series)
                }
            } else {
                if sessionCoveredMovieIds.contains(normId) { continue }
                watchedCoveredMovieIds.insert(normId)

                let ledger = ledgerByTitleKey["movie|\(normId)"]
                let unitSeconds = resolvedUnitDuration(
                    meta: item.meta,
                    ledger: ledger,
                    fallback: defaultMovieDurationSeconds
                )
                let totalItemSeconds = unitSeconds * Double(watchCount)
                movieSeconds += totalItemSeconds
                moviesWatchedCount += watchCount

                var agg = movieAggs[normId] ?? MovieAggregate(
                    id: normId,
                    rawContentId: item.meta.id,
                    imdbId: item.meta.imdbId,
                    tmdbId: item.meta.tmdbId,
                    title: item.meta.name,
                    year: item.meta.year,
                    posterUrl: item.meta.posterUrl,
                    backgroundUrl: item.meta.backdropUrl
                )
                if agg.imdbId == nil { agg.imdbId = item.meta.imdbId }
                if agg.tmdbId == nil { agg.tmdbId = item.meta.tmdbId }
                if agg.posterUrl == nil { agg.posterUrl = item.meta.posterUrl }
                if agg.backgroundUrl == nil { agg.backgroundUrl = item.meta.backdropUrl }
                agg.watchCount += watchCount
                agg.watchSeconds += totalItemSeconds
                movieAggs[normId] = agg

                addGenres(item.meta.genres ?? [], contentKey: "movie|\(normId)", seconds: totalItemSeconds)
                if let y = item.meta.year, y > 1880 && y <= year + 1 {
                    releaseYearsByTitle["movie|\(normId)"] = (item.meta.name, y)
                }
                addBackdrop(item.meta.backdropUrl)
                recordCadence(date: watchedDate, seconds: totalItemSeconds, kind: .movie)
            }
        }

        // 3. Fold in remaining WatchProgressLedger records from `year` (e.g. partial progress or watched via phone sync without local WatchedStore metadata)
        for record in ledgerRecords where !WatchProgressLedger.isKnownRegressionFixture(contentId: record.contentId) {
            guard calendar.component(.year, from: record.lastWatchedAt) == year else { continue }
            guard record.position >= WatchProgressLedger.minimumTrackableSeconds else { continue }
            let normId = normalizeContentId(record.contentId)
            let watchedPortion = record.duration > 0 ? min(record.position, record.duration) : record.position

            if record.isSeries {
                if let s = record.season, let e = record.episode {
                    let epKey = "\(normId)|s\(s)e\(e)"
                    if watchedCoveredEpisodeKeys.contains(epKey) { continue }
                    watchedCoveredEpisodeKeys.insert(epKey)
                    watchedCoveredSeriesIds.insert(normId)

                    let isCompleted = record.duration > 0 && (record.position / record.duration) >= WatchProgressLedger.completionFraction
                    seriesSeconds += watchedPortion
                    if isCompleted { episodesWatchedCount += 1 }

                    var agg = seriesAggs[normId] ?? SeriesAggregate(
                        id: normId,
                        rawContentId: record.contentId,
                        imdbId: NuvioMeta.canonicalImdbID(from: record.contentId),
                        tmdbId: nil,
                        title: friendlyFallbackTitle(for: record.contentId)
                    )
                    agg.episodeKeys.insert("s\(s)e\(e)")
                    if isCompleted { agg.episodePlays += 1 }
                    agg.watchSeconds += watchedPortion
                    seriesAggs[normId] = agg
                    recordCadence(date: record.lastWatchedAt, seconds: watchedPortion, kind: .series)
                }
            } else {
                if watchedCoveredMovieIds.contains(normId) { continue }
                watchedCoveredMovieIds.insert(normId)

                let isCompleted = record.duration > 0 && (record.position / record.duration) >= WatchProgressLedger.completionFraction
                movieSeconds += watchedPortion
                if isCompleted { moviesWatchedCount += 1 }

                var agg = movieAggs[normId] ?? MovieAggregate(
                    id: normId,
                    rawContentId: record.contentId,
                    imdbId: NuvioMeta.canonicalImdbID(from: record.contentId),
                    tmdbId: nil,
                    title: friendlyFallbackTitle(for: record.contentId)
                )
                if isCompleted { agg.watchCount += 1 }
                agg.watchSeconds += watchedPortion
                movieAggs[normId] = agg
                recordCadence(date: record.lastWatchedAt, seconds: watchedPortion, kind: .movie)
            }
        }

        let totalSeconds = movieSeconds + seriesSeconds + liveTVSeconds

        let topMovies = movieAggs.values
            .filter { $0.watchSeconds > 0 }
            .sorted {
                if $0.watchCount != $1.watchCount { return $0.watchCount > $1.watchCount }
                if $0.watchSeconds != $1.watchSeconds { return $0.watchSeconds > $1.watchSeconds }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
            .prefix(5)
            .map { agg in
                let posters = resolvedPosterPair(
                    contentId: agg.rawContentId,
                    imdbId: agg.imdbId,
                    tmdbId: agg.tmdbId,
                    contentType: "movie",
                    existingPosterUrl: agg.posterUrl,
                    customPosterPattern: customPosterPattern,
                    customPosterEnabledScreens: customPosterEnabledScreens
                )
                return RecapTitleRank(
                    id: agg.id,
                    title: agg.title,
                    subtitle: agg.year.map(String.init),
                    watchCount: max(1, agg.watchCount),
                    watchSeconds: agg.watchSeconds,
                    year: agg.year,
                    posterUrl: posters.primary,
                    fallbackPosterUrl: posters.fallback,
                    backgroundUrl: agg.backgroundUrl
                )
            }

        let topSeries = seriesAggs.values
            .filter { $0.watchSeconds > 0 }
            .sorted {
                let lhsEpisodes = max($0.episodePlays, $0.episodeKeys.count)
                let rhsEpisodes = max($1.episodePlays, $1.episodeKeys.count)
                if lhsEpisodes != rhsEpisodes { return lhsEpisodes > rhsEpisodes }
                if $0.watchSeconds != $1.watchSeconds { return $0.watchSeconds > $1.watchSeconds }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
            .prefix(5)
            .map { agg in
                let posters = resolvedPosterPair(
                    contentId: agg.rawContentId,
                    imdbId: agg.imdbId,
                    tmdbId: agg.tmdbId,
                    contentType: "series",
                    existingPosterUrl: agg.posterUrl,
                    customPosterPattern: customPosterPattern,
                    customPosterEnabledScreens: customPosterEnabledScreens
                )
                return RecapSeriesRank(
                    id: agg.id,
                    title: agg.title,
                    episodesWatched: max(agg.episodePlays, agg.episodeKeys.count),
                    watchSeconds: agg.watchSeconds,
                    year: agg.year,
                    posterUrl: posters.primary,
                    fallbackPosterUrl: posters.fallback,
                    backgroundUrl: agg.backgroundUrl
                )
            }

        let totalGenreSeconds = genreAggs.values.reduce(0) { $0 + $1.watchSeconds }
        let topGenres = genreAggs.values
            .sorted { $0.watchSeconds > $1.watchSeconds }
            .prefix(6)
            .map { agg in
                RecapGenreStat(
                    name: agg.displayName,
                    watchSeconds: agg.watchSeconds,
                    share: totalGenreSeconds > 0 ? agg.watchSeconds / totalGenreSeconds : 0,
                    itemCount: agg.contentIds.count
                )
            }

        let topLiveChannels = liveChannelAggs.values
            .sorted { $0.watchSeconds > $1.watchSeconds }
            .prefix(5)
            .map { agg in
                let topProg = agg.programmeSeconds.max(by: { $0.value < $1.value })?.key
                return RecapLiveChannelRank(
                    id: agg.id,
                    name: agg.name,
                    group: agg.group,
                    watchSeconds: agg.watchSeconds,
                    sessionCount: agg.sessionCount,
                    logoUrl: agg.logoUrl,
                    topProgrammeTitle: topProg
                )
            }

        let totalLiveCategorySeconds = liveCategoryAggs.values.reduce(0) { $0 + $1.watchSeconds }
        let topLiveCategories = liveCategoryAggs.values
            .sorted { $0.watchSeconds > $1.watchSeconds }
            .prefix(5)
            .map { agg in
                RecapGenreStat(
                    name: agg.displayName,
                    watchSeconds: agg.watchSeconds,
                    share: totalLiveCategorySeconds > 0 ? agg.watchSeconds / totalLiveCategorySeconds : 0,
                    itemCount: agg.contentIds.count
                )
            }

        let topLiveProgrammes = liveProgrammeAggs.values
            .sorted { $0.watchSeconds > $1.watchSeconds }
            .prefix(5)
            .map { agg in
                RecapLiveProgrammeRank(
                    title: agg.title,
                    channelName: agg.channelName,
                    watchSeconds: agg.watchSeconds,
                    sessionCount: agg.sessionCount
                )
            }

        var localizedCalendar = calendar
        localizedCalendar.locale = L10n.activeLocale
        let shortSymbols = localizedCalendar.shortMonthSymbols
        let fullSymbols = localizedCalendar.monthSymbols
        let monthlyBreakdown: [RecapMonthStat] = (0..<12).map { index in
            RecapMonthStat(
                month: index + 1,
                shortLabel: index < shortSymbols.count ? shortSymbols[index].localizedCapitalized : "\(index + 1)",
                fullLabel: index < fullSymbols.count ? fullSymbols[index].localizedCapitalized : "\(index + 1)",
                movieSeconds: monthMovieSeconds[index],
                seriesSeconds: monthSeriesSeconds[index],
                liveTVSeconds: monthLiveSeconds[index]
            )
        }
        let peakMonth = monthlyBreakdown
            .filter { $0.totalSeconds > 0 }
            .max { $0.totalSeconds < $1.totalSeconds }

        let peakHour = hourSeconds.enumerated()
            .filter { $0.element > 0 }
            .max { $0.element < $1.element }?
            .offset

        let totalWeekendWeekday = weekendSeconds + weekdaySeconds
        let weekendShare = totalWeekendWeekday > 0 ? weekendSeconds / totalWeekendWeekday : 0

        let streak = longestStreak(for: activeDayKeys, calendar: calendar)
        let persona = classifyPersona(
            movieSeconds: movieSeconds,
            seriesSeconds: seriesSeconds,
            liveTVSeconds: liveTVSeconds,
            peakHour: peakHour,
            weekendShare: weekendShare
        )

        let eraValues = releaseYearsByTitle.values
        let avgYear: Int? = eraValues.isEmpty
            ? nil
            : Int((Double(eraValues.reduce(0) { $0 + $1.year }) / Double(eraValues.count)).rounded())
        let oldest = eraValues.min { $0.year < $1.year }.map { RecapTitleEra(title: $0.title, year: $0.year) }
        let newest = eraValues.max { $0.year < $1.year }.map { RecapTitleEra(title: $0.title, year: $0.year) }

        let heroPosters: [RecapPosterArtwork] = {
            var list: [RecapPosterArtwork] = []
            var seen = Set<String>()
            for series in topSeries {
                if let url = series.posterUrl, seen.insert("series|\(series.id)").inserted {
                    list.append(RecapPosterArtwork(
                        id: "series|\(series.id)",
                        title: series.title,
                        posterUrl: url,
                        fallbackPosterUrl: series.fallbackPosterUrl
                    ))
                }
            }
            for movie in topMovies {
                if let url = movie.posterUrl, seen.insert("movie|\(movie.id)").inserted {
                    list.append(RecapPosterArtwork(
                        id: "movie|\(movie.id)",
                        title: movie.title,
                        posterUrl: url,
                        fallbackPosterUrl: movie.fallbackPosterUrl
                    ))
                }
            }
            return Array(list.prefix(4))
        }()

        return YearRecapData(
            year: year,
            availableYears: allYears,
            totalWatchSeconds: totalSeconds,
            movieWatchSeconds: movieSeconds,
            seriesWatchSeconds: seriesSeconds,
            liveTVWatchSeconds: liveTVSeconds,
            moviesWatchedCount: moviesWatchedCount,
            uniqueMoviesCount: movieAggs.count,
            episodesWatchedCount: episodesWatchedCount,
            uniqueSeriesCount: seriesAggs.count,
            liveTVSessionsCount: liveTVSessionsCount,
            uniqueLiveChannelsCount: liveChannelAggs.count,
            topMovies: Array(topMovies),
            topSeries: Array(topSeries),
            topGenres: Array(topGenres),
            topLiveChannels: Array(topLiveChannels),
            topLiveCategories: Array(topLiveCategories),
            topLiveProgrammes: Array(topLiveProgrammes),
            monthlyBreakdown: monthlyBreakdown,
            peakMonth: peakMonth,
            activeDaysCount: activeDayKeys.count,
            longestStreakDays: streak,
            viewingPersona: persona,
            peakHour: peakHour,
            weekendShare: weekendShare,
            averageReleaseYear: avgYear,
            oldestTitle: oldest,
            newestTitle: newest,
            heroPosters: heroPosters,
            heroBackdropURLs: Array(backdropCandidates.prefix(8))
        )
    }

    // MARK: - Helpers

    /// Resolves portrait poster artwork with custom poster priority and Cinemeta fallback.
    private static func resolvedPosterPair(
        contentId: String,
        imdbId: String?,
        tmdbId: Int?,
        contentType: String,
        existingPosterUrl: String?,
        customPosterPattern: String,
        customPosterEnabledScreens: String?
    ) -> (primary: String?, fallback: String?) {
        let extracted = CustomPosterURLResolver.extractIDs(metaId: contentId)
        let resolvedImdb = imdbId.flatMap { NuvioMeta.canonicalImdbID(from: $0) }
            ?? NuvioMeta.canonicalImdbID(from: contentId)
            ?? extracted.imdbId
        let resolvedTmdb = tmdbId.flatMap { $0 > 0 ? String($0) : nil } ?? extracted.tmdbId

        let existing = existingPosterUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyExisting = (existing?.isEmpty == false) ? existing : nil
        let cinemetaPoster = resolvedImdb.map { "https://images.metahub.space/poster/medium/\($0)/img" }
        let basePoster = nonEmptyExisting ?? cinemetaPoster

        let enabledScreens = CustomPosterScreen.fromStorageValue(customPosterEnabledScreens)
        let customAllowed = enabledScreens.contains(.library) || enabledScreens.contains(.home)
        let cleanPattern = customPosterPattern.trimmingCharacters(in: .whitespacesAndNewlines)

        if customAllowed, !cleanPattern.isEmpty {
            let ids = CustomPosterURLResolver.ContentIDs(
                id: extracted.id,
                imdbId: resolvedImdb,
                tmdbId: resolvedTmdb,
                tvdbId: extracted.tvdbId,
                kitsuId: extracted.kitsuId,
                anilistId: extracted.anilistId,
                malId: extracted.malId,
                anidbId: extracted.anidbId
            )
            if let customURL = CustomPosterURLResolver.resolve(
                pattern: cleanPattern,
                ids: ids,
                type: contentType,
                shape: "poster"
            ) {
                return (primary: customURL, fallback: basePoster)
            }
        }

        return (primary: basePoster, fallback: cinemetaPoster != basePoster ? cinemetaPoster : nil)
    }

    private static func normalizeContentId(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func friendlyFallbackTitle(for contentId: String) -> String {
        let trimmed = contentId.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("iptv:") {
            return String(trimmed.dropFirst("iptv:".count))
        }
        return trimmed
    }

    private static func effectiveWatchedDate(
        for item: WatchedStoreItem,
        activeSource: TraktWatchProgressSource
    ) -> Date {
        if let sourceDate = item.sourceChangedAtBySource.first(where: {
            $0.key.caseInsensitiveCompare(activeSource.rawValue) == .orderedSame
        })?.value {
            return sourceDate
        }
        return item.watchedAt
    }

    private static func resolvedWatchCount(
        for item: WatchedStoreItem,
        activeSource: TraktWatchProgressSource
    ) -> Int {
        if let count = item.watchCountsBySource.first(where: {
            $0.key.caseInsensitiveCompare(activeSource.rawValue) == .orderedSame
        })?.value, count > 0 {
            return count
        }
        if let maxCount = item.watchCountsBySource.values.max(), maxCount > 0 {
            return maxCount
        }
        return 1
    }

    private static func resolvedUnitDuration(
        meta: NuvioMeta,
        ledger: WatchProgressRecord?,
        fallback: Double
    ) -> Double {
        if let ledger, ledger.duration > 60 {
            return ledger.duration
        }
        if let mins = TopShelfEntry.runtimeMinutes(meta.runtime), mins > 0 {
            return Double(mins) * 60.0
        }
        if let ledger, ledger.position > 60 {
            return ledger.position
        }
        return fallback
    }

    private static func longestStreak(for dayStarts: Set<Date>, calendar: Calendar) -> Int {
        guard !dayStarts.isEmpty else { return 0 }
        let sorted = dayStarts.sorted()
        var best = 1
        var current = 1
        for i in 1..<sorted.count {
            if let expectedNext = calendar.date(byAdding: .day, value: 1, to: sorted[i - 1]),
               calendar.isDate(expectedNext, inSameDayAs: sorted[i]) {
                current += 1
                best = max(best, current)
            } else {
                current = 1
            }
        }
        return best
    }

    private static func classifyPersona(
        movieSeconds: Double,
        seriesSeconds: Double,
        liveTVSeconds: Double,
        peakHour: Int?,
        weekendShare: Double
    ) -> RecapPersona {
        let total = movieSeconds + seriesSeconds + liveTVSeconds
        if total <= 0 {
            return RecapPersona(
                badgeTitle: L10n.string("recap_persona_ready_badge", fallback: "Ready to Roll"),
                headline: L10n.string("recap_persona_ready_headline", fallback: "Your screen is waiting"),
                detail: L10n.string("recap_persona_ready_detail", fallback: "Watch movies, shows, or Live TV to build your year in review."),
                symbolName: "sparkles.tv"
            )
        }

        if liveTVSeconds > 0 && liveTVSeconds / total >= 0.45 {
            return RecapPersona(
                badgeTitle: L10n.string("recap_persona_live_badge", fallback: "Channel Surfer"),
                headline: L10n.string("recap_persona_live_headline", fallback: "Always tuned in live"),
                detail: L10n.string("recap_persona_live_detail", fallback: "Live broadcasts and real-time TV led your viewing habits."),
                symbolName: "dot.radiowaves.left.and.right"
            )
        }

        if let hour = peakHour {
            if hour >= 22 || hour < 4 {
                return RecapPersona(
                    badgeTitle: L10n.string("recap_persona_night_badge", fallback: "Night Owl"),
                    headline: L10n.string("recap_persona_night_headline", fallback: "The screen comes alive after dark"),
                    detail: L10n.string("recap_persona_night_detail", fallback: "Your peak streaming hours happen late into the night."),
                    symbolName: "moon.stars.fill"
                )
            }
            if hour >= 5 && hour < 12 {
                return RecapPersona(
                    badgeTitle: L10n.string("recap_persona_morning_badge", fallback: "Early Bird"),
                    headline: L10n.string("recap_persona_morning_headline", fallback: "Morning coffee & a screen"),
                    detail: L10n.string("recap_persona_morning_detail", fallback: "You clock most of your watch time before noon."),
                    symbolName: "sunrise.fill"
                )
            }
        }

        if weekendShare >= 0.55 {
            return RecapPersona(
                badgeTitle: L10n.string("recap_persona_weekend_badge", fallback: "Weekend Marathoneer"),
                headline: L10n.string("recap_persona_weekend_headline", fallback: "Built for Saturday nights"),
                detail: L10n.string("recap_persona_weekend_detail", fallback: "Over half of your watch time happened on weekends."),
                symbolName: "popcorn.fill"
            )
        }

        if seriesSeconds >= movieSeconds * 1.4 {
            return RecapPersona(
                badgeTitle: L10n.string("recap_persona_binge_badge", fallback: "Series Binger"),
                headline: L10n.string("recap_persona_binge_headline", fallback: "Just one more episode"),
                detail: L10n.string("recap_persona_binge_detail", fallback: "Long-form stories and series episodes dominated your year."),
                symbolName: "tv.fill"
            )
        }

        return RecapPersona(
            badgeTitle: L10n.string("recap_persona_cinephile_badge", fallback: "Cinephile"),
            headline: L10n.string("recap_persona_cinephile_headline", fallback: "Feature presentations first"),
            detail: L10n.string("recap_persona_cinephile_detail", fallback: "Movies anchored your queue all year long."),
            symbolName: "film.stack.fill"
        )
    }
}
