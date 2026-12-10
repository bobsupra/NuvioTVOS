import Foundation

/// One library ("View") on a Jellyfin server — Movies, TV Shows, etc.
struct JellyfinLibrary: Identifiable, Equatable {
    let id: String
    let name: String
    let collectionType: String?
}

/// One item returned by a library items query. Jellyfin returns `Movie`,
/// `Series`, and `Episode` items through the same shape, with type-dependent
/// fields left `nil` — a `Series` carries the poster/overview/rating shown on
/// its card but no `MediaSources`; an `Episode` carries the playable file
/// but usually has neither its own rich overview nor a poster worth using
/// over its series'. `JellyfinLibraryResolver` groups these locally; nothing
/// here is looked up against any other metadata source — the whole point of
/// fetching this many fields directly is that Jellyfin never needs to be.
struct JellyfinMediaItem: Codable, Equatable {
    let id: String
    let name: String
    /// `"Movie"`, `"Series"`, or `"Episode"`.
    let type: String
    let overview: String?
    let productionYear: Int?
    let premiereDate: String?
    let communityRating: Double?
    let officialRating: String?
    let genres: [String]?
    /// 100ns units, straight from the API; converted to minutes for display
    /// where it's used.
    let runTimeTicks: Int64?
    let imdbId: String?
    let tmdbId: Int?
    let primaryImageTag: String?
    var primaryImageAspectRatio: Double? = nil
    let backdropImageTag: String?
    let cast: [String]?
    let directors: [String]?
    /// Set only on `Episode` items — the parent `Series`' id, so an episode
    /// can be attached to its series' title without a second round trip.
    let seriesId: String?
    let parentIndexNumber: Int?
    let indexNumber: Int?
    let container: String?
    let sizeBytes: Int64?
    var mediaSourceId: String? = nil
}

struct JellyfinItemsPage {
    let items: [JellyfinMediaItem]
    let startIndex: Int
    let nextStartIndex: Int
    let totalRecordCount: Int?
}

/// Thin REST client for one Jellyfin server. Stateless beyond the
/// credentials it's constructed with; `JellyfinSessionManager` owns the
/// actual per-server connection lifecycle. See the [Jellyfin API
/// docs](https://api.jellyfin.org) for the endpoints used here.
struct JellyfinClient {
    let baseURL: URL
    let accessToken: String
    let serverKind: JellyfinServerKind
    private let session: URLSession

    private static let deviceId = "NuvioTV-AppleTV"
    private static let itemFields = "Overview,ProductionYear,PremiereDate,CommunityRating,OfficialRating,Genres,RunTimeTicks,ProviderIds,MediaSources,ParentIndexNumber,IndexNumber,SeriesId,People,PrimaryImageAspectRatio"

    init(
        baseURL: URL,
        accessToken: String,
        serverKind: JellyfinServerKind = .jellyfin,
        session: URLSession = .shared
    ) {
        self.baseURL = Self.trimmedBaseURL(baseURL)
        self.accessToken = accessToken
        self.serverKind = serverKind
        self.session = session
    }

    struct AuthResult {
        let userId: String
        let accessToken: String
        let resolvedBaseURL: URL
    }

    struct APIKeyResult {
        let userId: String
        let resolvedBaseURL: URL
    }

    struct ClientError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: - URL Normalization & Headers

    static func trimmedBaseURL(_ url: URL) -> URL {
        var string = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        while string.hasSuffix("/") && string.count > 1 {
            string.removeLast()
        }
        return URL(string: string) ?? url
    }

    static func candidateBaseURLs(for baseURL: URL, serverKind: JellyfinServerKind) -> [URL] {
        let trimmed = trimmedBaseURL(baseURL)
        switch serverKind {
        case .jellyfin:
            return [trimmed]
        case .emby:
            let lastComponent = trimmed.pathComponents.last(where: { $0 != "/" })?.lowercased()
            if lastComponent == "emby" {
                return [trimmed]
            }
            return [trimmed.appendingPathComponent("emby"), trimmed]
        }
    }

    private static func authorizationHeader(token: String? = nil) -> String {
        var header = "MediaBrowser Client=\"Nuvio\", Device=\"Apple TV\", DeviceId=\"\(deviceId)\", Version=\"1.0.0\""
        if let token, !token.isEmpty {
            header += ", Token=\"\(token)\""
        }
        return header
    }

