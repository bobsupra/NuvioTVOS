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
            self.session = URLSession(configuration: .ephemeral, delegate: IPTVStalkerRedirectGuard(portal: portal), delegateQueue: nil)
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
            let list = try await request(type: "itv", action: "get_all_channels", authorized: true)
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
        // A hard ceiling prevents an endpoint that repeats pages from running forever.
        for page in 1...Self.maximumOrderedPages {
            let data = try await request(type: "itv", action: "get_ordered_list", extra: [URLQueryItem(name: "p", value: String(page))], authorized: true)
            try Task.checkCancellation()
            guard generation == attempt else { throw CancellationError() }
            let response = try IPTVStalkerProtocol.page(from: data)
            let reachedMetadataEnd = pagination.didLoad(response, number: page)
            if pagination.rawRowsReceived > IPTVImportLimits.maximumChannels { throw IPTVStalkerError.tooLarge }
            if response.rawCount == 0 {
                if pagination.totalItems != nil && !reachedMetadataEnd { throw IPTVStalkerError.invalidResponse }
                return channels
            }
            guard !response.channels.isEmpty else { throw IPTVStalkerError.invalidResponse }
            let fresh = response.channels.filter { seen.insert($0.id).inserted }
            // Repeated pages are an incomplete result, not a valid end marker.
            guard !fresh.isEmpty else { throw IPTVStalkerError.invalidResponse }
            channels.append(contentsOf: fresh)
            if reachedMetadataEnd { return channels }
        }
        throw IPTVStalkerError.tooLarge
    }

    private func refreshToken(attempt: Int) async throws {
        let endpoints = [portal] + handshakeFallbackPortals
        for (index, endpoint) in endpoints.enumerated() {
            do {
                let data = try await request(type: "stb", action: "handshake", extra: [URLQueryItem(name: "token", value: "")], authorized: false, endpoint: endpoint)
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
        // Some portals require a profile request before listing channels.
        // Others do not implement it, so a failed optional request is not fatal.
        do { _ = try await request(type: "stb", action: "get_profile", authorized: true) }
        catch { try Task.checkCancellation() }
        try Task.checkCancellation()
        guard generation == attempt else { throw CancellationError() }
    }

    func resolve(_ channel: IPTVStalkerChannel) async throws -> IPTVStalkerPlayback {
        try await ensureAuthenticated()
        return try await resolveCommand(channel.command, type: "itv", episodeNumber: nil)
    }

    func resolveVOD(command: String, kind: IPTVVODKind, episodeNumber: Int? = nil) async throws -> IPTVStalkerPlayback {
        try await ensureAuthenticated()
        let primaryType = kind == .series ? "series" : "vod"
        do {
            return try await resolveCommand(command, type: primaryType, episodeNumber: episodeNumber)
        } catch {
            try Task.checkCancellation()
            guard primaryType == "series" else { throw error }
            return try await resolveCommand(command, type: "vod", episodeNumber: episodeNumber)
        }
    }

    func loadVODMovies(sourceID: UUID, sourceName: String, maxPages: Int = 20) async throws -> [IPTVVODItem] {
        try await ensureAuthenticated()
        let categories = await fetchVODCategories(type: "vod")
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

    func loadSeries(sourceID: UUID, sourceName: String, maxPages: Int = 20) async throws -> [IPTVVODItem] {
        try await ensureAuthenticated()
        let seriesCategories = await fetchVODCategories(type: "series")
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
        let vodCategories = await fetchVODCategories(type: "vod")
        return try await fetchVODPages(
            type: "vod",
            sourceID: sourceID,
            sourceName: sourceName,
            kind: .series,
            categories: vodCategories,
            onlySeriesFlagged: true,
            maxPages: maxPages
        )
    }

    func loadSeriesDetails(_ series: IPTVVODItem) async throws -> IPTVVODSeriesDetails {
        try await ensureAuthenticated()
        let portalTypes = ["series", "vod"]
        var resolvedType = "series"
        var seasons: [IPTVStalkerProtocol.SeasonEntry] = []

        for portalType in portalTypes {
            do {
                let data = try await authorizedRequest(
                    type: portalType,
                    action: "get_ordered_list",
                    extra: [
                        URLQueryItem(name: "movie_id", value: series.providerID),
                        URLQueryItem(name: "p", value: "1")
                    ]
                )
                let parsed = try IPTVStalkerProtocol.stalkerSeasons(from: data)
                if !parsed.isEmpty {
                    seasons = parsed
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
                let data = try await authorizedRequest(
                    type: resolvedType,
                    action: "get_ordered_list",
                    extra: [
                        URLQueryItem(name: "movie_id", value: series.providerID),
                        URLQueryItem(name: "season_id", value: season.id),
                        URLQueryItem(name: "p", value: "1")
                    ]
                )
                let episodes = try IPTVStalkerProtocol.stalkerEpisodes(
                    from: data,
                    series: series,
                    seasonNumber: season.seasonNumber,
                    portalBaseURL: portal
                )
                if !episodes.isEmpty {
                    episodesBySeason[season.seasonNumber] = episodes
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
        let url = try IPTVStalkerProtocol.playbackURL(from: data)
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

    private func fetchVODCategories(type: String) async -> [String: String] {
        do {
            let data = try await authorizedRequest(type: type, action: "get_categories")
            return try IPTVStalkerProtocol.categoryNames(from: data)
        } catch {
            return [:]
        }
    }

    private func fetchVODPages(
        type: String,
        sourceID: UUID,
        sourceName: String,
        kind: IPTVVODKind,
        categories: [String: String],
        onlySeriesFlagged: Bool,
        maxPages: Int
    ) async throws -> [IPTVVODItem] {
        var collected: [IPTVVODItem] = []
        var seen = Set<String>()
        let pageLimit = max(1, min(maxPages, Self.maximumOrderedPages))
        var rawReceived = 0

        for pageNumber in 1...pageLimit {
            let data = try await authorizedRequest(
                type: type,
                action: "get_ordered_list",
                extra: [
                    URLQueryItem(name: "sortby", value: "added"),
                    URLQueryItem(name: "p", value: String(pageNumber))
                ]
            )
            try Task.checkCancellation()
            let page = try IPTVStalkerProtocol.vodPage(
                from: data,
                sourceID: sourceID,
                sourceName: sourceName,
                kind: kind,
                categoryNames: categories,
                portalBaseURL: portal,
                onlySeriesFlagged: onlySeriesFlagged
            )
            if page.rawCount == 0 { break }
            rawReceived += page.rawCount
            let fresh = page.items.filter { seen.insert($0.id).inserted }
            collected.append(contentsOf: fresh)
            if let totalItems = page.totalItems, rawReceived >= totalItems { break }
            if let lastPage = page.lastPage, pageNumber >= lastPage { break }
            if fresh.isEmpty && !onlySeriesFlagged { break }
        }
        return collected
    }

    private func request(type: String, action: String, extra: [URLQueryItem] = [], authorized: Bool, endpoint: URL? = nil) async throws -> Data {
        if authorized && token == nil { throw IPTVStalkerError.invalidResponse }
        var parameters = extra
        if authorized, let token { parameters.append(URLQueryItem(name: "token", value: token)) }
        guard let url = IPTVStalkerProtocol.requestURL(portal: endpoint ?? portal, type: type, action: action, extra: parameters) else { throw IPTVStalkerError.invalidPortal }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(customUserAgent ?? Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.deviceAgent, forHTTPHeaderField: "X-User-Agent")
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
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
