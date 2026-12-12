import Foundation

struct IPTVStalkerPlayback: Sendable {
    let url: URL
    let headers: [String: String]
}

/// One portal session. The token remains in memory and is never persisted.
actor IPTVStalkerClient {
    private var portal: URL
    private let handshakeFallbackPortals: [URL]
    private let mac: String
    private let customUserAgent: String?
    private let session: URLSession
    private let ownsSession: Bool
    private var token: String?
    private var generation = 0
    private static let maxBytes = 64 * 1024 * 1024
    private static let maximumOrderedPages = 1_000

    init(portal: URL, mac: String, customUserAgent: String? = nil, session: URLSession? = nil) throws {
        guard IPTVStalkerProtocol.requestURL(portal: portal, type: "stb", action: "handshake") != nil else { throw IPTVStalkerError.invalidPortal }
        guard let normalized = IPTVStalkerProtocol.normalizedMAC(mac) else { throw IPTVStalkerError.invalidMAC }
        let endpoints = IPTVStalkerProtocol.portalEndpoints(for: portal)
        self.portal = endpoints.first ?? portal
        self.handshakeFallbackPortals = Array(endpoints.dropFirst())
        self.mac = normalized
        let trimmedUA = customUserAgent?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customUserAgent = (trimmedUA?.isEmpty == false) ? trimmedUA : nil
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 45
            self.session = URLSession(configuration: configuration, delegate: IPTVStalkerRedirectGuard(portal: portal), delegateQueue: nil)
            self.ownsSession = true
        }
    }

    deinit {
        if ownsSession { session.invalidateAndCancel() }
    }

    func loadChannels() async throws -> [IPTVStalkerChannel] {
        generation &+= 1
        let attempt = generation
        token = nil
        try await refreshToken(attempt: attempt)
        do {
            let list = try await request(type: "itv", action: "get_all_channels", authorized: true, timeoutInterval: 45)
            try Task.checkCancellation()
            guard generation == attempt else { throw CancellationError() }
            let channels = try IPTVStalkerProtocol.channels(from: list)
            if !channels.isEmpty { return try await enrichCategories(channels, attempt: attempt) }
        } catch {
            try Task.checkCancellation()
            guard generation == attempt else { throw CancellationError() }
        }
        let channels = try await loadOrderedChannels(attempt: attempt)
        return try await enrichCategories(channels, attempt: attempt)
    }

    private func enrichCategories(_ channels: [IPTVStalkerChannel], attempt: Int) async throws -> [IPTVStalkerChannel] {
        guard !channels.isEmpty else { return channels }
        do {
            let data = try await request(type: "itv", action: "get_genres", authorized: true)
            try Task.checkCancellation()
            guard generation == attempt else { throw CancellationError() }
            let names = try IPTVStalkerProtocol.categoryNames(from: data)
            return channels.map { channel in
                var channel = channel
                if let id = channel.categoryID { channel.categoryName = names[id] }
                return channel
            }
        } catch {
            try Task.checkCancellation()
            guard generation == attempt else { throw CancellationError() }
            return channels
        }
    }

    private func loadOrderedChannels(attempt: Int) async throws -> [IPTVStalkerChannel] {
        var channels: [IPTVStalkerChannel] = []
        var seen = Set<String>()
        var pagination = IPTVStalkerPagination()
        let deadline = Date().addingTimeInterval(25)

        let firstData = try await authorizedRequest(
            type: "itv",
            action: "get_ordered_list",
            extra: [
                URLQueryItem(name: "genre", value: "*"),
                URLQueryItem(name: "p", value: "1")
            ]
        )
        try Task.checkCancellation()
        guard generation == attempt else { throw CancellationError() }
        let firstResponse = try IPTVStalkerProtocol.page(from: firstData)
        let reachedFirstEnd = pagination.didLoad(firstResponse, number: 1)
        if pagination.rawRowsReceived > IPTVImportLimits.maximumChannels { throw IPTVStalkerError.tooLarge }
        if firstResponse.rawCount == 0 {
            if pagination.totalItems != nil && !reachedFirstEnd { throw IPTVStalkerError.invalidResponse }
            return channels
        }
        guard !firstResponse.channels.isEmpty else { throw IPTVStalkerError.invalidResponse }
        let firstFresh = firstResponse.channels.filter { seen.insert($0.id).inserted }
        guard !firstFresh.isEmpty else { throw IPTVStalkerError.invalidResponse }
        channels.append(contentsOf: firstFresh)
        if reachedFirstEnd { return channels }

        let estimatedPages: Int = {
            if let last = firstResponse.lastPage, last > 0 { return min(last, Self.maximumOrderedPages) }
            if let total = pagination.totalItems, firstResponse.rawCount > 0 {
                return min((total + firstResponse.rawCount - 1) / firstResponse.rawCount, Self.maximumOrderedPages)
            }
            return Self.maximumOrderedPages
        }()
        if estimatedPages <= 1 { return channels }

        let batchSize = 6
        for batchStart in stride(from: 2, through: estimatedPages, by: batchSize) {
            if Date() >= deadline { break }
            let batchEnd = min(batchStart + batchSize - 1, estimatedPages)
            let batchResults = try await withThrowingTaskGroup(of: (Int, IPTVStalkerPage).self) { group in
                for pageNumber in batchStart...batchEnd {
                    group.addTask {
                        let data = try await self.authorizedRequest(
                            type: "itv",
                            action: "get_ordered_list",
                            extra: [
                                URLQueryItem(name: "genre", value: "*"),
                                URLQueryItem(name: "p", value: String(pageNumber))
                            ]
                        )
                        try Task.checkCancellation()
                        return (pageNumber, try IPTVStalkerProtocol.page(from: data))
                    }
                }
                var pages: [(Int, IPTVStalkerPage)] = []
                for try await pair in group {
                    pages.append(pair)
                }
                return pages.sorted { $0.0 < $1.0 }
            }
            try Task.checkCancellation()
            guard generation == attempt else { throw CancellationError() }

            var shouldStop = false
            for (pageNumber, response) in batchResults {
                let reachedEnd = pagination.didLoad(response, number: pageNumber)
                if pagination.rawRowsReceived > IPTVImportLimits.maximumChannels { throw IPTVStalkerError.tooLarge }
                if response.rawCount == 0 {
                    shouldStop = true
                    break
                }
                let fresh = response.channels.filter { seen.insert($0.id).inserted }
                if fresh.isEmpty {
                    shouldStop = true
                    break
                }
                channels.append(contentsOf: fresh)
                if reachedEnd {
                    shouldStop = true
                    break
                }
            }
            if shouldStop { return channels }
        }
        return channels
    }

    private func refreshToken(attempt: Int) async throws {
        let endpoints = [portal] + handshakeFallbackPortals
        for (index, endpoint) in endpoints.enumerated() {
            do {
                let data = try await request(
                    type: "stb",
                    action: "handshake",
                    extra: [
                        URLQueryItem(name: "token", value: ""),
                        URLQueryItem(name: "prehash", value: "0")
                    ],
                    authorized: false,
                    endpoint: endpoint
                )
                let newToken = try IPTVStalkerProtocol.handshakeToken(from: data)
                try Task.checkCancellation()
                guard generation == attempt else { throw CancellationError() }
                portal = endpoint
                token = newToken
                break
            } catch {
                try Task.checkCancellation()
                guard generation == attempt else { throw CancellationError() }
                guard index + 1 < endpoints.count, IPTVStalkerProtocol.shouldTryHandshakeFallback(after: error) else { throw error }
            }
        }
        // Some portals invalidate the session token when `get_profile` includes hardcoded
        // MAG device/firmware query parameters (`ver`, `stb_type`, `image_version`).
        // Send the compatible baseline parameters first and only fall back to the legacy
        // MAG250 profile query set if the portal rejects or omits a profile payload.
        var acceptedBaselineProfile = false
        do {
            let profileData = try await request(
                type: "stb",
                action: "get_profile",
                extra: Self.baselineProfileQueryItems,
                authorized: true,
                timeoutInterval: 10
            )
            acceptedBaselineProfile = IPTVStalkerProtocol.hasAcceptedProfile(from: profileData)
        } catch {
            try Task.checkCancellation()
        }
        if !acceptedBaselineProfile {
            do {
                _ = try await request(
                    type: "stb",
                    action: "get_profile",
                    extra: Self.legacyMAGProfileQueryItems,
                    authorized: true,
                    timeoutInterval: 10
                )
            } catch {
                try Task.checkCancellation()
            }
        }
        try Task.checkCancellation()
        guard generation == attempt else { throw CancellationError() }
    }

    func resolve(_ channel: IPTVStalkerChannel) async throws -> IPTVStalkerPlayback {
        try await ensureAuthenticated()
        let trimmedID = channel.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let directURL = IPTVStalkerProtocol.directCommandURL(from: channel.command)
        let ffrtCommand = trimmedID.isEmpty ? nil : "ffrt http://localhost/ch/\(trimmedID)"

        // XUI / Ministra portals often return expanded `/play/live.php?...&stream=<id>&play_token=...`
        // URLs in `get_all_channels`. Passing that URL back to `create_link` wipes `stream=`,
        // whereas `ffrt http://localhost/ch/<id>` mints a fresh playable token cleanly.
        let prefersIDCommandFirst: Bool = {
            guard let directURL, ffrtCommand != nil else { return false }
            let lower = directURL.absoluteString.lowercased()
            return lower.contains("/play/live.php") || lower.contains("play_token=")
        }()

        let rawCandidates: [String] = prefersIDCommandFirst
            ? [ffrtCommand, channel.command].compactMap { $0 }
            : [channel.command, ffrtCommand].compactMap { $0 }

        var candidates: [String] = []
        for candidate in rawCandidates where !candidate.isEmpty && !candidates.contains(candidate) {
            candidates.append(candidate)
        }

        var lastError: Error = IPTVStalkerError.invalidResponse
        for candidate in candidates {
            do {
                return try await resolveCommand(candidate, type: "itv", episodeNumber: nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        if let directURL {
            return IPTVStalkerPlayback(
                url: directURL,
                headers: Self.playbackHeaders(customUserAgent: customUserAgent)
            )
        }
        throw lastError
    }

    func resolveVOD(command: String, kind: IPTVVODKind, episodeNumber: Int? = nil) async throws -> IPTVStalkerPlayback {
        try await ensureAuthenticated()
        if kind == .movie, command.hasPrefix("movie_id:") {
            let movieID = String(command.dropFirst("movie_id:".count))
            let stub = IPTVVODItem(
                id: movieID,
                sourceID: UUID(),
                sourceName: "",
                sourceKind: .stalker,
                kind: .movie,
                providerID: movieID,
                name: "",
                normalizedTitle: "",
                year: nil,
                tmdbID: nil,
                posterURL: nil,
                backdropURL: nil,
                category: nil,
                rating: nil,
                plot: nil,
                containerExtension: nil,
                streamURL: nil,
                stalkerCommand: nil
            )
            return try await resolveVODMoviePlayback(item: stub)
        }
        let primaryType = kind == .series ? "series" : "vod"
        do {
            return try await resolveCommand(command, type: primaryType, episodeNumber: episodeNumber)
        } catch {
            try Task.checkCancellation()
            guard primaryType == "series" else { throw error }
            return try await resolveCommand(command, type: "vod", episodeNumber: episodeNumber)
        }
    }

    func resolveVODMoviePlayback(item: IPTVVODItem) async throws -> IPTVStalkerPlayback {
        try await ensureAuthenticated()
        if let cmd = item.stalkerCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !cmd.isEmpty {
            return try await resolveVOD(command: cmd, kind: .movie, episodeNumber: nil)
        }
        let data = try await authorizedRequest(
            type: "vod",
            action: "get_ordered_list",
            extra: [
                URLQueryItem(name: "movie_id", value: item.providerID),
                URLQueryItem(name: "p", value: "1")
            ]
        )
        let seasons = (try? IPTVStalkerProtocol.stalkerSeasons(from: data)) ?? []
        if let fileCmd = seasons.first?.command?.trimmingCharacters(in: .whitespacesAndNewlines), !fileCmd.isEmpty {
            return try await resolveVOD(command: fileCmd, kind: .movie, episodeNumber: nil)
        }
        let cleaned = IPTVStalkerProtocol.sanitizedJSONData(data)
        if let root = try? JSONSerialization.jsonObject(with: cleaned) as? [String: Any],
           let js = root["js"] as? [String: Any],
           let rows = js["data"] as? [[String: Any]],
           let cmd = rows.compactMap({ $0["cmd"] as? String }).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return try await resolveVOD(command: cmd, kind: .movie, episodeNumber: nil)
        }
        throw IPTVStalkerError.invalidResponse
    }

    func loadVODCategories(kind: IPTVVODKind) async throws -> [IPTVStalkerCategory] {
        try await ensureAuthenticated()
        if kind == .series {
            let seriesCategories = await fetchVODCategoryList(type: "series")
            if !seriesCategories.isEmpty { return seriesCategories }
        }
        return await fetchVODCategoryList(type: "vod")
    }

    func loadVODMovies(sourceID: UUID, sourceName: String, maxPages: Int = 40) async throws -> [IPTVVODItem] {
        try await ensureAuthenticated()
        let categoryList = await fetchVODCategoryList(type: "vod")
        let categories = Dictionary(uniqueKeysWithValues: categoryList.map { ($0.id, $0.title) })
        return try await fetchVODPages(
            type: "vod",
            sourceID: sourceID,
            sourceName: sourceName,
            kind: .movie,
            categories: categories,
            onlySeriesFlagged: false,
            maxPages: maxPages
        )
    }

    func loadSeries(sourceID: UUID, sourceName: String, maxPages: Int = 40) async throws -> [IPTVVODItem] {
        try await ensureAuthenticated()
        let seriesCategoryList = await fetchVODCategoryList(type: "series")
        let seriesCategories = Dictionary(uniqueKeysWithValues: seriesCategoryList.map { ($0.id, $0.title) })
        do {
            let items = try await fetchVODPages(
                type: "series",
                sourceID: sourceID,
                sourceName: sourceName,
                kind: .series,
                categories: seriesCategories,
                onlySeriesFlagged: false,
                maxPages: maxPages
            )
            if !items.isEmpty { return items }
        } catch {
            try Task.checkCancellation()
        }
        // Fallback: many Stalker/Ministra portals expose series inside `type=vod` with `is_series=1`.
        let vodCategoryList = await fetchVODCategoryList(type: "vod")
        let vodCategories = Dictionary(uniqueKeysWithValues: vodCategoryList.map { ($0.id, $0.title) })
        return try await fetchVODPages(
            type: "vod",
            sourceID: sourceID,
            sourceName: sourceName,
            kind: .series,
            categories: vodCategories,
            onlySeriesFlagged: true,
            maxPages: max(maxPages, 60)
        )
    }

    func loadVODCategory(
        categoryID: String,
        categoryTitle: String?,
        kind: IPTVVODKind,
        sourceID: UUID,
        sourceName: String,
        maxPages: Int = 120
    ) async throws -> [IPTVVODItem] {
        try await ensureAuthenticated()
        if kind == .series {
            let seriesCategories = Dictionary(uniqueKeysWithValues: await fetchVODCategoryList(type: "series").map { ($0.id, $0.title) })
            if seriesCategories[categoryID] != nil {
                let items = (try? await fetchVODPages(
                    type: "series",
                    sourceID: sourceID,
                    sourceName: sourceName,
                    kind: .series,
                    categories: seriesCategories,
                    onlySeriesFlagged: false,
                    categoryID: categoryID,
                    defaultCategoryName: categoryTitle,
                    maxPages: maxPages
                )) ?? []
                if !items.isEmpty { return items }
            }
            let vodCategories = Dictionary(uniqueKeysWithValues: await fetchVODCategoryList(type: "vod").map { ($0.id, $0.title) })
            return try await fetchVODPages(
                type: "vod",
                sourceID: sourceID,
                sourceName: sourceName,
                kind: .series,
                categories: vodCategories,
                onlySeriesFlagged: true,
                categoryID: categoryID,
                defaultCategoryName: categoryTitle,
                maxPages: maxPages
            )
        }
        let vodCategories = Dictionary(uniqueKeysWithValues: await fetchVODCategoryList(type: "vod").map { ($0.id, $0.title) })
        return try await fetchVODPages(
            type: "vod",
            sourceID: sourceID,
            sourceName: sourceName,
            kind: .movie,
            categories: vodCategories,
            onlySeriesFlagged: false,
            categoryID: categoryID,
            defaultCategoryName: categoryTitle,
            maxPages: maxPages
        )
    }

    func searchVOD(
        query: String,
        kind: IPTVVODKind,
        sourceID: UUID,
        sourceName: String,
        maxPages: Int = 6
    ) async throws -> [IPTVVODItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        try await ensureAuthenticated()
        if kind == .series {
            let seriesCategories = Dictionary(uniqueKeysWithValues: await fetchVODCategoryList(type: "series").map { ($0.id, $0.title) })
            if let seriesItems = try? await fetchVODPages(
                type: "series",
                sourceID: sourceID,
                sourceName: sourceName,
                kind: .series,
                categories: seriesCategories,
                onlySeriesFlagged: false,
                searchQuery: trimmed,
                maxPages: maxPages
            ), !seriesItems.isEmpty {
                return seriesItems
            }
            let vodCategories = Dictionary(uniqueKeysWithValues: await fetchVODCategoryList(type: "vod").map { ($0.id, $0.title) })
            return (try? await fetchVODPages(
                type: "vod",
                sourceID: sourceID,
                sourceName: sourceName,
                kind: .series,
                categories: vodCategories,
                onlySeriesFlagged: true,
                searchQuery: trimmed,
                maxPages: maxPages
            )) ?? []
        }
        let vodCategories = Dictionary(uniqueKeysWithValues: await fetchVODCategoryList(type: "vod").map { ($0.id, $0.title) })
        return (try? await fetchVODPages(
            type: "vod",
            sourceID: sourceID,
            sourceName: sourceName,
            kind: .movie,
            categories: vodCategories,
            onlySeriesFlagged: false,
            searchQuery: trimmed,
            maxPages: maxPages
        )) ?? []
    }

    func loadSeriesDetails(_ series: IPTVVODItem) async throws -> IPTVVODSeriesDetails {
        try await ensureAuthenticated()
        let portalTypes = ["series", "vod"]
        var resolvedType = "series"
        var seasons: [IPTVStalkerProtocol.SeasonEntry] = []

        for portalType in portalTypes {
            do {
                var collectedSeasons: [IPTVStalkerProtocol.SeasonEntry] = []
                var seenSeasonIDs = Set<String>()
                var rawReceived = 0
                for page in 1...25 {
                    let data = try await authorizedRequest(
                        type: portalType,
                        action: "get_ordered_list",
                        extra: [
                            URLQueryItem(name: "movie_id", value: series.providerID),
                            URLQueryItem(name: "p", value: String(page))
                        ]
                    )
                    let parsed = try IPTVStalkerProtocol.stalkerSeasonsPage(
                        from: data,
                        targetMovieID: series.providerID
                    )
                    if parsed.rawCount == 0 { break }
                    rawReceived += parsed.rawCount
                    let fresh = parsed.seasons.filter { seenSeasonIDs.insert($0.id).inserted }
                    collectedSeasons.append(contentsOf: fresh)
                    if fresh.isEmpty { break }
                    if let totalItems = parsed.totalItems, rawReceived >= totalItems { break }
                    if let lastPage = parsed.lastPage, page >= lastPage { break }
                }
                if !collectedSeasons.isEmpty {
                    seasons = collectedSeasons.sorted { $0.seasonNumber < $1.seasonNumber }
                    resolvedType = portalType
                    break
                }
            } catch {
                try Task.checkCancellation()
            }
        }

        var episodesBySeason: [Int: [IPTVVODEpisode]] = [:]
        for season in seasons {
            try Task.checkCancellation()
            if !season.inlineEpisodeNumbers.isEmpty, let cmd = season.command, !cmd.isEmpty {
                let inlineEpisodes = season.inlineEpisodeNumbers.map { epNum in
                    IPTVVODEpisode(
                        id: "\(series.id):\(season.seasonNumber):\(epNum)",
                        providerID: "\(season.id):\(epNum)",
                        season: season.seasonNumber,
                        episode: epNum,
                        title: "Episode \(epNum)",
                        plot: nil,
                        posterURL: series.posterURL,
                        duration: nil,
                        streamURL: nil,
                        stalkerCommand: cmd,
                        stalkerEpisodeNumber: epNum
                    )
                }
                episodesBySeason[season.seasonNumber] = inlineEpisodes
                continue
            }

            do {
                var collectedEpisodes: [IPTVVODEpisode] = []
                var seenEpisodeIDs = Set<String>()
                var rawReceived = 0
                for page in 1...50 {
                    let data = try await authorizedRequest(
                        type: resolvedType,
                        action: "get_ordered_list",
                        extra: [
                            URLQueryItem(name: "movie_id", value: series.providerID),
                            URLQueryItem(name: "season_id", value: season.id),
                            URLQueryItem(name: "p", value: String(page))
                        ]
                    )
                    let parsed = try IPTVStalkerProtocol.stalkerEpisodesPage(
                        from: data,
                        series: series,
                        seasonNumber: season.seasonNumber,
                        portalBaseURL: portal
                    )
                    if parsed.rawCount == 0 { break }
                    rawReceived += parsed.rawCount
                    let fresh = parsed.episodes.filter { seenEpisodeIDs.insert($0.id).inserted }
                    collectedEpisodes.append(contentsOf: fresh)
                    if fresh.isEmpty { break }
                    if let totalItems = parsed.totalItems, rawReceived >= totalItems { break }
                    if let lastPage = parsed.lastPage, page >= lastPage { break }
                }
                if !collectedEpisodes.isEmpty {
                    episodesBySeason[season.seasonNumber] = collectedEpisodes.sorted { $0.episode < $1.episode }
                }
            } catch {
                try Task.checkCancellation()
            }
        }

        // Single-season fallback if the portal returned a direct playable command on the series itself.
        if episodesBySeason.isEmpty, let cmd = series.stalkerCommand, !cmd.isEmpty {
            episodesBySeason[1] = [
                IPTVVODEpisode(
                    id: "\(series.id):1:1",
                    providerID: series.providerID,
                    season: 1,
                    episode: 1,
                    title: series.name,
                    plot: series.plot,
                    posterURL: series.posterURL,
                    duration: nil,
                    streamURL: nil,
                    stalkerCommand: cmd,
                    stalkerEpisodeNumber: 1
                )
            ]
        }

        return IPTVVODSeriesDetails(
            item: series,
            plot: series.plot,
            backdropURL: series.backdropURL,
            cast: [],
            director: [],
            genres: series.category.map { [$0] } ?? [],
            seasons: episodesBySeason.keys.sorted(),
            episodesBySeason: episodesBySeason
        )
    }

    private func ensureAuthenticated() async throws {
        if token != nil { return }
        let attempt = generation
        try await refreshToken(attempt: attempt)
    }

    private func resolveCommand(_ command: String, type: String, episodeNumber: Int?) async throws -> IPTVStalkerPlayback {
        try await ensureAuthenticated()
        var extra = [URLQueryItem(name: "cmd", value: command)]
        if let episodeNumber {
            extra.append(URLQueryItem(name: "series", value: String(episodeNumber)))
        }
        let data = try await authorizedRequest(type: type, action: "create_link", extra: extra)
        let url = try IPTVStalkerProtocol.playbackURL(from: data, relativeTo: portal)
        // Playback backends may follow redirects independently of URLSession.
        // Do not pass portal credentials to them: a redirect could expose them.
        return IPTVStalkerPlayback(url: url, headers: Self.playbackHeaders(customUserAgent: customUserAgent))
    }

    private func authorizedRequest(type: String, action: String, extra: [URLQueryItem] = []) async throws -> Data {
        let attempt = generation
        do {
            return try await request(type: type, action: action, extra: extra, authorized: true)
        } catch IPTVStalkerError.httpStatus(let status) where status == 401 || status == 403 {
            try Task.checkCancellation()
            guard generation == attempt else { throw CancellationError() }
            token = nil
            try await refreshToken(attempt: attempt)
            return try await request(type: type, action: action, extra: extra, authorized: true)
        }
    }

    private func fetchVODCategoryList(type: String) async -> [IPTVStalkerCategory] {
        do {
            let data = try await authorizedRequest(type: type, action: "get_categories")
            let categories = try IPTVStalkerProtocol.orderedCategories(from: data)
            if !categories.isEmpty { return categories }
        } catch {
        }
        do {
            let data = try await authorizedRequest(
                type: type,
                action: "get_categories",
                extra: [URLQueryItem(name: "category", value: "*")]
            )
            return try IPTVStalkerProtocol.orderedCategories(from: data)
        } catch {
            return []
        }
    }

    private func applyDefaultCategoryName(_ name: String?, to item: IPTVVODItem) -> IPTVVODItem {
        guard let name, !name.isEmpty, item.category == nil else { return item }
        return IPTVVODItem(
            id: item.id,
            sourceID: item.sourceID,
            sourceName: item.sourceName,
            sourceKind: item.sourceKind,
            kind: item.kind,
            providerID: item.providerID,
            name: item.name,
            normalizedTitle: item.normalizedTitle,
            year: item.year,
            tmdbID: item.tmdbID,
            posterURL: item.posterURL,
            backdropURL: item.backdropURL,
            category: name,
            rating: item.rating,
            plot: item.plot,
            containerExtension: item.containerExtension,
            streamURL: item.streamURL,
            stalkerCommand: item.stalkerCommand
        )
    }

    private func fetchVODPages(
        type: String,
        sourceID: UUID,
        sourceName: String,
        kind: IPTVVODKind,
        categories: [String: String],
        onlySeriesFlagged: Bool,
        categoryID: String? = nil,
        searchQuery: String? = nil,
        defaultCategoryName: String? = nil,
        maxPages: Int
    ) async throws -> [IPTVVODItem] {
        var collected: [IPTVVODItem] = []
        var seen = Set<String>()
        let pageLimit = max(1, min(maxPages, Self.maximumOrderedPages))
        var rawReceived = 0
        let deadline = Date().addingTimeInterval(20)

        func queryExtra(for pageNumber: Int) -> [URLQueryItem] {
            var extra = [
                URLQueryItem(name: "category", value: categoryID ?? "*"),
                URLQueryItem(name: "sortby", value: "added"),
                URLQueryItem(name: "p", value: String(pageNumber))
            ]
            if let searchQuery, !searchQuery.isEmpty {
                extra.append(URLQueryItem(name: "search", value: searchQuery))
            }
            return extra
        }

        let firstData = try await authorizedRequest(
            type: type,
            action: "get_ordered_list",
            extra: queryExtra(for: 1)
        )
        try Task.checkCancellation()
        let firstPage = try IPTVStalkerProtocol.vodPage(
            from: firstData,
            sourceID: sourceID,
            sourceName: sourceName,
            kind: kind,
            categoryNames: categories,
            portalBaseURL: portal,
            onlySeriesFlagged: onlySeriesFlagged
        )
        if firstPage.rawCount == 0 { return [] }
        rawReceived += firstPage.rawCount
        let firstFresh = firstPage.items
            .map { applyDefaultCategoryName(defaultCategoryName, to: $0) }
            .filter { seen.insert($0.id).inserted }
        collected.append(contentsOf: firstFresh)

        if let totalItems = firstPage.totalItems, rawReceived >= totalItems { return collected }
        if let lastPage = firstPage.lastPage, 1 >= lastPage { return collected }
        if pageLimit == 1 { return collected }

        let targetLimit: Int = {
            var upper = pageLimit
            if let lastPage = firstPage.lastPage, lastPage > 0 { upper = min(upper, lastPage) }
            if let totalItems = firstPage.totalItems, firstPage.rawCount > 0 {
                let estimated = (totalItems + firstPage.rawCount - 1) / firstPage.rawCount
                upper = min(upper, max(1, estimated))
            }
            return upper
        }()
        if targetLimit <= 1 { return collected }

        let batchSize = 4
        let portalBase = self.portal
        var consecutiveEmptyFreshPages = 0
        for batchStart in stride(from: 2, through: targetLimit, by: batchSize) {
            if Date() >= deadline { break }
            let batchEnd = min(batchStart + batchSize - 1, targetLimit)
            let batchPages = try await withThrowingTaskGroup(of: (Int, IPTVStalkerProtocol.VODPage).self) { group in
                for pageNumber in batchStart...batchEnd {
                    group.addTask {
                        let data = try await self.authorizedRequest(
                            type: type,
                            action: "get_ordered_list",
                            extra: queryExtra(for: pageNumber)
                        )
                        try Task.checkCancellation()
                        let parsed = try IPTVStalkerProtocol.vodPage(
                            from: data,
                            sourceID: sourceID,
                            sourceName: sourceName,
                            kind: kind,
                            categoryNames: categories,
                            portalBaseURL: portalBase,
                            onlySeriesFlagged: onlySeriesFlagged
                        )
                        return (pageNumber, parsed)
                    }
                }
                var results: [(Int, IPTVStalkerProtocol.VODPage)] = []
                for try await pair in group {
                    results.append(pair)
                }
                return results.sorted { $0.0 < $1.0 }
            }

            var shouldStop = false
            for (pageNumber, page) in batchPages {
                if page.rawCount == 0 {
                    shouldStop = true
                    break
                }
                rawReceived += page.rawCount
                let fresh = page.items
                    .map { applyDefaultCategoryName(defaultCategoryName, to: $0) }
                    .filter { seen.insert($0.id).inserted }
                collected.append(contentsOf: fresh)

                if fresh.isEmpty {
                    consecutiveEmptyFreshPages += 1
                    if !onlySeriesFlagged && page.items.count > 0 && consecutiveEmptyFreshPages >= 2 {
                        shouldStop = true
                        break
                    }
                } else {
                    consecutiveEmptyFreshPages = 0
                }
                if let totalItems = page.totalItems, rawReceived >= totalItems {
                    shouldStop = true
                    break
                }
                if let lastPage = page.lastPage, pageNumber >= lastPage {
                    shouldStop = true
                    break
                }
            }
            if shouldStop { break }
        }
        return collected
    }

    private func refererValue(for endpoint: URL) -> String? {
        guard let components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
              let scheme = components.scheme,
              let host = components.host else { return nil }
        let port = components.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)/c/"
    }

    private func request(
        type: String,
        action: String,
        extra: [URLQueryItem] = [],
        authorized: Bool,
        endpoint: URL? = nil,
        timeoutInterval: TimeInterval = 30
    ) async throws -> Data {
        if authorized && token == nil { throw IPTVStalkerError.invalidResponse }
        var parameters = extra
        if authorized, let token { parameters.append(URLQueryItem(name: "token", value: token)) }
        let targetPortal = endpoint ?? portal
        guard let url = IPTVStalkerProtocol.requestURL(portal: targetPortal, type: type, action: action, extra: parameters) else { throw IPTVStalkerError.invalidPortal }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
        request.setValue(customUserAgent ?? Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.deviceAgent, forHTTPHeaderField: "X-User-Agent")
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        if let referer = refererValue(for: targetPortal) {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        if authorized, let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        do {
            return try await IPTVBoundedDataDownloader.download(
                request,
                in: session,
                maximumBytes: Self.maxBytes
            ).data
        } catch IPTVBoundedDownloadError.invalidResponse {
            throw IPTVStalkerError.invalidResponse
        } catch IPTVBoundedDownloadError.httpStatus(let status) {
            throw IPTVStalkerError.httpStatus(status)
        } catch IPTVBoundedDownloadError.tooLarge {
            throw IPTVStalkerError.tooLarge
        }
    }

    private static let baselineProfileQueryItems: [URLQueryItem] = [
        URLQueryItem(name: "hd", value: "1"),
        URLQueryItem(name: "num_banks", value: "2"),
        URLQueryItem(name: "auth_second_step", value: "1"),
        URLQueryItem(name: "not_valid_token", value: "0")
    ]
    private static let legacyMAGProfileQueryItems: [URLQueryItem] = [
        URLQueryItem(name: "hd", value: "1"),
        URLQueryItem(name: "ver", value: "ImageDescription: 0.2.18-r14-pub-250; ImageDate: Fri Jan 15 15:20:44 EET 2016; PORTAL version: 5.1.0; API Version: JS API version: 328; STB API version: 134; Player Engine version: 0x566"),
        URLQueryItem(name: "num_banks", value: "2"),
        URLQueryItem(name: "stb_type", value: "MAG250"),
        URLQueryItem(name: "image_version", value: "218"),
        URLQueryItem(name: "auth_second_step", value: "1"),
        URLQueryItem(name: "not_valid_token", value: "0")
    ]
    private static let userAgent = "Mozilla/5.0 (QtEmbedded; Linux; C) AppleWebKit/533.3 MAG200"
    private static let deviceAgent = "Model: MAG250; Link: Ethernet"
    private var cookie: String { "mac=\(mac); stb_lang=en; timezone=UTC" }

    nonisolated static func playbackHeaders(customUserAgent: String? = nil) -> [String: String] {
        let trimmed = customUserAgent?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["User-Agent": (trimmed?.isEmpty == false ? trimmed! : userAgent), "X-User-Agent": deviceAgent]
    }
}

/// MAC and bearer headers must never follow redirects to another origin.
final class IPTVStalkerRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let portal: URL
    init(portal: URL) { self.portal = portal }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, Self.sameOrigin(portal, url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func port(_ url: URL) -> Int? {
            if let explicit = url.port { return explicit }
            switch url.scheme?.lowercased() { case "https": return 443; case "http": return 80; default: return nil }
        }
        return a.scheme?.lowercased() == b.scheme?.lowercased()
            && a.host?.lowercased() == b.host?.lowercased()
            && port(a) == port(b)
    }
}