    private static func applyAuthHeaders(
        to request: inout URLRequest,
        token: String? = nil,
        serverKind: JellyfinServerKind
    ) {
        switch serverKind {
        case .jellyfin:
            request.setValue(authorizationHeader(token: token), forHTTPHeaderField: "Authorization")
        case .emby:
            request.setValue(authorizationHeader(token: token), forHTTPHeaderField: "X-Emby-Authorization")
            if let token, !token.isEmpty {
                request.setValue(token, forHTTPHeaderField: "X-Emby-Token")
            }
        }
    }

    // MARK: - Authentication (no instance needed yet)

    static func authenticate(
        baseURL: URL,
        username: String,
        password: String,
        serverKind: JellyfinServerKind = .jellyfin,
        session: URLSession = .shared
    ) async throws -> AuthResult {
        let candidates = candidateBaseURLs(for: baseURL, serverKind: serverKind)
        var lastResponse: (Data, URLResponse)?

        for (index, candidate) in candidates.enumerated() {
            var request = URLRequest(url: candidate.appendingPathComponent("Users/AuthenticateByName"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            applyAuthHeaders(to: &request, token: nil, serverKind: serverKind)
            request.httpBody = try JSONEncoder().encode(["Username": username, "Pw": password])

            let (data, response) = try await session.data(for: request)
            if serverKind == .emby,
               let http = response as? HTTPURLResponse,
               http.statusCode == 404,
               index + 1 < candidates.count {
                lastResponse = (data, response)
                continue
            }
            try Self.validate(response, data: data)

            struct Payload: Decodable {
                struct User: Decodable { let Id: String }
                let User: User
                let AccessToken: String
            }
            let payload = try JSONDecoder().decode(Payload.self, from: data)
            return AuthResult(userId: payload.User.Id, accessToken: payload.AccessToken, resolvedBaseURL: candidate)
        }

        if let (data, response) = lastResponse {
            try Self.validate(response, data: data)
        }
        throw ClientError(message: "No response from server")
    }

    /// Resolves the user id for a raw API key, since every other endpoint
    /// needs it. Jellyfin/Emby API keys can be server-level tokens (not
    /// user-bound), so we first check `/Users/Me` and fallback to `/Users`
    /// to find the matching user or server admin.
    static func currentUserId(
        baseURL: URL,
        apiKey: String,
        username: String? = nil,
        serverKind: JellyfinServerKind = .jellyfin,
        session: URLSession = .shared
    ) async throws -> String {
        try await resolveAPIKey(
            baseURL: baseURL,
            apiKey: apiKey,
            username: username,
            serverKind: serverKind,
            session: session
        ).userId
    }

    static func resolveAPIKey(
        baseURL: URL,
        apiKey: String,
        username: String? = nil,
        serverKind: JellyfinServerKind = .jellyfin,
        session: URLSession = .shared
    ) async throws -> APIKeyResult {
        let candidates = candidateBaseURLs(for: baseURL, serverKind: serverKind)
        var lastResponse: (Data, URLResponse)?

        for (index, candidate) in candidates.enumerated() {
            // 1. Try `/Users/Me` first (standard for Emby or user-bound tokens).
            var meRequest = URLRequest(url: candidate.appendingPathComponent("Users/Me"))
            applyAuthHeaders(to: &meRequest, token: apiKey, serverKind: serverKind)
            if let (data, response) = try? await session.data(for: meRequest),
               let http = response as? HTTPURLResponse {
                if http.statusCode == 401 {
                    throw ClientError(message: L10n.string("jellyfin_error_unauthorized", fallback: "Invalid API key or credentials"))
                }
                if (200...299).contains(http.statusCode) {
                    struct MePayload: Decodable { let Id: String }
                    if let payload = try? JSONDecoder().decode(MePayload.self, from: data), !payload.Id.isEmpty {
                        return APIKeyResult(userId: payload.Id, resolvedBaseURL: candidate)
                    }
                }
            }

            // 2. Fallback to `/Users` (admin API keys).
            var usersRequest = URLRequest(url: candidate.appendingPathComponent("Users"))
            applyAuthHeaders(to: &usersRequest, token: apiKey, serverKind: serverKind)
            let (data, response) = try await session.data(for: usersRequest)
            if serverKind == .emby,
               let http = response as? HTTPURLResponse,
               http.statusCode == 404,
               index + 1 < candidates.count {
                lastResponse = (data, response)
                continue
            }
            try Self.validate(response, data: data)

            struct UserPayload: Decodable {
                struct Policy: Decodable {
                    let IsAdministrator: Bool?
                }
                let Id: String
                let Name: String?
                let Policy: Policy?
            }
            let users = try JSONDecoder().decode([UserPayload].self, from: data)
            if let username = username?.trimmingCharacters(in: .whitespacesAndNewlines), !username.isEmpty,
               let matched = users.first(where: { $0.Name?.localizedCaseInsensitiveCompare(username) == .orderedSame }) {
                return APIKeyResult(userId: matched.Id, resolvedBaseURL: candidate)
            }
            if let adminUser = users.first(where: { $0.Policy?.IsAdministrator == true }) {
                return APIKeyResult(userId: adminUser.Id, resolvedBaseURL: candidate)
            }
            if let firstUser = users.first {
                return APIKeyResult(userId: firstUser.Id, resolvedBaseURL: candidate)
            }
            throw ClientError(message: L10n.string("jellyfin_error_no_users", fallback: "No users found on server"))
        }

        if let (data, response) = lastResponse {
            try Self.validate(response, data: data)
        }
        throw ClientError(message: "No response from server")
    }

    // MARK: - Instance calls

    /// Round-trips `/System/Info` so a silently invalid token or unreachable
    /// host surfaces as a failure rather than a stale "Connected" state.
    func ping() async throws {
        let (data, response) = try await get("System/Info")
        try Self.validate(response, data: data)
    }

    func libraries(userId: String) async throws -> [JellyfinLibrary] {
        let (data, response) = try await get("Users/\(userId)/Views")
        try Self.validate(response, data: data)
        struct Payload: Decodable {
            struct Item: Decodable {
                let Id: String
                let Name: String
                let CollectionType: String?
            }
            let Items: [Item]
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        return payload.Items.map { JellyfinLibrary(id: $0.Id, name: $0.Name, collectionType: $0.CollectionType) }
    }

    private struct ItemsPayload: Decodable {
        struct ProviderIds: Decodable {
            let Imdb: String?
            let Tmdb: String?

            init(from decoder: Decoder) throws {
                let single = try decoder.singleValueContainer()
                let raw = (try? single.decode([String: String].self)) ?? [:]
                var imdb: String?
                var tmdb: String?
                for (key, value) in raw {
                    let lowered = key.lowercased()
                    if lowered == "imdb", imdb == nil {
                        imdb = value
                    } else if lowered == "tmdb", tmdb == nil {
                        tmdb = value
                    }
                }
                self.Imdb = imdb
                self.Tmdb = tmdb
            }
        }
        struct MediaSource: Decodable {
            let Id: String?
            let Container: String?
            let Size: Int64?
        }
        struct Person: Decodable {
            let Name: String
            let PersonType: String?
            let RoleType: String?

            var resolvedRole: String? { PersonType ?? RoleType }

            enum CodingKeys: String, CodingKey {
                case Name, PersonType
                case RoleType = "Type"
            }
        }
        struct ImageTags: Decodable {
            let Primary: String?
        }
        struct Item: Decodable {
            let Id: String
            let Name: String
            let Overview: String?
            let ProductionYear: Int?
            let PremiereDate: String?
            let CommunityRating: Double?
            let OfficialRating: String?
            let Genres: [String]?
            let RunTimeTicks: Int64?
            let ProviderIds: ProviderIds?
            let MediaSources: [MediaSource]?
            let ParentIndexNumber: Int?
            let IndexNumber: Int?
            let SeriesId: String?
            let People: [Person]?
            let ImageTags: ImageTags?
            let PrimaryImageAspectRatio: Double?
            let BackdropImageTags: [String]?

            enum CodingKeys: String, CodingKey {
                case Id, Name, Overview, ProductionYear, PremiereDate, CommunityRating, OfficialRating
                case Genres, RunTimeTicks, ProviderIds, MediaSources, ParentIndexNumber, IndexNumber
                case SeriesId, People, ImageTags, PrimaryImageAspectRatio, BackdropImageTags
                case ItemType = "Type"
            }
            let ItemType: String?
        }

        let Items: [Item]
        let TotalRecordCount: Int?
        let StartIndex: Int?

        init(from decoder: Decoder) throws {
            if let container = try? decoder.container(keyedBy: CodingKeys.self) {
                Items = try container.decode([Item].self, forKey: .Items)
                TotalRecordCount = try container.decodeIfPresent(Int.self, forKey: .TotalRecordCount)
                StartIndex = try container.decodeIfPresent(Int.self, forKey: .StartIndex)
            } else {
                let singleContainer = try decoder.singleValueContainer()
                Items = try singleContainer.decode([Item].self)
                // A bare array has no pagination metadata. Its length is only
                // this response's page size, not the server's full result count.
                TotalRecordCount = nil
                StartIndex = nil
            }
        }

        enum CodingKeys: String, CodingKey {
            case Items, TotalRecordCount, StartIndex
        }
    }

    private static func mapMediaItem(
        _ item: ItemsPayload.Item,
        fallbackSeriesId: String? = nil,
        fallbackType: String = "Movie"
    ) -> JellyfinMediaItem {
        let rawType = item.ItemType ?? fallbackType
        let normalizedType: String
        if rawType.caseInsensitiveCompare("Series") == .orderedSame {
            normalizedType = "Series"
        } else if rawType.caseInsensitiveCompare("Episode") == .orderedSame {
            normalizedType = "Episode"
        } else if rawType.caseInsensitiveCompare("Movie") == .orderedSame {
            normalizedType = "Movie"
        } else {
            normalizedType = rawType
        }

        var mapped = JellyfinMediaItem(
            id: item.Id,
            name: item.Name,
            type: normalizedType,
            overview: item.Overview,
            productionYear: item.ProductionYear,
            premiereDate: item.PremiereDate,
            communityRating: item.CommunityRating,
            officialRating: item.OfficialRating,
            genres: item.Genres,
            runTimeTicks: item.RunTimeTicks,
            imdbId: Self.normalizedImdbID(item.ProviderIds?.Imdb),
            tmdbId: item.ProviderIds?.Tmdb.flatMap(Int.init),
            primaryImageTag: item.ImageTags?.Primary,
            primaryImageAspectRatio: item.PrimaryImageAspectRatio,
            backdropImageTag: item.BackdropImageTags?.first,
            cast: item.People?.filter { $0.resolvedRole == "Actor" }.map(\.Name),
            directors: item.People?.filter { $0.resolvedRole == "Director" }.map(\.Name),
            seriesId: item.SeriesId ?? fallbackSeriesId,
            parentIndexNumber: item.ParentIndexNumber,
            indexNumber: item.IndexNumber,
            container: item.MediaSources?.first?.Container,
            sizeBytes: item.MediaSources?.first?.Size,
            mediaSourceId: item.MediaSources?.first?.Id
        )
        mapped.primaryImageAspectRatio = item.PrimaryImageAspectRatio
        return mapped
    }

    private static func normalizedImdbID(_ raw: String?) -> String? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if trimmed.lowercased().hasPrefix("imdb://") {
            trimmed = String(trimmed.dropFirst("imdb://".count))
        } else if trimmed.lowercased().hasPrefix("imdb:") {
            trimmed = String(trimmed.dropFirst("imdb:".count))
        }
        if let queryIndex = trimmed.firstIndex(of: "?") {
            trimmed = String(trimmed[..<queryIndex])
        }
        trimmed = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if !trimmed.isEmpty, trimmed.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
            trimmed = "tt\(trimmed)"
        }
        return NuvioMeta.canonicalImdbID(from: trimmed)
    }

    /// Every movie, series, and episode under one library, with every field
    /// `JellyfinLibraryResolver` needs to build display metadata and a
    /// playable file locally — no second request per title.
    /// Paginates through all results using `StartIndex` and `Limit` so servers
    /// with default page sizes (such as Silo or paginated Jellyfin instances)
    /// import complete libraries rather than only the first page.
    func items(
        userId: String,
        libraryId: String,
        includeItemTypes: String = "Movie,Series,Episode",
        onPageFetched: ((Int) -> Void)? = nil
    ) async throws -> [JellyfinMediaItem] {
        try await fetchItems(userId: userId, libraryId: libraryId, includeItemTypes: includeItemTypes, startingAt: 0, seenItemIDs: []) { page in
            onPageFetched?(page.nextStartIndex)
        }
    }

    /// Fetches pages starting at a saved server offset. The callback runs
    /// after each response page has been decoded and mapped, so callers can
    /// durably record it before another request begins.
    func items(
        userId: String,
        libraryId: String,
        includeItemTypes: String = "Movie,Series,Episode",
        startingAt: Int,
        seenItemIDs: Set<String> = [],
        onPageFetched: ((JellyfinItemsPage) throws -> Void)? = nil
    ) async throws -> [JellyfinMediaItem] {
        try await fetchItems(userId: userId, libraryId: libraryId, includeItemTypes: includeItemTypes, startingAt: startingAt, seenItemIDs: seenItemIDs, onPageFetched: onPageFetched)
    }

    /// One page of immediate children for an opened BoxSet. Unlike library
    /// sync, this deliberately does not recurse into every descendant folder.
    func itemsPage(
        userId: String,
        parentId: String,
        includeItemTypes: String,
        recursive: Bool = false,
        startingAt: Int = 0,
        limit: Int = 100
    ) async throws -> JellyfinItemsPage {
        let startIndex = max(0, startingAt)
        let safeLimit = min(max(1, limit), 100)
        let (data, response) = try await get("Users/\(userId)/Items", query: [
            "ParentId": parentId,
            "Recursive": recursive ? "true" : "false",
            "IncludeItemTypes": includeItemTypes,
            "Fields": Self.itemFields,
            "EnableImages": "true",
            "StartIndex": String(startIndex),
            "Limit": String(safeLimit)
        ])
        try Self.validate(response, data: data)

        let payload = try JSONDecoder().decode(ItemsPayload.self, from: data)
        if let reportedStartIndex = payload.StartIndex, reportedStartIndex != startIndex {
            throw ClientError(message: "The server returned a library page for the wrong offset")
        }
        let items = payload.Items.map { Self.mapMediaItem($0) }
        return JellyfinItemsPage(
            items: items,
            startIndex: startIndex,
            nextStartIndex: startIndex + payload.Items.count,
            totalRecordCount: payload.TotalRecordCount
        )
    }

    private func fetchItems(
        userId: String,
        libraryId: String,
        includeItemTypes: String,
        startingAt initialStartIndex: Int,
        seenItemIDs initialSeenItemIDs: Set<String>,
        onPageFetched: ((JellyfinItemsPage) throws -> Void)?
    ) async throws -> [JellyfinMediaItem] {
        var allItems: [JellyfinMediaItem] = []
        var seenIds = initialSeenItemIDs
        var startIndex = max(0, initialStartIndex)
        let pageSize = 100

        for _ in 0..<500 {
            try Task.checkCancellation()
            let responsePage = try await itemsPage(
                userId: userId,
                parentId: libraryId,
                includeItemTypes: includeItemTypes,
                recursive: true,
                startingAt: startIndex,
                limit: pageSize
            )
            if responsePage.items.isEmpty {
                return allItems
            }

            let pageItems = responsePage.items.filter { item in
                guard !seenIds.contains(item.id) else { return false }
                seenIds.insert(item.id)
                return true
            }

            guard !pageItems.isEmpty else {
                throw ClientError(message: "The server repeated a library page without advancing results")
            }

            allItems.append(contentsOf: pageItems)
            let nextStartIndex = responsePage.nextStartIndex
            try onPageFetched?(JellyfinItemsPage(
                items: pageItems,
                startIndex: responsePage.startIndex,
                nextStartIndex: nextStartIndex,
                totalRecordCount: responsePage.totalRecordCount
            ))
            startIndex = nextStartIndex

            if let total = responsePage.totalRecordCount, startIndex >= total {
                return allItems
            }
        }

        throw ClientError(message: "The server library exceeded the 500-page sync limit")
    }

    /// All episodes under one TV series, fetched hierarchically.
    /// Paginates results to handle large series and servers (such as Silo)
    /// that do not return Episode items in the top-level recursive library query.
    func episodes(
        seriesId: String,
        userId: String? = nil,
        onPageFetched: ((Int) -> Void)? = nil
    ) async throws -> [JellyfinMediaItem] {
        try await fetchEpisodes(seriesId: seriesId, userId: userId, startingAt: 0, seenItemIDs: []) { page in
            onPageFetched?(page.nextStartIndex)
        }
    }

    func episodes(
        seriesId: String,
        userId: String? = nil,
        startingAt: Int,
        seenItemIDs: Set<String> = [],
        onPageFetched: ((JellyfinItemsPage) throws -> Void)? = nil
    ) async throws -> [JellyfinMediaItem] {
        try await fetchEpisodes(seriesId: seriesId, userId: userId, startingAt: startingAt, seenItemIDs: seenItemIDs, onPageFetched: onPageFetched)
    }

    private func fetchEpisodes(
        seriesId: String,
        userId: String?,
        startingAt initialStartIndex: Int,
        seenItemIDs initialSeenItemIDs: Set<String>,
        onPageFetched: ((JellyfinItemsPage) throws -> Void)?
    ) async throws -> [JellyfinMediaItem] {
        var allEpisodes: [JellyfinMediaItem] = []
        var seenIds = initialSeenItemIDs
        var startIndex = max(0, initialStartIndex)
        let pageSize = 100

        for _ in 0..<500 {
            try Task.checkCancellation()

            var query: [String: String] = [
                "Fields": Self.itemFields,
                "EnableImages": "true",
                "StartIndex": String(startIndex),
                "Limit": String(pageSize)
            ]
            if let userId, !userId.isEmpty {
                query["userId"] = userId
            }

            let (data, response) = try await get("Shows/\(seriesId)/Episodes", query: query)
            try Self.validate(response, data: data)

            let payload = try JSONDecoder().decode(ItemsPayload.self, from: data)
            if let reportedStartIndex = payload.StartIndex, reportedStartIndex != startIndex {
                throw ClientError(message: "The server returned an episode page for the wrong offset")
            }
            if payload.Items.isEmpty {
                return allEpisodes
            }

            let pageItems = payload.Items.compactMap { item -> JellyfinMediaItem? in
                guard !seenIds.contains(item.Id) else { return nil }
                seenIds.insert(item.Id)
                return Self.mapMediaItem(item, fallbackSeriesId: seriesId, fallbackType: "Episode")
            }

            guard !pageItems.isEmpty else {
                throw ClientError(message: "The server repeated an episode page without advancing results")
            }

            allEpisodes.append(contentsOf: pageItems)
            let nextStartIndex = startIndex + payload.Items.count
            try onPageFetched?(JellyfinItemsPage(
                items: pageItems,
                startIndex: startIndex,
                nextStartIndex: nextStartIndex,
                totalRecordCount: payload.TotalRecordCount
            ))
            startIndex = nextStartIndex

            if let total = payload.TotalRecordCount, startIndex >= total {
                return allEpisodes
            }
        }

        throw ClientError(message: "The server episode list exceeded the 500-page sync limit")
    }

    // MARK: - Media URLs

    /// `{baseURL}/Items/{itemId}/Images/{type}?tag=...&api_key=...` — the
    /// same image Jellyfin's own web/TV clients show, so a poster the user
    /// picked manually in Jellyfin is exactly what appears on Home too.
    static func imageURL(baseURL: URL, itemId: String, imageType: String, tag: String?, accessToken: String) -> URL? {
        var components = URLComponents(url: baseURL.appendingPathComponent("Items/\(itemId)/Images/\(imageType)"), resolvingAgainstBaseURL: false)
        var query = [URLQueryItem(name: "api_key", value: accessToken)]
        if let tag { query.append(URLQueryItem(name: "tag", value: tag)) }
        components?.queryItems = query
        return components?.url
    }

    // MARK: - Plumbing

    private func get(_ path: String, query: [String: String] = [:]) async throws -> (Data, URLResponse) {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components?.url else {
            throw ClientError(message: "Invalid request URL")
        }
        var request = URLRequest(url: url)
        Self.applyAuthHeaders(to: &request, token: accessToken, serverKind: serverKind)
        // A library sync sends many requests in a row (one or more per series for
        // episodes). Servers behind a reverse proxy or a hosted plan can answer
        // 429 Too Many Requests, or 503 while busy. Wait and ask again instead of
        // failing the whole sync, but never sooner than the server asked, and
        // never for longer than we're willing to sit silently: then stop and say
        // when to try again.
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 429 || http.statusCode == 503 else {
                return (data, response)
            }
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After")
            guard attempt < Self.rateLimitRetryLimit else {
                throw RateLimitedError(retryAfter: Self.retryAfterSeconds(retryAfter))
            }
            switch Self.retryDecision(retryAfter: retryAfter, attempt: attempt) {
            case .retry(let delay):
                attempt += 1
                // Throws CancellationError at once if the sync is cancelled.
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            case .giveUp(let serverWait):
                throw RateLimitedError(retryAfter: serverWait)
            }
        }
    }

    static let rateLimitRetryLimit = 5
    /// The longest we wait before a retry. A server asking for more gets no
    /// early retry (that would only hit its limit again); the request fails
    /// with a "try again in" message instead.
    static let maxRetryWait: TimeInterval = 30

    enum RetryDecision: Equatable {
        case retry(after: TimeInterval)
        case giveUp(serverWait: TimeInterval)
    }

    /// The server's `Retry-After` when it sends one: wait exactly that long,
    /// or give up when it's longer than `maxRetryWait`. Otherwise back off
    /// 1, 2, 4, 8, 16 s.
    static func retryDecision(retryAfter: String?, attempt: Int, now: Date = Date()) -> RetryDecision {
        if let serverWait = retryAfterSeconds(retryAfter, now: now) {
            return serverWait <= maxRetryWait ? .retry(after: serverWait) : .giveUp(serverWait: serverWait)
        }
        return .retry(after: min(pow(2, Double(max(0, attempt))), maxRetryWait))
    }

    /// Seconds from `now` that a `Retry-After` value asks for: either a number
    /// of seconds or an HTTP date (RFC 9110: IMF-fixdate, or the obsolete
    /// RFC 850 and asctime forms). A date in the past means now. Nil when
    /// missing or unreadable.
    static func retryAfterSeconds(_ value: String?, now: Date = Date()) -> TimeInterval? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return nil }
        if let seconds = TimeInterval(trimmed) {
            return seconds.isFinite && seconds >= 0 ? seconds : nil
        }
        for formatter in httpDateFormatters {
            if let date = formatter.date(from: trimmed) {
                return max(0, date.timeIntervalSince(now))
            }
        }
        return nil
    }

    private static let httpDateFormatters: [DateFormatter] = [
        "EEE, dd MMM yyyy HH:mm:ss zzz",   // Sun, 06 Nov 1994 08:49:37 GMT
        "EEEE, dd-MMM-yy HH:mm:ss zzz",    // Sunday, 06-Nov-94 08:49:37 GMT
        "EEE MMM d HH:mm:ss yyyy",         // Sun Nov  6 08:49:37 1994
    ].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = format
        return formatter
    }

    /// The server keeps refusing requests (429/503) for longer than we wait.
    struct RateLimitedError: LocalizedError, Equatable {
        /// What the server asked for, in seconds, when it said.
        let retryAfter: TimeInterval?

        /// Longer waits than this (a day) get the generic message: a huge
        /// minute count wouldn't help, and converting an oversized header
        /// value to Int would trap.
        static let longestWaitShown: TimeInterval = 24 * 60 * 60

        /// Whole minutes to show, or nil for the generic "try again later".
        var minutesToShow: Int? {
            guard let retryAfter, retryAfter.isFinite, retryAfter > 0,
                  retryAfter <= Self.longestWaitShown else { return nil }
            return max(1, Int((retryAfter / 60).rounded(.up)))
        }

        var errorDescription: String? {
            guard let minutes = minutesToShow else {
                return L10n.string(
                    "jellyfin_error_rate_limited",
                    fallback: "The Jellyfin server is limiting requests. Try again later."
                )
            }
            return L10n.format(
                "jellyfin_error_rate_limited_minutes",
                fallback: "The Jellyfin server is limiting requests. Try again in about %d min.",
                minutes
            )
        }
    }

    private static func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw ClientError(message: "No response from server")
        }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 {
                throw ClientError(message: L10n.string("jellyfin_error_unauthorized", fallback: "Invalid API key or credentials"))
            }
            throw ClientError(message: L10n.format("jellyfin_error_status", fallback: "Server returned status %d", http.statusCode))
        }
    }
}
