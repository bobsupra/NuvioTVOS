import CryptoKit
import Foundation
import OSLog

/// Production company / network shown on the details Production row.
struct MetaCompany: Identifiable, Equatable, Hashable {
    var id: String { "\(kind.rawValue)-\(tmdbId ?? name.hashValue)" }
    let name: String
    let logoURL: String?
    let tmdbId: Int?
    let kind: Kind

    enum Kind: String, Equatable, Hashable {
        case production
        case network
    }
}

struct TmdbPersonMetadata: Identifiable, Equatable, Hashable {
    /// What kind of credit this person has. Separate from `role`, which for
    /// cast is the character's name and so can be any text, "Creator" included.
    enum Credit: Hashable {
        case creator
        case director
        case cast
    }

    /// The role shown for a series' creators (TMDB's "created by").
    static let creatorRole = "Creator"

    var id: String { tmdbId.map(String.init) ?? name }
    let name: String
    /// Shown under the name: "Creator", "Director", or a cast member's character.
    let role: String?
    let profileURL: String?
    let tmdbId: Int?
    /// Nil when the source doesn't say (AniList, fallbacks).
    var credit: Credit? = nil
    /// An AniList title's cast card is a character (`name`, `profileURL`) with its Japanese
    /// voice actor (`role`): the ids and the actor's photo open their AniList page.
    var aniListCharacterID: Int? = nil
    var aniListStaffID: Int? = nil
    var aniListStaffImage: String? = nil
    /// "mal" when the ids above are MyAnimeList's (a MAL title's cast, `MALSource`).
    var peopleSource: String? = nil

    /// Whether a click opens an AniList voice actor's or character's page.
    var hasAniListPage: Bool { aniListStaffID != nil || aniListCharacterID != nil }

    /// The role to show under the name: "Creator" and "Director" in the app's
    /// language, decided by the credit type; a cast member's character name,
    /// or any role from a source without a credit type, exactly as given.
    var displayRole: String? {
        switch credit {
        case .creator:
            return L10n.string("details_person_creator", fallback: "Creator")
        case .director:
            return L10n.string("details_director", fallback: "Director")
        case .cast, nil:
            let trimmed = role?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
    }
}

struct TmdbCreditMetadata {
    let cast: [String]
    let directors: [String]
    let writers: [String]
    let people: [TmdbPersonMetadata]

    var isEmpty: Bool {
        cast.isEmpty && directors.isEmpty && writers.isEmpty
    }

    func applying(to meta: NuvioMeta) -> NuvioMeta {
        NuvioMeta(
            id: meta.id,
            name: meta.name,
            description: meta.description,
            posterUrl: meta.posterUrl,
            backgroundUrl: meta.backgroundUrl,
            logoUrl: meta.logoUrl,
            imdbId: meta.imdbId,
            tmdbId: meta.tmdbId,
            type: meta.type,
            year: meta.year,
            genres: meta.genres,
            rating: meta.rating,
            releaseInfo: meta.releaseInfo,
            runtime: meta.runtime,
            cast: cast.isEmpty ? meta.cast : cast,
            director: directors.isEmpty ? meta.director : directors,
            writer: writers.isEmpty ? meta.writer : writers,
            certification: meta.certification,
            country: meta.country,
            language: meta.language,
            released: meta.released,
            status: meta.status,
            videos: meta.videos,
            trailerYtIds: meta.trailerYtIds,
            trailerStreams: meta.trailerStreams,
            externalRatings: meta.externalRatings,
            posterShape: meta.posterShape,
            isFromAddon: meta.isFromAddon,
            landscapePosterUrl: meta.landscapePosterUrl
        )
    }
}
/// Lightweight related-title card for More Like This / production browse.
struct RelatedTitle: Identifiable, Equatable {
    let id: String
    let type: String
    let name: String
    let posterURL: String?
    let year: String?
    let rating: Double?
    let overview: String?
    let backdropURL: String?
    /// Shown under the name in place of the type and year: an AniList role
    /// ("Tanjiro Kamado · 2019").
    let caption: String?

    init(
        id: String,
        type: String,
        name: String,
        posterURL: String?,
        year: String?,
        rating: Double?,
        overview: String?,
        backdropURL: String? = nil,
        caption: String? = nil
    ) {
        self.id = id
        self.type = type
        self.name = name
        self.posterURL = posterURL
        self.year = year
        self.rating = rating
        self.overview = overview
        self.backdropURL = backdropURL
        self.caption = caption
    }

    var asMeta: NuvioMeta {
        NuvioMeta(
            id: id,
            name: name,
            description: overview,
            // Trakt's related endpoint often returns the IMDb id but no usable
            // `images` payload. Cinemeta/Metahub exposes a stable poster URL
            // for every IMDb id, so use it immediately instead of showing an
            // empty poster while optional metadata enrichment runs.
            posterUrl: resolvedPosterURL,
            backgroundUrl: backdropURL,
            logoUrl: nil,
            imdbId: id.hasPrefix("tt") ? id : nil,
            tmdbId: id.hasPrefix("tmdb:") ? Int(id.dropFirst(5)) : nil,
            type: type,
            year: year.flatMap(Int.init),
            genres: nil,
            rating: rating,
            releaseInfo: year,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            status: nil,
            videos: nil,
            trailerYtIds: nil
        )
    }

    private static func cinemetaPosterURL(for id: String) -> String? {
        let imdbID = id.split(separator: ":", maxSplits: 1).first.map(String.init) ?? id
        guard imdbID.hasPrefix("tt") else { return nil }
        return "https://images.metahub.space/poster/small/\(imdbID)/img"
    }

    private var resolvedPosterURL: String? {
        // Prefer the same stable IMDb poster host used by the primary catalog.
        // Trakt often supplies a non-empty image path without a URL scheme,
        // which Swift's image loader must reject.
        if let cinemetaPosterURL = RelatedTitle.cinemetaPosterURL(for: id) {
            return cinemetaPosterURL
        }
        guard let posterURL,
              !posterURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return posterURL
    }
}

/// Network metadata and the sorted TV rails shown by the network catalog.
struct TmdbNetworkBrowseData: Equatable {
    let name: String
    let logoURL: String?
    let originCountry: String?
    let headquarters: String?
    let rails: [TmdbNetworkBrowseRail]
}

struct TmdbNetworkBrowseRail: Identifiable, Equatable {
    let id: String
    let title: String
    let items: [RelatedTitle]
}

/// TMDB helpers for details enrichment: production companies, more-like-this,
/// and discovering everything a company/network has made.
enum TmdbDetailsService {
    private static let apiBase = URL(string: "https://api.themoviedb.org/3")!
    private static let imageBase = "https://image.tmdb.org/t/p/"
    private static let localizedDetailsCache = TmdbLocalizedDetailsCache()
    private static let movieCollectionCache = TmdbMovieCollectionCache()
    private static let findCache = TmdbFindCache()
    private static let detailsCache = TmdbDetailsCache()

    private struct RequestContext: Sendable {
        let apiKey: String?
        let isEnabled: Bool
        let language: String
        let flags: [String: Bool]
    }

    @TaskLocal private static var requestContext: RequestContext?

    // A value snapshot, inherited by structured child tasks and nested calls.
    // The optional store lets regression tests exercise it without network I/O.
    static func withRequestContext<T>(
        defaults: UserDefaults? = nil,
        _ operation: () async -> T
    ) async -> T {
        if requestContext != nil { return await operation() }
        let store = defaults ?? ProfileSettings.current
        let resolvedKey = Self.resolvedApiKey(in: store)
        let keys = [
            SettingsKey.tmdbUseTrailers, SettingsKey.tmdbUseArtwork,
            SettingsKey.tmdbUseBasicInfo, SettingsKey.tmdbUseDetails,
            SettingsKey.tmdbUseCredits, SettingsKey.tmdbUseProductions,
            SettingsKey.tmdbUseNetworks, SettingsKey.tmdbUseEpisodes,
            SettingsKey.tmdbUseSeasonPosters, SettingsKey.tmdbUseMoreLikeThis,
            SettingsKey.tmdbUseCollections, SettingsKey.tmdbApplyToHome
        ]
        let flags = Dictionary(uniqueKeysWithValues: keys.map { key in
            (key, (store.object(forKey: key) as? Bool) ?? (key != SettingsKey.tmdbApplyToHome))
        })
        let context = RequestContext(
            apiKey: resolvedKey,
            isEnabled: (store.object(forKey: SettingsKey.tmdbEnabled) as? Bool) ?? false,
            language: TmdbMetadataLanguage.resolvedLanguage(in: store),
            flags: flags
        )
        return await $requestContext.withValue(context) { await operation() }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 10
        config.waitsForConnectivity = false
        config.requestCachePolicy = .useProtocolCachePolicy
        let totalRam = ProcessInfo.processInfo.physicalMemory
        let isLegacyDevice = totalRam <= 2_500_000_000 || !AppleTVCapability.current.supportsLiquidGlass
        config.urlCache = URLCache(
            memoryCapacity: isLegacyDevice ? (10 * 1024 * 1024) : (30 * 1024 * 1024),
            diskCapacity: isLegacyDevice ? (50 * 1024 * 1024) : (150 * 1024 * 1024),
            diskPath: "nuvio_tmdb_urlcache"
        )
        return URLSession(configuration: config)
    }()

    static func clearCache() async {
        await findCache.clear()
        await localizedDetailsCache.clear()
        await movieCollectionCache.clear()
        await detailsCache.clear()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    private static func data(for url: URL, timeout: TimeInterval = 8) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        return try await session.data(for: request)
    }

    /// Optional build-time TMDB API key bundled via Info.plist (`TMDB_API_KEY`),
    /// matching Android's `BuildConfig.TMDB_API_KEY` fallback across profiles.
    static var bundledApiKey: String? {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "TMDB_API_KEY") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.hasPrefix("$(") else { return nil }
        return raw
    }

    static func resolvedApiKey(in store: UserDefaults = ProfileSettings.current) -> String? {
        let userKey = ProviderCredentialStore.string(forKey: SettingsKey.tmdbApiKey, in: store)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return userKey.isEmpty ? bundledApiKey : userKey
    }

    static var currentApiKey: String? { apiKey }
    private static var apiKey: String? {
        if let requestContext { return requestContext.apiKey }
        return resolvedApiKey(in: ProfileSettings.current)
    }

    private static var isEnabled: Bool {
        if let requestContext { return requestContext.isEnabled }
        return (ProfileSettings.current.object(forKey: SettingsKey.tmdbEnabled) as? Bool) ?? false
    }

    static var preferredLanguage: String {
        if let requestContext { return requestContext.language }
        return TmdbMetadataLanguage.resolvedLanguage(in: ProfileSettings.current)
    }

    /// Opaque cache discriminator for trailer lookups. The key itself must
    /// never become part of a cache key or diagnostic string.
    static var trailerResolutionConfigurationIdentity: String {
        let keyFingerprint = currentApiKey.map {
            SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined()
        } ?? "no-key"
        return "\(isEnabled)|\(useTrailers)|\(keyFingerprint)"
    }

    static var useTrailers: Bool { tmdbBoolean(SettingsKey.tmdbUseTrailers) }
    static var useArtwork: Bool { tmdbBoolean(SettingsKey.tmdbUseArtwork) }
    static var useBasicInfo: Bool { tmdbBoolean(SettingsKey.tmdbUseBasicInfo) }
    static var useDetails: Bool { tmdbBoolean(SettingsKey.tmdbUseDetails) }
    static var useCredits: Bool { tmdbBoolean(SettingsKey.tmdbUseCredits) }
    static var useProductions: Bool { tmdbBoolean(SettingsKey.tmdbUseProductions) }
    static var useNetworks: Bool { tmdbBoolean(SettingsKey.tmdbUseNetworks) }
    static var useEpisodes: Bool { tmdbBoolean(SettingsKey.tmdbUseEpisodes) }
    static var useSeasonPosters: Bool { tmdbBoolean(SettingsKey.tmdbUseSeasonPosters) }
    static var useMoreLikeThis: Bool { tmdbBoolean(SettingsKey.tmdbUseMoreLikeThis) }
    static var useCollections: Bool { tmdbBoolean(SettingsKey.tmdbUseCollections) }
    static var useHomeEnrichment: Bool { tmdbBoolean(SettingsKey.tmdbApplyToHome, defaultValue: false) }

    // MARK: - Public

    static func resolveTmdbId(for meta: NuvioMeta) async -> (id: Int, mediaType: String)? {
        if requestContext == nil {
            return await withRequestContext { await resolveTmdbId(for: meta) }
        }
        guard isEnabled, apiKey != nil else { return nil }
        let mediaType = (meta.isSeries || isSeries(meta.type)) ? "tv" : "movie"

        // 1. Direct fast-path: if tmdbId is already known or id has tmdb: prefix, resolve in 0ms without network call
        if let tmdbId = meta.tmdbId, tmdbId > 0 {
            return (tmdbId, mediaType)
        }
        if meta.id.hasPrefix("tmdb:") {
            let stripped = meta.id.dropFirst(5)
            let idPart = stripped.split(separator: ":").first.map(String.init) ?? String(stripped)
            if let parsedId = Int(idPart), parsedId > 0 {
                return (parsedId, mediaType)
            }
        }

        // 2. If IMDb id is available, resolve via TMDB's /find/ endpoint with in-flight deduplication
        let imdb = meta.imdbId ?? (meta.id.hasPrefix("tt") ? meta.id.split(separator: ":").first.map(String.init) : nil)
        if let imdb, imdb.hasPrefix("tt"), let resolved = await findByImdb(imdb, mediaTypeHint: mediaType) {
            return resolved
        }

        return nil
    }

    /// The TMDB id a plugin's `getStreams` receives for an IMDb title, as on
    /// Android: any configured TMDB key is used, nil without one or a match.
    static func pluginTmdbId(forImdb imdbId: String, mediaType: String) async -> Int? {
        if requestContext == nil {
            return await withRequestContext { await pluginTmdbId(forImdb: imdbId, mediaType: mediaType) }
        }
        guard apiKey != nil, imdbId.hasPrefix("tt") else { return nil }
        return await findByImdb(imdbId, mediaTypeHint: mediaType)?.id
    }

    static func fetchCompanies(for meta: NuvioMeta) async -> [MetaCompany] {
        if requestContext == nil {
            return await withRequestContext { await fetchCompanies(for: meta) }
        }
        guard useProductions || useNetworks else { return [] }
        guard let resolved = await resolveTmdbId(for: meta) else { return [] }
        return await fetchCompanies(tmdbId: resolved.id, mediaType: resolved.mediaType)
    }

    static func fetchTrailerYouTubeId(for meta: NuvioMeta, language: String? = nil) async -> String? {
        if requestContext == nil {
            return await withRequestContext { await fetchTrailerYouTubeId(for: meta, language: language) }
        }
        guard useTrailers,
              apiKey != nil,
              let resolved = await resolveTmdbId(for: meta) else {
            return nil
        }
        return await fetchTrailerYouTubeId(tmdbId: resolved.id, mediaType: resolved.mediaType, language: language)
    }

    static func fetchTrailerYouTubeId(tmdbId: Int, mediaType: String, language: String? = nil) async -> String? {
        if requestContext == nil {
            return await withRequestContext { await fetchTrailerYouTubeId(tmdbId: tmdbId, mediaType: mediaType, language: language) }
        }
        guard let apiKey else { return nil }
        let targetLanguage = TmdbMetadataLanguage.normalized(language ?? preferredLanguage)

        // 1. Try target language first
        if let key = await fetchVideosKey(tmdbId: tmdbId, mediaType: mediaType, language: targetLanguage, apiKey: apiKey) {
            return key
        }

        // 2. Fallback to en-US if target language differs
        if targetLanguage.caseInsensitiveCompare("en-US") != .orderedSame {
            if let key = await fetchVideosKey(tmdbId: tmdbId, mediaType: mediaType, language: "en-US", apiKey: apiKey) {
                return key
            }
        }

        // 3. Fallback to unlocalized / all languages
        return await fetchVideosKey(tmdbId: tmdbId, mediaType: mediaType, language: nil, apiKey: apiKey)
    }

    private static func fetchVideosKey(tmdbId: Int, mediaType: String, language: String?, apiKey: String) async -> String? {
        var components = URLComponents(
            url: apiBase.appendingPathComponent("\(mediaType)/\(tmdbId)/videos"),
            resolvingAgainstBaseURL: false
        )!
        var queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        if let language, !language.isEmpty {
            queryItems.append(URLQueryItem(name: "language", value: language))
        }
        components.queryItems = queryItems
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TmdbVideosResponse.self, from: data) else {
            return nil
        }

        return decoded.results
            .filter { $0.site?.caseInsensitiveCompare("YouTube") == .orderedSame }
            .sorted { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank > rhs.rank }
                return (lhs.publishedAt ?? "") > (rhs.publishedAt ?? "")
            }
            .first?
            .key
    }

    static func fetchCredits(for meta: NuvioMeta) async -> TmdbCreditMetadata? {
        if requestContext == nil {
            return await withRequestContext { await fetchCredits(for: meta) }
        }
        guard useCredits,
              let apiKey,
              let resolved = await resolveTmdbId(for: meta) else {
            return nil
        }

        var components = URLComponents(
            url: apiBase.appendingPathComponent("\(resolved.mediaType)/\(resolved.id)/credits"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: preferredLanguage)
        ]
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TmdbCreditsResponse.self, from: data) else {
            return nil
        }

        func distinctNames(_ values: [String?]) -> [String] {
            var seen = Set<String>()
            return values.compactMap { value in
                guard let value = nonEmpty(value), seen.insert(value).inserted else { return nil }
                return value
            }
        }

        let cast = distinctNames(
            (decoded.cast ?? [])
                .sorted { ($0.order ?? Int.max) < ($1.order ?? Int.max) }
                .map(\.name)
        )
        let directors = distinctNames(
            (decoded.crew ?? [])
                .filter { $0.job?.caseInsensitiveCompare("Director") == .orderedSame }
                .map(\.name)
        )
        let writers = distinctNames(
            (decoded.crew ?? [])
                .filter {
                    let job = $0.job?.lowercased() ?? ""
                    return job.contains("writer") || job.contains("screenplay")
                }
                .map(\.name)
        )

        let creatorPeople = await fetchCreators(for: resolved)
        let directorPeople = (decoded.crew ?? [])
            .filter { $0.job?.caseInsensitiveCompare("Director") == .orderedSame }
            .compactMap { person -> TmdbPersonMetadata? in
                guard let name = nonEmpty(person.name) else { return nil }
                return TmdbPersonMetadata(
                    name: name,
                    role: "Director",
                    profileURL: imageURL(person.profilePath, size: "w500"),
                    tmdbId: person.id,
                    credit: .director
                )
            }
        let castPeople = (decoded.cast ?? [])
            .sorted { ($0.order ?? Int.max) < ($1.order ?? Int.max) }
            .compactMap { person -> TmdbPersonMetadata? in
                guard let name = nonEmpty(person.name) else { return nil }
                return TmdbPersonMetadata(
                    name: name,
                    role: nonEmpty(person.character),
                    profileURL: imageURL(person.profilePath, size: "w500"),
                    tmdbId: person.id,
                    credit: .cast
                )
            }

        var seenPeople = Set<String>()
        let people = (creatorPeople + directorPeople + castPeople).filter {
            seenPeople.insert($0.id).inserted
        }

        return TmdbCreditMetadata(
            cast: cast,
            directors: directors,
            writers: writers,
            people: people
        )
    }

    private static func fetchCreators(
        for resolved: (id: Int, mediaType: String)
    ) async -> [TmdbPersonMetadata] {
        guard resolved.mediaType == "tv", apiKey != nil else { return [] }
        guard let decoded = await fetchDetailsResponse(tmdbId: resolved.id, mediaType: resolved.mediaType) else {
            return []
        }
        return (decoded.createdBy ?? []).compactMap { creator in
            guard let name = nonEmpty(creator.name) else { return nil }
            return TmdbPersonMetadata(
                name: name,
                role: TmdbPersonMetadata.creatorRole,
                profileURL: imageURL(creator.profilePath, size: "w500"),
                tmdbId: creator.id,
                credit: .creator
            )
        }
    }

    static func fetchMoreLikeThis(for meta: NuvioMeta, limit: Int = 16) async -> [RelatedTitle] {
        if requestContext == nil {
            return await withRequestContext { await fetchMoreLikeThis(for: meta, limit: limit) }
        }
        guard useMoreLikeThis else { return [] }
        guard let resolved = await resolveTmdbId(for: meta) else { return [] }
        return await fetchRecommendations(
            tmdbId: resolved.id,
            mediaType: resolved.mediaType,
            limit: limit
        )
    }

    /// Fetches the TMDB movie collection franchise that this title belongs to,
    /// sorted in chronological release order.
    static func fetchCollection(for meta: NuvioMeta) async -> TmdbMovieCollection? {
        if requestContext == nil {
            return await withRequestContext { await fetchCollection(for: meta) }
        }
        guard useCollections, isEnabled, apiKey != nil else { return nil }
        let isSeries = meta.isSeries || isSeries(meta.type)
        guard !isSeries else { return nil }
        guard let resolved = await resolveTmdbId(for: meta), resolved.mediaType == "movie" else { return nil }
        guard let details = await fetchLocalizedDetails(tmdbId: resolved.id, mediaType: "movie"),
              let belongs = details.belongsToCollection,
              belongs.id > 0 else {
            return nil
        }
        return await fetchCollectionDetails(collectionId: belongs.id, fallbackName: belongs.name)
    }

    private static func fetchCollectionDetails(
        collectionId: Int,
        fallbackName: String?
    ) async -> TmdbMovieCollection? {
        guard let apiKey else { return nil }
        let cacheKey = "\(collectionId):\(preferredLanguage)"
        let cacheGeneration = await movieCollectionCache.snapshotGeneration()
        if let cached = await movieCollectionCache.value(for: cacheKey) {
            return cached
        }
        var components = URLComponents(
            url: apiBase.appendingPathComponent("collection/\(collectionId)"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: preferredLanguage)
        ]
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TmdbMovieCollectionResponse.self, from: data) else {
            return nil
        }

        let sortedParts = (decoded.parts ?? []).sorted { a, b in
            let dateA = a.releaseDate ?? ""
            let dateB = b.releaseDate ?? ""
            if dateA.isEmpty && dateB.isEmpty { return a.id < b.id }
            if dateA.isEmpty { return false }
            if dateB.isEmpty { return true }
            return dateA < dateB
        }

        let items = sortedParts.compactMap { mapDiscoverItemFast($0, defaultType: "movie") }
        guard !items.isEmpty else { return nil }

        let name = (decoded.name ?? fallbackName)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let collectionName = (name?.isEmpty == false)
            ? name!
            : L10n.string("settings_tmdb_module_collections", fallback: "Collections")

        let result = TmdbMovieCollection(
            id: decoded.id,
            name: collectionName,
            overview: decoded.overview?.trimmingCharacters(in: .whitespacesAndNewlines),
            posterURL: imageURL(decoded.posterPath, size: "w500"),
            backdropURL: imageURL(decoded.backdropPath, size: "w1280"),
            items: items
        )

        await movieCollectionCache.insert(result, for: cacheKey, ifGeneration: cacheGeneration)
        return result
    }

    /// Fetches full season and episode listings from TMDB, enabling unreleased/TBD episodes
    /// and accurate episode thumbnails/titles for ongoing and announced TV series.
    static func fetchEpisodes(for meta: NuvioMeta) async -> [NuvioVideo]? {
        if requestContext == nil {
            return await withRequestContext { await fetchEpisodes(for: meta) }
        }
        guard useEpisodes,
              let apiKey,
              let resolved = await resolveTmdbId(for: meta),
              resolved.mediaType == "tv" else {
            return nil
        }

        var components = URLComponents(
            url: apiBase.appendingPathComponent("tv/\(resolved.id)"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: preferredLanguage)
        ]
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let showDetails = try? JSONDecoder().decode(TmdbTvShowDetailsResponse.self, from: data) else {
            return nil
        }

        let seasonNumbers = (showDetails.seasons ?? []).compactMap { season -> Int? in
            guard let num = season.seasonNumber, num >= 0 else { return nil }
            return num
        }

        // For series with many seasons, avoid mass TMDB API hammering (e.g. 20-40 seasons).
        // Cinemeta already provides the full catalog episode list for the series.
        // Fetch TMDB enrichment for the active season, initial season, and recent/ongoing seasons.
        let targetSeasonNumbers: [Int]
        let maxFetchCount = 6
        if seasonNumbers.count > maxFetchCount {
            var selected = Set<Int>()
            if seasonNumbers.contains(1) { selected.insert(1) }
            let activeSeason = ContinueWatchingStore.item(for: meta)?.episodeNumbers?.season
                ?? ContinueWatchingStore.item(for: meta.id)?.episodeNumbers?.season
                ?? (meta.videos ?? []).first(where: { $0.season > 0 })?.season
            if let activeSeason, seasonNumbers.contains(activeSeason) {
                selected.insert(activeSeason)
                if seasonNumbers.contains(activeSeason + 1) {
                    selected.insert(activeSeason + 1)
                }
            }
            let regularSeasons = seasonNumbers.filter { $0 > 0 }
            for s in regularSeasons.suffix(3) {
                selected.insert(s)
            }
            targetSeasonNumbers = seasonNumbers.filter { selected.contains($0) }
        } else {
            targetSeasonNumbers = seasonNumbers
        }

        // Bounded batching (max 4 seasons at a time) to prevent memory spikes on massive series (e.g. 20-40 seasons)
        var allVideos: [NuvioVideo] = []
        let batchSize = 4
        for i in stride(from: 0, to: targetSeasonNumbers.count, by: batchSize) {
            let chunk = Array(targetSeasonNumbers[i..<min(i + batchSize, targetSeasonNumbers.count)])
            let chunkVideos = await withTaskGroup(of: [NuvioVideo].self) { group in
                for seasonNum in chunk {
                    group.addTask {
                        await fetchSeasonEpisodes(
                            parentId: meta.streamId,
                            tmdbId: resolved.id,
                            seasonNumber: seasonNum,
                            apiKey: apiKey
                        )
                    }
                }
                var batchResult: [NuvioVideo] = []
                for await seasonVideos in group {
                    batchResult.append(contentsOf: seasonVideos)
                }
                return batchResult
            }
            allVideos.append(contentsOf: chunkVideos)
        }
        return allVideos.isEmpty ? nil : allVideos
    }

    private static func fetchSeasonEpisodes(
        parentId: String,
        tmdbId: Int,
        seasonNumber: Int,
        apiKey: String
    ) async -> [NuvioVideo] {
        let requestedCode = preferredLanguage.split(separator: "-").first.map(String.init) ?? "en"
        var components = URLComponents(
            url: apiBase.appendingPathComponent("tv/\(tmdbId)/season/\(seasonNumber)"),
            resolvingAgainstBaseURL: false
        )!
        var queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: preferredLanguage)
        ]
        // Only request translations payload if non-English, avoiding massive redundant translation matrices
        if requestedCode.caseInsensitiveCompare("en") != .orderedSame {
            queryItems.append(URLQueryItem(name: "append_to_response", value: "translations"))
        }
        components.queryItems = queryItems
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let seasonDetails = try? JSONDecoder().decode(TmdbSeasonDetailsResponse.self, from: data) else {
            return []
        }

        if let eps = seasonDetails.episodes {
            for ep in eps {
                if let epNum = ep.episodeNumber, let avg = ep.voteAverage, avg > 0 {
                    let epSeason = ep.seasonNumber ?? seasonNumber
                    Task {
                        await TmdbEpisodeRatingsStore.shared.setRating(
                            tmdbId: tmdbId,
                            season: epSeason,
                            episode: epNum,
                            voteAverage: avg
                        )
                    }
                }
            }
        }

        let baseParentId = parentId.hasPrefix("tt") ? parentId : "tmdb:\(tmdbId)"
        return (seasonDetails.episodes ?? []).compactMap { ep -> NuvioVideo? in
            guard let epNum = ep.episodeNumber else { return nil }
            let epSeason = ep.seasonNumber ?? seasonNumber
            let ratingStr = ep.voteAverage.flatMap { $0 > 0 ? String(format: "%.1f", $0) : nil }

            let matchingTrans = ep.translations?.translations?.first(where: { item in
                guard let iso = item.iso6391, iso.caseInsensitiveCompare(requestedCode) == .orderedSame else {
                    return false
                }
                let hasName = !(item.data?.name?.isEmpty ?? true)
                let hasOverview = !(item.data?.overview?.isEmpty ?? true)
                return hasName || hasOverview
            })

            let epName = nonEmpty(matchingTrans?.data?.name) ?? nonEmpty(ep.name) ?? "Episode \(epNum)"
            let epOverview = nonEmpty(matchingTrans?.data?.overview) ?? nonEmpty(ep.overview)

            return NuvioVideo(
                id: "\(baseParentId):\(epSeason):\(epNum)",
                title: epName,
                season: epSeason,
                episode: epNum,
                thumbnail: imageURL(ep.stillPath, size: "w500"),
                overview: epOverview,
                released: nonEmpty(ep.airDate),
                rating: ratingStr
            )
        }
    }

    static func fetchEpisodeRating(
        tmdbId: Int,
        season: Int,
        episode: Int,
        session: URLSession = .shared,
        defaults: UserDefaults = ProfileSettings.current
    ) async -> Double? {
        if let cached = await TmdbEpisodeRatingsStore.shared.rating(tmdbId: tmdbId, season: season, episode: episode) {
            return cached
        }

        let key = Self.resolvedApiKey(in: defaults) ?? apiKey ?? ""
        guard !key.isEmpty else { return nil }

        let requestedLang = defaults.string(forKey: SettingsKey.tmdbLanguage) ?? preferredLanguage
        var components = URLComponents(
            url: apiBase.appendingPathComponent("tv/\(tmdbId)/season/\(season)"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: key),
            URLQueryItem(name: "language", value: requestedLang)
        ]
        guard let url = components.url,
              let (data, response) = try? await session.data(for: URLRequest(url: url)),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let seasonDetails = try? JSONDecoder().decode(TmdbSeasonDetailsResponse.self, from: data),
              let eps = seasonDetails.episodes else {
            return nil
        }

        for ep in eps {
            if let epNum = ep.episodeNumber, let avg = ep.voteAverage, avg > 0 {
                let epSeason = ep.seasonNumber ?? season
                await TmdbEpisodeRatingsStore.shared.setRating(
                    tmdbId: tmdbId,
                    season: epSeason,
                    episode: epNum,
                    voteAverage: avg
                )
            }
        }

        return await TmdbEpisodeRatingsStore.shared.rating(tmdbId: tmdbId, season: season, episode: episode)
    }

    /// Applies the selected TMDB language to user-facing text while retaining
    /// Cinemeta/add-on values wherever TMDB has no translation.
    static func localizedMetadata(for meta: NuvioMeta) async -> NuvioMeta {
        if requestContext == nil {
            return await withRequestContext { await localizedMetadata(for: meta) }
        }
        guard useBasicInfo || useArtwork else { return meta }
        guard let resolved = await resolveTmdbId(for: meta),
              let details = await fetchLocalizedDetails(
                tmdbId: resolved.id,
                mediaType: resolved.mediaType
              ) else {
            return meta
        }

        let requestedCode = preferredLanguage.split(separator: "-").first.map(String.init) ?? "en"

        let matchingTranslation = details.translations?.translations?.first(where: {
            $0.iso6391?.caseInsensitiveCompare(requestedCode) == .orderedSame
                && (!($0.data?.title?.isEmpty ?? true) || !($0.data?.name?.isEmpty ?? true) || !($0.data?.overview?.isEmpty ?? true))
        })

        let translatedTitle = nonEmpty(matchingTranslation?.data?.title ?? matchingTranslation?.data?.name)
        let translatedOverview = nonEmpty(matchingTranslation?.data?.overview)

        let rawTitle = nonEmpty(details.title ?? details.name)
        let originalTitle = nonEmpty(details.originalTitle ?? details.originalName)

        let localizedTitle: String?
        if let translatedTitle {
            localizedTitle = translatedTitle
        } else if requestedCode != "en",
                  rawTitle == originalTitle,
                  let originalLanguage = nonEmpty(details.originalLanguage),
                  originalLanguage.caseInsensitiveCompare(requestedCode) != .orderedSame {
            localizedTitle = nil
        } else {
            localizedTitle = rawTitle
        }

        let localizedOverview = translatedOverview ?? nonEmpty(details.overview)

        let localizedGenres = details.genres?
            .compactMap { nonEmpty($0.name) }
            .nilIfEmpty
        let tmdbPosterURL = useArtwork ? imageURL(details.posterPath, size: "w500") : nil
        let tmdbBackgroundURL = useArtwork ? imageURL(details.backdropPath, size: "w1280") : nil
        let tmdbLogoPath = useArtwork
            ? preferredLogoPath(from: details.images?.logos)
            : nil
        let tmdbLogoURL = imageURL(tmdbLogoPath, size: "w500")

        let keepAddonArtwork = meta.isFromAddon == true
        let resolvedBackground = (keepAddonArtwork && nonEmpty(meta.backgroundUrl) != nil)
            ? meta.backgroundUrl
            : (tmdbBackgroundURL ?? meta.backgroundUrl)

        let resolvedCertification: String? = {
            if let cert = nonEmpty(meta.certification) {
                return cert
            }
            if resolved.mediaType == "tv" {
                return selectTvAgeRating(from: details.contentRatings?.results, language: preferredLanguage)
            } else {
                return selectMovieAgeRating(from: details.releaseDates?.results, language: preferredLanguage)
            }
        }()

        let resolvedType = (!meta.isSeries && resolved.mediaType == "tv") ? "series" : meta.type
        return NuvioMeta(
            id: meta.id,
            name: localizedTitle ?? meta.name,
            description: localizedOverview ?? meta.description,
            posterUrl: nonEmpty(meta.posterUrl) ?? tmdbPosterURL,
            backgroundUrl: resolvedBackground,
            logoUrl: tmdbLogoURL ?? meta.logoUrl,
            imdbId: meta.imdbId,
            tmdbId: meta.tmdbId ?? resolved.id,
            type: resolvedType,
            year: meta.year,
            genres: localizedGenres ?? meta.genres,
            rating: meta.rating,
            releaseInfo: meta.releaseInfo,
            runtime: meta.runtime,
            cast: meta.cast,
            director: meta.director,
            writer: meta.writer,
            certification: resolvedCertification,
            country: meta.country,
            language: nonEmpty(details.originalLanguage) ?? meta.language,
            released: meta.released,
            status: meta.status,
            videos: meta.videos,
            trailerYtIds: meta.trailerYtIds,
            trailerStreams: meta.trailerStreams,
            externalRatings: meta.externalRatings,
            posterShape: meta.posterShape,
            isFromAddon: meta.isFromAddon,
            landscapePosterUrl: nonEmpty(meta.landscapePosterUrl)
        )
    }

    /// The backdrop and title logo of a TMDB title, by id and nothing else
    /// (no titles or descriptions). Used for AniList films that TheTVDB has
    /// no pictures of. nil without TMDB, its key, or TMDB artwork turned on.
    static func artwork(tmdbId: Int, mediaType: String) async -> (background: String?, logo: String?)? {
        if requestContext == nil {
            return await withRequestContext { await artwork(tmdbId: tmdbId, mediaType: mediaType) }
        }
        guard isEnabled, apiKey != nil, useArtwork, tmdbId > 0,
              let details = await fetchLocalizedDetails(tmdbId: tmdbId, mediaType: mediaType) else { return nil }
        let background = imageURL(details.backdropPath, size: "w1280")
        let logo = imageURL(preferredLogoPath(from: details.images?.logos), size: "w500")
        guard background != nil || logo != nil else { return nil }
        return (background, logo)
    }

    /// Applies the lightweight TMDB title/description/artwork enrichment to
    /// catalog cards while preserving their source order. The details screen
    /// remains the only place that requests credits and episode data.
    static func localizedMetadata(for metas: [NuvioMeta]) async -> [NuvioMeta] {
        if requestContext == nil {
            return await withRequestContext { await localizedMetadata(for: metas) }
        }
        guard isEnabled, useHomeEnrichment, useBasicInfo || useArtwork, !metas.isEmpty else { return metas }

        var localized = metas
        let chunkSize = 6
        for chunkStart in stride(from: 0, to: metas.count, by: chunkSize) {
            let chunkEnd = min(chunkStart + chunkSize, metas.count)
            let chunkIndices = Array(chunkStart..<chunkEnd)
            let chunkResults = await withTaskGroup(of: (Int, NuvioMeta).self) { group in
                for index in chunkIndices {
                    let item = metas[index]
                    group.addTask {
                        (index, await localizedMetadata(for: item))
                    }
                }
                var results: [(Int, NuvioMeta)] = []
                for await result in group {
                    results.append(result)
                }
                return results
            }
            for (index, item) in chunkResults {
                localized[index] = item
            }
        }
        return localized
    }

    /// All titles from a production company or network (movies + TV when applicable).
    static func discoverTitles(
        company: MetaCompany,
        page: Int = 1
    ) async -> [RelatedTitle] {
        if requestContext == nil {
            return await withRequestContext { await discoverTitles(company: company, page: page) }
        }
        let moduleEnabled = company.kind == .production ? useProductions : useNetworks
        guard moduleEnabled,
              isEnabled,
              let apiKey,
              let companyId = company.tmdbId,
              companyId > 0 else {
            return []
        }

        switch company.kind {
        case .production:
            async let movies = discover(
                endpoint: "discover/movie",
                companyParam: "with_companies",
                companyId: companyId,
                mediaType: "movie",
                page: page,
                apiKey: apiKey
            )
            async let shows = discover(
                endpoint: "discover/tv",
                companyParam: "with_companies",
                companyId: companyId,
                mediaType: "series",
                page: page,
                apiKey: apiKey
            )
            let combined = await movies + shows
            return dedupe(combined)
        case .network:
            return await discover(
                endpoint: "discover/tv",
                companyParam: "with_networks",
                companyId: companyId,
                mediaType: "series",
                page: page,
                apiKey: apiKey
            )
        }
    }

    /// Loads the network identity plus the same sorted rails used by Android TV.
    /// Networks are TV-only in TMDB, so this intentionally does not request movie
    /// results or make a separate request for each title.
    static func fetchNetworkBrowse(company: MetaCompany) async -> TmdbNetworkBrowseData? {
        if requestContext == nil {
            return await withRequestContext { await fetchNetworkBrowse(company: company) }
        }
        guard company.kind == .network,
              isEnabled,
              let apiKey,
              let networkId = company.tmdbId,
              networkId > 0 else {
            return nil
        }

        async let header = fetchNetworkHeader(networkId: networkId, fallback: company)
        async let popular = discover(
            endpoint: "discover/tv",
            companyParam: "with_networks",
            companyId: networkId,
            mediaType: "series",
            page: 1,
            apiKey: apiKey,
            sortBy: "popularity.desc"
        )
        async let topRated = discover(
            endpoint: "discover/tv",
            companyParam: "with_networks",
            companyId: networkId,
            mediaType: "series",
            page: 1,
            apiKey: apiKey,
            sortBy: "vote_average.desc",
            voteCountFloor: 100
        )
        async let recent = discover(
            endpoint: "discover/tv",
            companyParam: "with_networks",
            companyId: networkId,
            mediaType: "series",
            page: 1,
            apiKey: apiKey,
            sortBy: "first_air_date.desc"
        )

        let resolvedHeader = await header
        let popularTitles = await popular
        let topRatedTitles = await topRated
        let recentTitles = await recent
        let rails = [
            TmdbNetworkBrowseRail(id: "popular", title: "Series • Popular", items: popularTitles),
            TmdbNetworkBrowseRail(id: "top-rated", title: "Series • Top Rated", items: topRatedTitles),
            TmdbNetworkBrowseRail(id: "recent", title: "Series • Recent", items: recentTitles)
        ].filter { !$0.items.isEmpty }

        guard resolvedHeader != nil || !rails.isEmpty else { return nil }
        return TmdbNetworkBrowseData(
            name: resolvedHeader?.name ?? company.name,
            logoURL: resolvedHeader?.logoURL ?? company.logoURL,
            originCountry: resolvedHeader?.originCountry,
            headquarters: resolvedHeader?.headquarters,
            rails: rails
        )
    }

    static func discoverTitles(person: TmdbPersonMetadata) async -> [RelatedTitle] {
        if requestContext == nil {
            return await withRequestContext { await discoverTitles(person: person) }
        }
        guard useCredits,
              isEnabled,
              let apiKey,
              let personId = person.tmdbId,
              personId > 0 else {
            return []
        }

        var components = URLComponents(
            url: apiBase.appendingPathComponent("person/\(personId)/combined_credits"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: preferredLanguage)
        ]
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TmdbPersonCreditsResponse.self, from: data) else {
            return []
        }

        let sourceItems: [TmdbListItem]
        switch person.credit {
        case .director:
            sourceItems = decoded.crew.filter {
                $0.job?.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare("Director") == .orderedSame
            }
        case .cast:
            sourceItems = decoded.cast
        case .creator, nil:
            sourceItems = decoded.cast + decoded.crew
        }

        var seen = Set<String>()
        return sourceItems
            .filter {
                let mediaType = $0.mediaType?.lowercased()
                return mediaType == "movie" || mediaType == "tv"
            }
            .sorted { ($0.voteAverage ?? 0) > ($1.voteAverage ?? 0) }
            .compactMap { item in
                guard seen.insert("\(item.mediaType ?? ""):\(item.id)").inserted else { return nil }
                return mapDiscoverItemFast(
                    item,
                    defaultType: item.mediaType?.lowercased() == "tv" ? "series" : "movie"
                )
            }
    }

    static var isPeopleSearchAvailable: Bool {
        if let requestContext {
            return requestContext.isEnabled && !(requestContext.apiKey?.isEmpty ?? true)
        }
        return isEnabled && !(apiKey?.isEmpty ?? true)
    }

    /// Searches TMDB for actors, directors, and other people matching `query`.
    /// Returns an empty array when TMDB is disabled or no API key is configured.
    static func searchPeople(query: String, limit: Int = 20) async -> [TmdbPersonMetadata] {
        if requestContext == nil {
            return await withRequestContext { await searchPeople(query: query, limit: limit) }
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2,
              isEnabled,
              let apiKey,
              !apiKey.isEmpty else {
            return []
        }

        var components = URLComponents(
            url: apiBase.appendingPathComponent("search/person"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: preferredLanguage),
            URLQueryItem(name: "query", value: trimmed),
            URLQueryItem(name: "include_adult", value: "false"),
            URLQueryItem(name: "page", value: "1")
        ]
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TmdbPersonSearchResponse.self, from: data) else {
            return []
        }

        var seen = Set<Int>()
        return decoded.results
            .filter { ($0.adult ?? false) == false }
            .sorted { ($0.popularity ?? 0) > ($1.popularity ?? 0) }
            .compactMap { item -> TmdbPersonMetadata? in
                guard item.id > 0, seen.insert(item.id).inserted else { return nil }
                let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !name.isEmpty else { return nil }
                let mappedRole = personSearchRole(for: item.knownForDepartment)
                return TmdbPersonMetadata(
                    name: name,
                    role: mappedRole.role,
                    profileURL: imageURL(item.profilePath, size: "w185"),
                    tmdbId: item.id,
                    credit: mappedRole.credit
                )
            }
            .prefix(max(0, limit))
            .map { $0 }
    }

    /// Selects high-confidence person matches for the slim People row inside Search → All,
    /// avoiding noisy crew matches on movie/series title searches.
    static func strongPersonMatches(
        from people: [TmdbPersonMetadata],
        for query: String,
        maxCount: Int = 8
    ) -> [TmdbPersonMetadata] {
        let normalizedQuery = normalizePersonSearchText(query)
        let queryTokens = normalizedQuery.split(separator: " ").map(String.init)
        guard !queryTokens.isEmpty, normalizedQuery.count >= 2 else { return [] }

        var scored: [(person: TmdbPersonMetadata, score: Int, hasPhoto: Bool, index: Int)] = []
        for (index, person) in people.enumerated() {
            let normalizedName = normalizePersonSearchText(person.name)
            guard !normalizedName.isEmpty else { continue }
            let nameTokens = normalizedName.split(separator: " ").map(String.init)
            let hasPhoto = !(person.profileURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

            let score: Int
            if normalizedName == normalizedQuery {
                score = 3
            } else if queryTokens.count >= 2,
                      normalizedName.hasPrefix(normalizedQuery) {
                score = 2
            } else if queryTokens.count >= 2,
                      queryTokens.allSatisfy({ qt in nameTokens.contains(where: { $0.hasPrefix(qt) }) }) {
                score = 1
            } else if queryTokens.count == 1,
                      let qt = queryTokens.first,
                      qt.count >= 3,
                      hasPhoto,
                      nameTokens.contains(qt) {
                score = 1
            } else if queryTokens.count == 1,
                      let qt = queryTokens.first,
                      qt.count >= 4,
                      hasPhoto,
                      normalizedName.hasPrefix(qt) {
                score = 2
            } else {
                continue
            }

            scored.append((person: person, score: score, hasPhoto: hasPhoto, index: index))
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.hasPhoto != rhs.hasPhoto { return lhs.hasPhoto && !rhs.hasPhoto }
                return lhs.index < rhs.index
            }
            .prefix(max(0, maxCount))
            .map(\.person)
    }

    private static func normalizePersonSearchText(_ raw: String) -> String {
        raw.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }
            .joined()
            .split(separator: " ")
            .joined(separator: " ")
    }

    private static func personSearchRole(
        for department: String?
    ) -> (credit: TmdbPersonMetadata.Credit?, role: String?) {
        let trimmed = department?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch trimmed.lowercased() {
        case "acting":
            return (.cast, L10n.string("search_person_role_actor", fallback: "Actor"))
        case "directing":
            return (.director, nil)
        case "writing":
            return (nil, L10n.string("details_writer", fallback: "Writer"))
        case "creator":
            return (.creator, nil)
        case "":
            return (nil, nil)
        default:
            return (nil, trimmed)
        }
    }

    // MARK: - Private

    private static func isSeries(_ type: String) -> Bool {
        NuvioMeta.isSeriesType(type)
    }

    private static func findByImdb(_ imdbId: String, mediaTypeHint: String? = nil) async -> (id: Int, mediaType: String)? {
        await findCache.resolve(for: imdbId) {
            guard let apiKey else { return nil }
            var components = URLComponents(
                url: apiBase.appendingPathComponent("find/\(imdbId)"),
                resolvingAgainstBaseURL: false
            )!
            components.queryItems = [
                URLQueryItem(name: "api_key", value: apiKey),
                URLQueryItem(name: "external_source", value: "imdb_id"),
                URLQueryItem(name: "language", value: preferredLanguage)
            ]
            guard let url = components.url,
                  let (data, response) = try? await data(for: url),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let decoded = try? JSONDecoder().decode(TmdbFindResponse.self, from: data) else {
                return nil
            }
            if mediaTypeHint == "tv" {
                if let show = decoded.tvResults?.first {
                    return (show.id, "tv")
                }
                if let movie = decoded.movieResults?.first {
                    return (movie.id, "movie")
                }
            } else {
                if let movie = decoded.movieResults?.first {
                    return (movie.id, "movie")
                }
                if let show = decoded.tvResults?.first {
                    return (show.id, "tv")
                }
            }
            return nil
        }
    }

    private static func fetchDetailsResponse(tmdbId: Int, mediaType: String) async -> TmdbDetailsResponse? {
        guard let apiKey else { return nil }
        let cacheKey = "\(mediaType):\(tmdbId):\(preferredLanguage)"
        return await detailsCache.resolve(for: cacheKey) {
            var components = URLComponents(
                url: apiBase.appendingPathComponent("\(mediaType)/\(tmdbId)"),
                resolvingAgainstBaseURL: false
            )!
            components.queryItems = [
                URLQueryItem(name: "api_key", value: apiKey),
                URLQueryItem(name: "language", value: preferredLanguage)
            ]
            guard let url = components.url,
                  let (data, response) = try? await data(for: url),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let decoded = try? JSONDecoder().decode(TmdbDetailsResponse.self, from: data) else {
                return nil
            }
            return decoded
        }
    }

    private static func fetchCompanies(tmdbId: Int, mediaType: String) async -> [MetaCompany] {
        guard let decoded = await fetchDetailsResponse(tmdbId: tmdbId, mediaType: mediaType) else {
            return []
        }

        var companies: [MetaCompany] = []
        if useProductions {
            for company in decoded.productionCompanies ?? [] {
                guard let name = company.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty else { continue }
                companies.append(
                    MetaCompany(
                        name: name,
                        logoURL: imageURL(company.logoPath, size: "w500"),
                        tmdbId: company.id,
                        kind: .production
                    )
                )
            }
        }
        if useNetworks {
            for network in decoded.networks ?? [] {
                guard let name = network.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty else { continue }
                companies.append(
                    MetaCompany(
                        name: name,
                        logoURL: imageURL(network.logoPath, size: "w500"),
                        tmdbId: network.id,
                        kind: .network
                    )
                )
            }
        }
        return companies
    }

    private static func fetchRecommendations(
        tmdbId: Int,
        mediaType: String,
        limit: Int
    ) async -> [RelatedTitle] {
        guard let apiKey else { return [] }
        var components = URLComponents(
            url: apiBase.appendingPathComponent("\(mediaType)/\(tmdbId)/recommendations"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: preferredLanguage)
        ]
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TmdbPagedResults.self, from: data) else {
            return []
        }

        let defaultType = mediaType == "tv" ? "series" : "movie"
        // Skip per-item IMDb lookup here for speed; CatalogRepository maps tmdb: → imdb on open.
        return decoded.results.prefix(limit).compactMap {
            mapDiscoverItemFast($0, defaultType: defaultType)
        }
    }

    private static func discover(
        endpoint: String,
        companyParam: String,
        companyId: Int,
        mediaType: String,
        page: Int,
        apiKey: String,
        sortBy: String = "popularity.desc",
        voteCountFloor: Int? = nil
    ) async -> [RelatedTitle] {
        var components = URLComponents(
            url: apiBase.appendingPathComponent(endpoint),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: companyParam, value: String(companyId)),
            URLQueryItem(name: "sort_by", value: sortBy),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "language", value: preferredLanguage)
        ]
        if let voteCountFloor {
            components.queryItems?.append(URLQueryItem(name: "vote_count.gte", value: String(voteCountFloor)))
        }
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TmdbPagedResults.self, from: data) else {
            return []
        }

        return decoded.results.prefix(40).compactMap {
            mapDiscoverItemFast($0, defaultType: mediaType)
        }
    }

    private static func fetchNetworkHeader(
        networkId: Int,
        fallback: MetaCompany
    ) async -> TmdbNetworkHeader? {
        guard let apiKey else { return nil }
        var components = URLComponents(
            url: apiBase.appendingPathComponent("network/\(networkId)"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: preferredLanguage)
        ]
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TmdbNetworkDetailsResponse.self, from: data) else {
            return TmdbNetworkHeader(
                name: fallback.name,
                logoURL: fallback.logoURL,
                originCountry: nil,
                headquarters: nil
            )
        }
        return TmdbNetworkHeader(
            name: nonEmpty(decoded.name) ?? fallback.name,
            logoURL: imageURL(decoded.logoPath, size: "w500") ?? fallback.logoURL,
            originCountry: nonEmpty(decoded.originCountry),
            headquarters: nonEmpty(decoded.headquarters)
        )
    }

    /// Fast mapping without per-item external_ids network calls.
    private static func mapDiscoverItemFast(
        _ item: TmdbListItem,
        defaultType: String
    ) -> RelatedTitle? {
        guard item.id > 0 else { return nil }
        let name = (item.title ?? item.name)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else { return nil }

        let mediaType = (item.mediaType?.lowercased() == "tv") ? "tv"
            : (item.mediaType?.lowercased() == "movie") ? "movie"
            : (defaultType == "series" ? "tv" : "movie")
        let nuvioType = mediaType == "tv" ? "series" : "movie"
        let year = (item.releaseDate ?? item.firstAirDate).flatMap { String($0.prefix(4)) }
        let poster = imageURL(item.posterPath, size: "w500")
            ?? imageURL(item.backdropPath, size: "w780")

        return RelatedTitle(
            id: "tmdb:\(item.id)",
            type: nuvioType,
            name: name,
            posterURL: poster,
            year: year,
            rating: item.voteAverage.flatMap { $0 > 0 ? $0 : nil },
            overview: item.overview?.trimmingCharacters(in: .whitespacesAndNewlines),
            backdropURL: imageURL(item.backdropPath, size: "w1280")
        )
    }

    private static func imageURL(_ path: String?, size: String) -> String? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else { return nil }
        if path.lowercased().hasPrefix("http") { return path }
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        return imageBase + size + normalizedPath
    }

    private static func preferredLogoPath(from logos: [TmdbLogoDTO]?) -> String? {
        guard let logos, !logos.isEmpty else { return nil }
        let requestedCode = preferredLanguage
            .split(separator: "-")
            .first
            .map(String.init)
            ?? "en"

        return logos.first(where: {
            $0.iso6391?.caseInsensitiveCompare(requestedCode) == .orderedSame
        })?.filePath
            ?? logos.first(where: {
                $0.iso6391?.caseInsensitiveCompare("en") == .orderedSame
            })?.filePath
            ?? logos.first(where: { $0.iso6391 == nil })?.filePath
            ?? logos.first?.filePath
    }

    private static func fetchLocalizedDetails(
        tmdbId: Int,
        mediaType: String
    ) async -> TmdbLocalizedDetailsResponse? {
        guard let apiKey else { return nil }
        let cacheKey = "\(mediaType):\(tmdbId):\(preferredLanguage)"
        let cacheGeneration = await localizedDetailsCache.snapshotGeneration()
        if let cached = await localizedDetailsCache.value(for: cacheKey) {
            return cached
        }
        var components = URLComponents(
            url: apiBase.appendingPathComponent("\(mediaType)/\(tmdbId)"),
            resolvingAgainstBaseURL: false
        )!
        var appendItems = ["images", "translations"]
        if mediaType == "tv" {
            appendItems.append("content_ratings")
        } else {
            appendItems.append("release_dates")
        }
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: preferredLanguage),
            URLQueryItem(name: "append_to_response", value: appendItems.joined(separator: ",")),
            URLQueryItem(
                name: "include_image_language",
                value: "\(preferredLanguage),en,null"
            )
        ]
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }
        guard let decoded = try? JSONDecoder().decode(TmdbLocalizedDetailsResponse.self, from: data) else {
            return nil
        }
        await localizedDetailsCache.insert(decoded, for: cacheKey, ifGeneration: cacheGeneration)
        if mediaType == "movie" {
            let availability = selectMovieReleaseAvailability(from: decoded.releaseDates?.results)
            if availability.hasAny {
                Task { @MainActor in
                    CatalogQualityBadgeStore.shared.recordReleaseAvailability(availability, forTmdbId: tmdbId)
                }
            }
        }
        return decoded
    }

    private static func preferredRegions(for language: String) -> [String] {
        var regions: [String] = []
        let parts = language.split(separator: "-")
        if parts.count > 1, parts[1].count == 2 {
            regions.append(parts[1].uppercased())
        }
        let currentRegion = Locale.current.region?.identifier.uppercased()
        if let currentRegion, currentRegion.count == 2, !regions.contains(currentRegion) {
            regions.append(currentRegion)
        }
        if !regions.contains("US") {
            regions.append("US")
        }
        if !regions.contains("GB") {
            regions.append("GB")
        }
        return regions
    }

    private static func selectTvAgeRating(
        from contentRatings: [TmdbTvContentRatingDTO]?,
        language: String
    ) -> String? {
        guard let contentRatings, !contentRatings.isEmpty else { return nil }
        let regions = preferredRegions(for: language)
        let byRegion = Dictionary(
            contentRatings.compactMap { item -> (String, String)? in
                guard let code = item.iso31661?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                      let rating = item.rating?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rating.isEmpty else { return nil }
                return (code, rating)
            },
            uniquingKeysWith: { first, _ in first }
        )
        for region in regions {
            if let rating = byRegion[region] {
                return rating
            }
        }
        return contentRatings
            .compactMap { $0.rating?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private static func selectMovieAgeRating(
        from releaseDates: [TmdbMovieReleaseDateCountryDTO]?,
        language: String
    ) -> String? {
        guard let releaseDates, !releaseDates.isEmpty else { return nil }
        let regions = preferredRegions(for: language)
        let byRegion = Dictionary(
            releaseDates.compactMap { item -> (String, TmdbMovieReleaseDateCountryDTO)? in
                guard let code = item.iso31661?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() else { return nil }
                return (code, item)
            },
            uniquingKeysWith: { first, _ in first }
        )
        for region in regions {
            if let country = byRegion[region] {
                let rating = country.releaseDates?
                    .compactMap { $0.certification?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty }
                if let rating, !rating.isEmpty {
                    return rating
                }
            }
        }
        return releaseDates
            .flatMap { $0.releaseDates ?? [] }
            .compactMap { $0.certification?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private static func selectMovieReleaseAvailability(
        from releaseDates: [TmdbMovieReleaseDateCountryDTO]?,
        now: Date = Date()
    ) -> CatalogReleaseAvailability {
        guard let releaseDates, !releaseDates.isEmpty else {
            return CatalogReleaseAvailability()
        }
        var availability = CatalogReleaseAvailability()
        for country in releaseDates {
            for item in country.releaseDates ?? [] {
                guard let type = item.type, type == 4 || type == 5 else { continue }
                guard let date = CatalogQualityParser.parseReleaseDatePrefix(item.releaseDate),
                      date <= now else { continue }
                if type == 5 {
                    availability.hasReleasedPhysical = true
                } else if type == 4 {
                    availability.hasReleasedDigital = true
                }
                if availability.hasReleasedPhysical && availability.hasReleasedDigital {
                    return availability
                }
            }
        }
        return availability
    }

    static func fetchCertification(for meta: NuvioMeta) async -> String? {
        if requestContext == nil {
            return await withRequestContext { await fetchCertification(for: meta) }
        }
        if let cert = nonEmpty(meta.certification) {
            return cert
        }
        guard let resolved = await resolveTmdbId(for: meta) else { return nil }
        let cacheKey = "\(resolved.mediaType):\(resolved.id):\(preferredLanguage)"
        if let cached = await localizedDetailsCache.value(for: cacheKey) {
            let rating = (resolved.mediaType == "tv")
                ? selectTvAgeRating(from: cached.contentRatings?.results, language: preferredLanguage)
                : selectMovieAgeRating(from: cached.releaseDates?.results, language: preferredLanguage)
            if let rating = nonEmpty(rating) {
                return rating
            }
        }
        guard let apiKey else { return nil }
        let endpoint = (resolved.mediaType == "tv")
            ? "tv/\(resolved.id)/content_ratings"
            : "movie/\(resolved.id)/release_dates"
        var components = URLComponents(
            url: apiBase.appendingPathComponent(endpoint),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey)
        ]
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }
        if resolved.mediaType == "tv" {
            let decoded = try? JSONDecoder().decode(TmdbTvContentRatingsContainer.self, from: data)
            return selectTvAgeRating(from: decoded?.results, language: preferredLanguage)
        } else {
            let decoded = try? JSONDecoder().decode(TmdbMovieReleaseDatesContainer.self, from: data)
            return selectMovieAgeRating(from: decoded?.results, language: preferredLanguage)
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func tmdbBoolean(_ key: String, defaultValue: Bool = true) -> Bool {
        if let value = requestContext?.flags[key] { return value }
        guard let value = ProfileSettings.current.object(forKey: key) else {
            // All Android TV TMDB modules default to enabled. Keep that same
            // behavior for existing tvOS profiles that predate these keys.
            return defaultValue
        }
        return (value as? Bool) ?? defaultValue
    }

    private static func dedupe(_ items: [RelatedTitle]) -> [RelatedTitle] {
        var seen = Set<String>()
        var result: [RelatedTitle] = []
        for item in items {
            guard seen.insert(item.id).inserted else { continue }
            result.append(item)
        }
        return result
    }
}

// MARK: - DTOs

private struct TmdbFindResponse: Decodable {
    let movieResults: [TmdbIdOnly]?
    let tvResults: [TmdbIdOnly]?

    enum CodingKeys: String, CodingKey {
        case movieResults = "movie_results"
        case tvResults = "tv_results"
    }
}

private struct TmdbIdOnly: Decodable {
    let id: Int
}

private struct TmdbDetailsResponse: Decodable {
    let productionCompanies: [TmdbCompanyDTO]?
    let networks: [TmdbCompanyDTO]?
    let createdBy: [TmdbCreatorDTO]?

    enum CodingKeys: String, CodingKey {
        case productionCompanies = "production_companies"
        case networks
        case createdBy = "created_by"
    }
}

private struct TmdbTvShowDetailsResponse: Decodable {
    let seasons: [TmdbSeasonOverviewDTO]?
}

private struct TmdbSeasonOverviewDTO: Decodable {
    let id: Int?
    let seasonNumber: Int?
    let episodeCount: Int?
    let airDate: String?

    enum CodingKeys: String, CodingKey {
        case id
        case seasonNumber = "season_number"
        case episodeCount = "episode_count"
        case airDate = "air_date"
    }
}

private struct TmdbSeasonDetailsResponse: Decodable {
    let id: Int?
    let seasonNumber: Int?
    let posterPath: String?
    let episodes: [TmdbEpisodeDTO]?

    enum CodingKeys: String, CodingKey {
        case id
        case seasonNumber = "season_number"
        case posterPath = "poster_path"
        case episodes
    }
}

private struct TmdbEpisodeDTO: Decodable {
    let id: Int?
    let name: String?
    let overview: String?
    let airDate: String?
    let episodeNumber: Int?
    let seasonNumber: Int?
    let stillPath: String?
    let voteAverage: Double?
    let translations: TmdbEpisodeTranslationsContainer?

    enum CodingKeys: String, CodingKey {
        case id, name, overview, translations
        case airDate = "air_date"
        case episodeNumber = "episode_number"
        case seasonNumber = "season_number"
        case stillPath = "still_path"
        case voteAverage = "vote_average"
    }
}

private struct TmdbEpisodeTranslationsContainer: Decodable {
    let translations: [TmdbEpisodeTranslationItemDTO]?
}

private struct TmdbEpisodeTranslationItemDTO: Decodable {
    let iso6391: String?
    let iso31661: String?
    let data: TmdbEpisodeTranslationDataDTO?

    enum CodingKeys: String, CodingKey {
        case iso6391 = "iso_639_1"
        case iso31661 = "iso_3166_1"
        case data
    }
}

private struct TmdbEpisodeTranslationDataDTO: Decodable {
    let name: String?
    let overview: String?
}

private struct TmdbNetworkDetailsResponse: Decodable {
    let name: String?
    let headquarters: String?
    let originCountry: String?
    let logoPath: String?

    enum CodingKeys: String, CodingKey {
        case name, headquarters
        case originCountry = "origin_country"
        case logoPath = "logo_path"
    }
}

private struct TmdbNetworkHeader {
    let name: String
    let logoURL: String?
    let originCountry: String?
    let headquarters: String?
}

private struct TmdbCreditsResponse: Decodable {
    let cast: [TmdbCastDTO]?
    let crew: [TmdbCrewDTO]?
}

private struct TmdbCastDTO: Decodable {
    let id: Int?
    let name: String?
    let character: String?
    let profilePath: String?
    let order: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, character, order
        case profilePath = "profile_path"
    }
}

private struct TmdbCrewDTO: Decodable {
    let id: Int?
    let name: String?
    let job: String?
    let profilePath: String?

    enum CodingKeys: String, CodingKey {
        case id, name, job
        case profilePath = "profile_path"
    }
}

private struct TmdbCreatorDTO: Decodable {
    let id: Int?
    let name: String?
    let profilePath: String?

    enum CodingKeys: String, CodingKey {
        case id, name
        case profilePath = "profile_path"
    }
}

/// A bounded working set of reusable responses. Accesses keep recently used
/// entries warm; eviction only discards data that can be fetched again.
/// The limit counts responses, not bytes or an exact memory budget.
struct TmdbResponseCache<Value> {
    private let capacity: Int
    private var values: [String: Value] = [:]
    private var recency: [String] = []

    init(capacity: Int) {
        self.capacity = max(0, capacity)
    }

    var count: Int { values.count }

    mutating func value(for key: String) -> Value? {
        guard let value = values[key] else { return nil }
        recency.removeAll { $0 == key }
        recency.append(key)
        return value
    }

    mutating func insert(_ value: Value, for key: String) {
        guard capacity > 0 else { return }
        recency.removeAll { $0 == key }
        values[key] = value
        recency.append(key)
        if recency.count > capacity {
            values.removeValue(forKey: recency.removeFirst())
        }
    }

    mutating func removeAll() {
        values.removeAll()
        recency.removeAll()
    }
}

actor TmdbEpisodeRatingsStore {
    static let shared = TmdbEpisodeRatingsStore()

    private var cache: [String: Double] = [:] // Key: "\(tmdbId):\(season):\(episode)"

    func setRating(tmdbId: Int, season: Int, episode: Int, voteAverage: Double) {
        cache["\(tmdbId):\(season):\(episode)"] = voteAverage
    }

    func rating(tmdbId: Int, season: Int, episode: Int) -> Double? {
        cache["\(tmdbId):\(season):\(episode)"]
    }

    func clear() {
        cache.removeAll()
    }
}

private actor TmdbDetailsCache {
    private var values = TmdbResponseCache<TmdbDetailsResponse>(capacity: 256)
    private var inFlight: [String: Task<TmdbDetailsResponse?, Never>] = [:]

    func resolve(
        for key: String,
        fetcher: @Sendable @escaping () async -> TmdbDetailsResponse?
    ) async -> TmdbDetailsResponse? {
        if let cached = values.value(for: key) {
            return cached
        }
        if let existingTask = inFlight[key] {
            return await existingTask.value
        }
        let task = Task {
            await fetcher()
        }
        inFlight[key] = task
        let result = await task.value
        inFlight.removeValue(forKey: key)
        if let result {
            values.insert(result, for: key)
        }
        return result
    }

    func clear() {
        values.removeAll()
        inFlight.removeAll()
    }
}

private actor TmdbFindCache {
    private var values = TmdbResponseCache<(id: Int, mediaType: String)>(capacity: 1024)
    private var inFlight: [String: Task<(id: Int, mediaType: String)?, Never>] = [:]

    func value(for key: String) -> (id: Int, mediaType: String)? {
        values.value(for: key)
    }

    func insert(_ value: (id: Int, mediaType: String), for key: String) {
        values.insert(value, for: key)
    }

    func resolve(
        for key: String,
        fetcher: @Sendable @escaping () async -> (id: Int, mediaType: String)?
    ) async -> (id: Int, mediaType: String)? {
        if let cached = values.value(for: key) {
            return cached
        }
        if let existingTask = inFlight[key] {
            return await existingTask.value
        }
        let task = Task {
            await fetcher()
        }
        inFlight[key] = task
        let result = await task.value
        inFlight.removeValue(forKey: key)
        if let result {
            values.insert(result, for: key)
        }
        return result
    }

    func clear() {
        values.removeAll()
        inFlight.removeAll()
    }
}

private actor TmdbMovieCollectionCache {
    private var values = TmdbResponseCache<TmdbMovieCollection>(capacity: 128)
    private var generation: UInt64 = 0

    func snapshotGeneration() -> UInt64 {
        generation
    }

    func value(for key: String) -> TmdbMovieCollection? {
        values.value(for: key)
    }

    func insert(
        _ value: TmdbMovieCollection,
        for key: String,
        ifGeneration expectedGeneration: UInt64
    ) {
        guard generation == expectedGeneration else { return }
        values.insert(value, for: key)
    }

    func clear() {
        generation &+= 1
        values.removeAll()
    }
}

private actor TmdbLocalizedDetailsCache {
    private var values = TmdbResponseCache<TmdbLocalizedDetailsResponse>(capacity: 256)
    private var generation: UInt64 = 0

    func snapshotGeneration() -> UInt64 {
        generation
    }

    func value(for key: String) -> TmdbLocalizedDetailsResponse? {
        values.value(for: key)
    }

    func insert(
        _ value: TmdbLocalizedDetailsResponse,
        for key: String,
        ifGeneration expectedGeneration: UInt64
    ) {
        guard generation == expectedGeneration else { return }
        values.insert(value, for: key)
    }

    func clear() {
        generation &+= 1
        values.removeAll()
    }
}

private struct TmdbBelongsToCollectionDTO: Decodable {
    let id: Int
    let name: String?
    let posterPath: String?
    let backdropPath: String?

    enum CodingKeys: String, CodingKey {
        case id, name
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
    }
}

private struct TmdbMovieCollectionResponse: Decodable {
    let id: Int
    let name: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let parts: [TmdbListItem]?

    enum CodingKeys: String, CodingKey {
        case id, name, overview, parts
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
    }
}

private struct TmdbLocalizedDetailsResponse: Decodable {
    let title: String?
    let name: String?
    let originalTitle: String?
    let originalName: String?
    let originalLanguage: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let images: TmdbImageCollection?
    let translations: TmdbTranslationsContainer?
    let genres: [TmdbGenreDTO]?
    let contentRatings: TmdbTvContentRatingsContainer?
    let releaseDates: TmdbMovieReleaseDatesContainer?
    let belongsToCollection: TmdbBelongsToCollectionDTO?

    enum CodingKeys: String, CodingKey {
        case title, name, overview, genres, translations
        case originalTitle = "original_title"
        case originalName = "original_name"
        case originalLanguage = "original_language"
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case images
        case contentRatings = "content_ratings"
        case releaseDates = "release_dates"
        case belongsToCollection = "belongs_to_collection"
    }
}

private struct TmdbTvContentRatingsContainer: Decodable {
    let results: [TmdbTvContentRatingDTO]?
}

private struct TmdbTvContentRatingDTO: Decodable {
    let iso31661: String?
    let rating: String?

    enum CodingKeys: String, CodingKey {
        case iso31661 = "iso_3166_1"
        case rating
    }
}

private struct TmdbMovieReleaseDatesContainer: Decodable {
    let results: [TmdbMovieReleaseDateCountryDTO]?
}

private struct TmdbMovieReleaseDateCountryDTO: Decodable {
    let iso31661: String?
    let releaseDates: [TmdbMovieReleaseDateItemDTO]?

    enum CodingKeys: String, CodingKey {
        case iso31661 = "iso_3166_1"
        case releaseDates = "release_dates"
    }
}

private struct TmdbMovieReleaseDateItemDTO: Decodable {
    let certification: String?
    let type: Int?
    let releaseDate: String?

    enum CodingKeys: String, CodingKey {
        case certification, type
        case releaseDate = "release_date"
    }
}

private struct TmdbTranslationsContainer: Decodable {
    let translations: [TmdbTranslationItemDTO]?
}

private struct TmdbTranslationItemDTO: Decodable {
    let iso6391: String?
    let iso31661: String?
    let data: TmdbTranslationDataDTO?

    enum CodingKeys: String, CodingKey {
        case iso6391 = "iso_639_1"
        case iso31661 = "iso_3166_1"
        case data
    }
}

private struct TmdbTranslationDataDTO: Decodable {
    let title: String?
    let name: String?
    let overview: String?
}

private struct TmdbImageCollection: Decodable {
    let logos: [TmdbLogoDTO]?
}

private struct TmdbLogoDTO: Decodable {
    let filePath: String?
    let iso6391: String?

    enum CodingKeys: String, CodingKey {
        case filePath = "file_path"
        case iso6391 = "iso_639_1"
    }
}

private struct TmdbGenreDTO: Decodable {
    let name: String?
}

private struct TmdbCompanyDTO: Decodable {
    let id: Int?
    let name: String?
    let logoPath: String?

    enum CodingKeys: String, CodingKey {
        case id, name
        case logoPath = "logo_path"
    }
}

// MARK: - Surprise Me

extension TmdbDetailsService {
    /// TMDB's movie genre ids, with the English names Nuvio's catalogs use.
    static let surpriseMeMovieGenres: [Int: String] = [
        28: "Action", 12: "Adventure", 16: "Animation", 35: "Comedy", 80: "Crime",
        99: "Documentary", 18: "Drama", 10751: "Family", 14: "Fantasy", 36: "History",
        27: "Horror", 10402: "Music", 9648: "Mystery", 10749: "Romance", 878: "Sci-Fi",
        10770: "TV Movie", 53: "Thriller", 10752: "War", 37: "Western",
    ]

    static func surpriseMeGenreID(for name: String, series: Bool = false) -> Int? {
        let key = TasteProfile.normalized(name)
        // TMDB joins some genres for TV: "Action & Adventure", "Sci-Fi & Fantasy", "War & Politics".
        if series, let joined = ["adventure": 10759, "fantasy": 10765, "politics": 10768][key] { return joined }
        let genres = series ? surpriseMeTVGenres : surpriseMeMovieGenres
        return genres.first { TasteProfile.normalized($0.value) == key }?.key
    }

    /// Whether TMDB is turned on with a key in Settings > Integrations.
    static var isAvailableForSurpriseMe: Bool { isEnabled && apiKey != nil }

    /// Movies or series TMDB recommends to people who liked `meta`, of the same kind.
    static func surpriseMeRecommendations(for meta: NuvioMeta) async -> [NuvioMeta] {
        guard isEnabled, let apiKey, let resolved = await resolveTmdbId(for: meta) else { return [] }
        if resolved.mediaType == "tv" {
            return await surpriseMeTitles(
                path: "tv/\(resolved.id)/recommendations", query: [:], apiKey: apiKey, type: "series"
            )
        }
        return await surpriseMeMovies(path: "movie/\(resolved.id)/recommendations", query: [:], apiKey: apiKey)
    }

    /// The movie TMDB finds for a title the AI suggested, or nil when there is
    /// no match. With a year, the release year must be within one year of it.
    static func surpriseMeFindMovie(title: String, year: Int?) async -> NuvioMeta? {
        guard isEnabled, let apiKey else { return nil }
        var query = ["query": title, "include_adult": "false"]
        if let year { query["year"] = String(year) }
        var results = await surpriseMeMovies(path: "search/movie", query: query, apiKey: apiKey)
        if results.isEmpty, year != nil {
            // Release years differ between countries; try again without it.
            query["year"] = nil
            results = await surpriseMeMovies(path: "search/movie", query: query, apiKey: apiKey)
        }
        let wanted = title.lowercased().filter { $0.isLetter || $0.isNumber }
        return results.first { meta in
            let yearMatches = year == nil || meta.year.map { abs($0 - year!) <= 1 } == true
            let name = meta.name.lowercased().filter { $0.isLetter || $0.isNumber }
            return yearMatches && (name == wanted || results.count == 1)
        } ?? results.first { meta in
            year != nil && meta.year.map { abs($0 - year!) <= 1 } == true
        }
    }

    /// Well-rated movies (or series) in any of `genres`, most popular first.
    static func surpriseMeDiscover(genres: [String], page: Int = 1, series: Bool = false) async -> [NuvioMeta] {
        guard isEnabled, let apiKey else { return [] }
        let ids = Array(Set(genres.compactMap { surpriseMeGenreID(for: $0, series: series) })).sorted()
        guard !ids.isEmpty else { return [] }
        return await surpriseMeTitles(path: series ? "discover/tv" : "discover/movie", query: [
            "with_genres": ids.map(String.init).joined(separator: "|"),
            "sort_by": "popularity.desc",
            "vote_average.gte": "6.5",
            // Series get fewer votes than movies.
            "vote_count.gte": series ? "150" : "300",
            "page": String(max(1, page)),
        ], apiKey: apiKey, type: series ? "series" : "movie")
    }

    /// TMDB's TV genre ids, with the names Nuvio's catalogs use.
    static let surpriseMeTVGenres: [Int: String] = [
        10759: "Action", 16: "Animation", 35: "Comedy", 80: "Crime", 99: "Documentary",
        18: "Drama", 10751: "Family", 10762: "Kids", 9648: "Mystery", 10763: "News",
        10764: "Reality", 10765: "Sci-Fi", 10766: "Soap", 10767: "Talk", 10768: "War", 37: "Western",
    ]

    /// The series TMDB finds for a title the AI suggested, or nil when there is
    /// no match. With a year, the first air year must be within one year of it.
    static func surpriseMeFindSeries(title: String, year: Int?) async -> NuvioMeta? {
        guard isEnabled, let apiKey else { return nil }
        var query = ["query": title, "include_adult": "false"]
        if let year { query["first_air_date_year"] = String(year) }
        var results = await surpriseMeTitles(path: "search/tv", query: query, apiKey: apiKey, type: "series")
        if results.isEmpty, year != nil {
            query["first_air_date_year"] = nil
            results = await surpriseMeTitles(path: "search/tv", query: query, apiKey: apiKey, type: "series")
        }
        return bestMatch(in: results, title: title, year: year)
    }

    private static func bestMatch(in results: [NuvioMeta], title: String, year: Int?) -> NuvioMeta? {
        let wanted = title.lowercased().filter { $0.isLetter || $0.isNumber }
        func yearMatches(_ meta: NuvioMeta) -> Bool {
            guard let year else { return true }
            return meta.year.map { abs($0 - year) <= 1 } == true
        }
        return results.first { meta in
            let name = meta.name.lowercased().filter { $0.isLetter || $0.isNumber }
            return yearMatches(meta) && (name == wanted || results.count == 1)
        } ?? results.first { year != nil && yearMatches($0) }
    }

    private static func surpriseMeMovies(path: String, query: [String: String], apiKey: String) async -> [NuvioMeta] {
        await surpriseMeTitles(path: path, query: query, apiKey: apiKey, type: "movie")
    }

    private static func surpriseMeTitles(
        path: String,
        query: [String: String],
        apiKey: String,
        type: String
    ) async -> [NuvioMeta] {
        var components = URLComponents(url: apiBase.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: preferredLanguage),
        ] + query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url,
              let (data, response) = try? await data(for: url),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TmdbPagedResults.self, from: data) else { return [] }
        return decoded.results.compactMap { item in
            let name = (item.title ?? item.name)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard item.id > 0, !name.isEmpty else { return nil }
            return NuvioMeta(
                id: "tmdb:\(item.id)",
                name: name,
                description: item.overview?.trimmingCharacters(in: .whitespacesAndNewlines),
                posterUrl: imageURL(item.posterPath, size: "w500"),
                backgroundUrl: imageURL(item.backdropPath, size: "w1280"),
                tmdbId: item.id,
                type: type,
                year: (item.releaseDate ?? item.firstAirDate).flatMap { Int($0.prefix(4)) },
                genres: (item.genreIds ?? []).compactMap {
                    (type == "series" ? surpriseMeTVGenres : surpriseMeMovieGenres)[$0]
                },
                rating: item.voteAverage.flatMap { $0 > 0 ? $0 : nil }
            )
        }
    }
}

private struct TmdbPagedResults: Decodable {
    let results: [TmdbListItem]
}

private struct TmdbPersonCreditsResponse: Decodable {
    let cast: [TmdbListItem]
    let crew: [TmdbListItem]
}

private struct TmdbListItem: Decodable {
    let id: Int
    let title: String?
    let name: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let releaseDate: String?
    let firstAirDate: String?
    let voteAverage: Double?
    let mediaType: String?
    var genreIds: [Int]? = nil
    var job: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, name, overview, job
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case releaseDate = "release_date"
        case firstAirDate = "first_air_date"
        case voteAverage = "vote_average"
        case mediaType = "media_type"
        case genreIds = "genre_ids"
    }
}

private extension Array {
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}

/// MDBList rating enrichment ported from the Android TV client. Each provider
/// is requested independently so one unavailable rating source does not hide
/// the others.
enum MdbListDetailsService {
    static let providerIMDb = "imdb"
    static let providerTMDB = "tmdb"
    static let providerTomatoes = "tomatoes"
    static let providerMetacritic = "metacritic"
    static let providerTrakt = "trakt"
    static let providerLetterboxd = "letterboxd"
    static let providerAudience = "audience"
    static let providerMyAnimeList = "myanimelist"
    static let providerTVDB = "tvdb"

    static let providerPriorityOrder = [
        providerIMDb,
        providerTMDB,
        providerTomatoes,
        providerMetacritic,
        providerTrakt,
        providerLetterboxd,
        providerAudience,
        providerMyAnimeList,
        providerTVDB
    ]

    static func apiProvider(for provider: String) -> String {
        switch provider {
        case providerMyAnimeList:
            return "mal"
        default:
            return provider
        }
    }

    private static let providerSettings: [String: String] = [
        providerIMDb: SettingsKey.mdbListUseImdb,
        providerTMDB: SettingsKey.mdbListUseTmdb,
        providerTomatoes: SettingsKey.mdbListUseTomatoes,
        providerMetacritic: SettingsKey.mdbListUseMetacritic,
        providerTrakt: SettingsKey.mdbListUseTrakt,
        providerLetterboxd: SettingsKey.mdbListUseLetterboxd,
        providerAudience: SettingsKey.mdbListUseAudience,
        providerMyAnimeList: SettingsKey.mdbListUseMyAnimeList,
        providerTVDB: SettingsKey.mdbListUseTvdb
    ]

    /// The title response: every provider's rating in one list.
    private struct TitleResponse: Decodable {
        let ratings: [TitleRating]?
        let error: String?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            ratings = try? container.decodeIfPresent([TitleRating].self, forKey: .ratings)
            error = try? container.decodeIfPresent(String.self, forKey: .error)
        }

        private enum CodingKeys: String, CodingKey { case ratings, error }
    }

    private struct TitleRating: Decodable {
        let source: String?
        let value: Double?
        let score: Double?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            source = try? container.decodeIfPresent(String.self, forKey: .source)
            value = try? container.decodeIfPresent(Double.self, forKey: .value)
            score = try? container.decodeIfPresent(Double.self, forKey: .score)
        }

        private enum CodingKeys: String, CodingKey { case source, value, score }
    }

    /// Our provider for a source name in MDBList's title response.
    static func provider(forSource source: String) -> String? {
        switch source.lowercased() {
        case "imdb": return providerIMDb
        case "tmdb": return providerTMDB
        case "tomatoes": return providerTomatoes
        case "popcorn", "audience", "tomatoesaudience": return providerAudience
        case "metacritic": return providerMetacritic
        case "trakt": return providerTrakt
        case "letterboxd": return providerLetterboxd
        case "myanimelist", "mal": return providerMyAnimeList
        case "tvdb": return providerTVDB
        default: return nil
        }
    }

    /// The scale each provider's badge expects: IMDb and MAL out of 10,
    /// Letterboxd out of 5, the rest out of 100 (as NuvioTV on Android).
    static func maximumValue(for provider: String) -> Double {
        switch provider {
        case providerIMDb, providerMyAnimeList: return 10
        case providerLetterboxd: return 5
        default: return 100
        }
    }

    private struct BatchRequest: Encodable {
        let ids: [String]
    }

    private struct BatchItemIDs: Decodable {
        let imdb: String?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            imdb = try? container.decodeIfPresent(String.self, forKey: .imdb)
        }

        private enum CodingKeys: String, CodingKey { case imdb }
    }

    private struct BatchItemResponse: Decodable {
        let ratings: [TitleRating]?
        let error: String?
        let imdbIdSnake: String?
        let imdbIdFlat: String?
        let ids: BatchItemIDs?

        var resolvedImdbID: String? {
            for candidate in [imdbIdSnake, imdbIdFlat, ids?.imdb] {
                if let match = MdbListDetailsService.extractImdbID(fromRaw: candidate) {
                    return match
                }
            }
            return nil
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            ratings = try? container.decodeIfPresent([TitleRating].self, forKey: .ratings)
            error = try? container.decodeIfPresent(String.self, forKey: .error)
            imdbIdSnake = try? container.decodeIfPresent(String.self, forKey: .imdbIdSnake)
            imdbIdFlat = try? container.decodeIfPresent(String.self, forKey: .imdbIdFlat)
            ids = try? container.decodeIfPresent(BatchItemIDs.self, forKey: .ids)
        }

        private enum CodingKeys: String, CodingKey {
            case ratings, error, ids
            case imdbIdSnake = "imdb_id"
            case imdbIdFlat = "imdbid"
        }
    }

    /// What one title request came back with.
    enum TitleResult: Equatable, Sendable {
        /// Every rating MDBList has for the title, by provider.
        case ratings([String: Double])
        /// MDBList doesn't know the title.
        case notFound
        /// The API key's daily request limit is used up.
        case limitReached
        /// A network or server error: try again later.
        case failed
    }

    /// What a batch POST request (`/{provider}/{mediaType}/`) came back with.
    enum BatchResult: Equatable, Sendable {
        /// Ratings keyed by canonical `tt...` IMDb ID.
        case items([String: [String: Double]])
        /// The API key's daily request limit is used up.
        case limitReached
        /// A network or server error: try again later.
        case failed
    }

    private static func mappedRatings(from rawRatings: [TitleRating]) -> [String: Double] {
        var values: [String: Double] = [:]
        for rating in rawRatings {
            guard let source = rating.source, let mapped = Self.provider(forSource: source),
                  values[mapped] == nil else { continue }
            var candidate = rating.value
            if mapped == providerLetterboxd, let score = rating.score { candidate = score / 20 }
            guard let value = candidate, value.isFinite, value > 0,
                  value <= maximumValue(for: mapped) else { continue }
            values[mapped] = value
        }
        return values
    }

    private static func bodyIndicatesRateLimit(status: Int, data: Data, errorMessage: String?) -> Bool {
        if status == 429 || errorMessage?.lowercased().contains("limit") == true {
            return true
        }
        guard status != 200 else { return false }
        let body = String(data: data.prefix(512), encoding: .utf8)?.lowercased() ?? ""
        return body.contains("limit")
    }

    /// Reads a title response. Unknown sources, missing values and values
    /// off their provider's scale are left out; zero means "no rating".
    static func titleResult(status: Int, data: Data) -> TitleResult {
        let response = try? JSONDecoder().decode(TitleResponse.self, from: data)
        let error = response?.error?.lowercased()
        if bodyIndicatesRateLimit(status: status, data: data, errorMessage: error) {
            return .limitReached
        }
        guard status == 200 else {
            return status == 404 ? .notFound : .failed
        }
        guard let response else { return .failed }
        if let error { return error.contains("not found") ? .notFound : .failed }
        return .ratings(mappedRatings(from: response.ratings ?? []))
    }

    /// Reads a batch POST response (`POST /imdb/{mediaType}/?apikey=...`).
    static func batchResult(status: Int, data: Data) -> BatchResult {
        if status == 429 { return .limitReached }
        if status != 200 {
            let error = (try? JSONDecoder().decode(TitleResponse.self, from: data))?.error
            return bodyIndicatesRateLimit(status: status, data: data, errorMessage: error) ? .limitReached : .failed
        }
        guard let decodedItems = try? JSONDecoder().decode([BatchItemResponse].self, from: data) else {
            let error = (try? JSONDecoder().decode(TitleResponse.self, from: data))?.error
            if error?.lowercased().contains("limit") == true { return .limitReached }
            return .failed
        }
        var mapped: [String: [String: Double]] = [:]
        mapped.reserveCapacity(decodedItems.count)
        for item in decodedItems {
            if let error = item.error?.lowercased() {
                if error.contains("limit") { return .limitReached }
                if error.contains("not found") { continue }
                return .failed
            }
            guard let imdbID = item.resolvedImdbID else { continue }
            mapped[imdbID] = mappedRatings(from: item.ratings ?? [])
        }
        return .items(mapped)
    }

    /// One request for every rating of a title (the per-provider endpoint
    /// cost up to nine requests per title against the daily limit).
    /// An empty `apiKey` asks with the connected MDBList account instead, as
    /// the desktop app does: a key overrides the account when both exist.
    static func requestTitleRatings(imdbID: String, mediaType: String, apiKey: String) async -> TitleResult {
        guard !apiKey.isEmpty else {
            let service = MdbListAuthService(profileScope: MdbListRuntimeSession.profileScope())
            guard service.hasOAuthAuthorization(),
                  let response = try? await service.authorizedRequest(
                    path: "/imdb/\(mediaType)/\(imdbID)",
                    method: .get
                  ) else {
                return .failed
            }
            return titleResult(status: response.statusCode, data: response.data)
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.mdblist.com"
        components.path = "/imdb/\(mediaType)/\(imdbID)"
        components.queryItems = [URLQueryItem(name: "apikey", value: apiKey)]
        guard let url = components.url else { return .failed }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return titleResult(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failed
        }
    }

    /// Batch POST request (`POST /imdb/{mediaType}/`) fetching up to 200 titles
    /// in a single HTTP request (matching Android TV's MdbListRatingsClient).
    static func requestBatchRatings(imdbIDs: [String], mediaType: String, apiKey: String) async -> BatchResult {
        guard !imdbIDs.isEmpty else { return .items([:]) }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.mdblist.com"
        components.path = "/imdb/\(mediaType)/"
        components.queryItems = [URLQueryItem(name: "apikey", value: apiKey)]
        guard let url = components.url,
              let body = try? JSONEncoder().encode(BatchRequest(ids: imdbIDs)) else { return .failed }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return batchResult(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failed
        }
    }

    /// Prefetches MDBList ratings for multiple catalog items via batch POST requests
    /// without calling per-title Stremio rating add-ons.
    static func prefetchBatchRatings(for metas: [NuvioMeta], defaults: UserDefaults = ProfileSettings.current) async {
        guard defaults.bool(forKey: SettingsKey.mdbListEnabled),
              let apiKey = ProviderCredentialStore.string(forKey: SettingsKey.mdbListApiKey, in: defaults)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !apiKey.isEmpty else {
            return
        }
        let hasEnabledProvider = providerPriorityOrder.contains { provider in
            guard let key = providerSettings[provider] else { return false }
            return defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
        }
        guard hasEnabledProvider else { return }

        var seen = Set<String>()
        var targets: [(imdbID: String, mediaType: String)] = []
        targets.reserveCapacity(metas.count)
        for meta in metas {
            guard let imdbID = extractImdbID(from: meta) else { continue }
            let mediaType = meta.isSeries ? "show" : "movie"
            let dedupeKey = "\(mediaType):\(imdbID)"
            if seen.insert(dedupeKey).inserted {
                targets.append((imdbID, mediaType))
            }
        }
        guard !targets.isEmpty else { return }
        await MdbListRatingsStore.shared.prefetchBatch(titles: targets, apiKey: apiKey)
    }

    /// MDBList's ratings; with MyAnimeList on, the MAL score straight from MAL instead of
    /// MDBList's copy (MDBList's stays when MAL has none to give).
    static func fetchRatings(for meta: NuvioMeta) async -> [NuvioExternalRating] {
        let defaults = ProfileSettings.current
        let malKey = providerSettings[providerMyAnimeList] ?? ""
        let showsMAL = defaults.object(forKey: malKey) == nil || defaults.bool(forKey: malKey)
        async let ownMAL = ownMALScore(for: meta, shows: showsMAL)
        var ratings = await mdbListRatings(for: meta)
        guard let mal = await ownMAL else { return ratings }
        ratings.removeAll { $0.source == providerMyAnimeList }
        ratings.append(mal)
        return ratings.sorted {
            (providerPriorityOrder.firstIndex(of: $0.source) ?? Int.max) < (providerPriorityOrder.firstIndex(of: $1.source) ?? Int.max)
        }
    }

    private static func ownMALScore(for meta: NuvioMeta, shows: Bool) async -> NuvioExternalRating? {
        guard shows else { return nil }
        return await MALCatalogs.seriesScore(for: meta)
    }

    private static func mdbListRatings(for meta: NuvioMeta) async -> [NuvioExternalRating] {
        let defaults = ProfileSettings.current
        let apiKey = ProviderCredentialStore.string(forKey: SettingsKey.mdbListApiKey, in: defaults)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard defaults.bool(forKey: SettingsKey.mdbListEnabled),
              !apiKey.isEmpty || MdbListRuntimeSession.isAuthenticated(in: defaults) else {
            return []
        }

        let providers = providerPriorityOrder.filter { provider in
            guard let key = providerSettings[provider] else { return false }
            return defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
        }
        guard !providers.isEmpty, let imdbID = extractImdbID(from: meta) else {
            return []
        }

        let mediaType = meta.isSeries ? "show" : "movie"
        // Rating badges are optional enrichment: a failed request leaves the
        // rest of the page usable and simply shows fewer badges.
        guard let all = await MdbListRatingsStore.shared.ratings(imdbID: imdbID, mediaType: mediaType, apiKey: apiKey) else {
            return []
        }
        return providerPriorityOrder.compactMap { provider in
            guard providers.contains(provider), let value = all[provider] else { return nil }
            return NuvioExternalRating(source: provider, value: value)
        }
    }

    /// `fetchRatings(for:)`, or nothing without a title to ask about.
    static func fetchRatings(forOptional meta: NuvioMeta?) async -> [NuvioExternalRating] {
        guard let meta else { return [] }
        return await fetchRatings(for: meta)
    }

    private static func extractImdbID(fromRaw candidate: String?) -> String? {
        guard let candidate,
              let range = candidate.range(of: #"tt\d+"#, options: .regularExpression) else { return nil }
        return String(candidate[range])
    }

    private static func extractImdbID(from meta: NuvioMeta) -> String? {
        for candidate in [meta.imdbId, meta.id] {
            if let match = extractImdbID(fromRaw: candidate) {
                return match
            }
        }
        return nil
    }
}

private let mdbListLog = Logger(subsystem: "com.pyksel.nuviotvos", category: "mdblist")

/// MDBList ratings by title, shared by the hero and Details:
/// - coalesces nearby lookups into one batch POST request (`POST /imdb/{mediaType}/`)
///   for up to 200 titles at a time, falling back to a single GET for 1 title;
/// - kept on disk for a day (a title MDBList doesn't know for six hours),
///   so browsing the same rows again costs nothing;
/// - one request at a time per title;
/// - after the API reports its daily limit, no requests for an hour; older
///   ratings still on disk are shown meanwhile.
actor MdbListRatingsStore {
    static let shared = MdbListRatingsStore()

    static let lifetime: TimeInterval = 24 * 60 * 60
    static let notFoundLifetime: TimeInterval = 6 * 60 * 60
    static let limitPause: TimeInterval = 60 * 60
    static let maxEntries = 4_000
    static let maxBatchSize = 200
    static let batchWindowNanoseconds: UInt64 = 50_000_000

    struct Entry: Codable, Equatable, Sendable {
        let storedAt: Date
        let ratings: [String: Double]
    }

    private struct BatchGroupKey: Hashable, Sendable {
        let mediaType: String
        let apiKey: String
    }

    private let fileURL: URL?
    private let batchWindowNanoseconds: UInt64
    private let customSingleRequest: (@Sendable (String, String, String) async -> MdbListDetailsService.TitleResult)?
    private let customBatchRequest: (@Sendable ([String], String, String) async -> MdbListDetailsService.BatchResult)?
    private var entries: [String: Entry]?
    private var inflight: [String: Task<MdbListDetailsService.TitleResult, Never>] = [:]
    private var pendingCoalesceIDs: [BatchGroupKey: [String]] = [:]
    private var pendingCoalesceTasks: [BatchGroupKey: Task<[String: MdbListDetailsService.TitleResult], Never>] = [:]
    private var pausedUntil: Date?
    private var saveTask: Task<Void, Never>?

    init(
        fileURL: URL? = MdbListRatingsStore.defaultFileURL,
        batchWindowNanoseconds: UInt64 = MdbListRatingsStore.batchWindowNanoseconds,
        singleRequest: (@Sendable (String, String, String) async -> MdbListDetailsService.TitleResult)? = nil,
        batchRequest: (@Sendable ([String], String, String) async -> MdbListDetailsService.BatchResult)? = nil
    ) {
        self.fileURL = fileURL
        self.batchWindowNanoseconds = batchWindowNanoseconds
        self.customSingleRequest = singleRequest
        self.customBatchRequest = batchRequest
    }

    static var defaultFileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("mdblist-ratings-v1.json")
    }

    /// Whether a stored entry is still fresh enough to skip the request.
    static func isFresh(_ entry: Entry, now: Date) -> Bool {
        let age = now.timeIntervalSince(entry.storedAt)
        return age >= 0 && age < (entry.ratings.isEmpty ? notFoundLifetime : lifetime)
    }

    /// Every rating MDBList has for the title, by provider, or nil when they
    /// can't be had right now.
    func ratings(imdbID: String, mediaType: String, apiKey: String,
                 request: (@Sendable () async -> MdbListDetailsService.TitleResult)? = nil) async -> [String: Double]? {
        let cacheKey = "\(mediaType):\(imdbID)"
        let inflightKey = "\(cacheKey):\(apiKey)"
        loadIfNeeded()
        let now = Date()
        let stored = entries?[cacheKey]
        if let stored, Self.isFresh(stored, now: now) { return stored.ratings }
        if let pausedUntil, pausedUntil > now { return stored?.ratings }

        let task: Task<MdbListDetailsService.TitleResult, Never>
        if let running = inflight[inflightKey] {
            task = running
        } else if let request {
            task = Task { await request() }
            inflight[inflightKey] = task
        } else {
            task = enqueueCoalescedTask(imdbID: imdbID, mediaType: mediaType, apiKey: apiKey, inflightKey: inflightKey)
        }
        let result = await task.value
        if inflight[inflightKey] == task { inflight[inflightKey] = nil }
        return applyTitleResult(result, for: cacheKey, fallbackStored: stored?.ratings)
    }

    /// Batch-prefetches uncached MDBList titles grouped by media type (up to 200
    /// IDs per HTTP POST) and shares in-flight tasks with `ratings(...)`.
    func prefetchBatch(
        titles: [(imdbID: String, mediaType: String)],
        apiKey: String
    ) async {
        loadIfNeeded()
        let now = Date()
        guard pausedUntil.map({ $0 <= now }) ?? true else { return }

        var byMediaType: [String: [String]] = [:]
        var seenKeys = Set<String>()
        for (imdbID, mediaType) in titles {
            let cacheKey = "\(mediaType):\(imdbID)"
            let inflightKey = "\(cacheKey):\(apiKey)"
            guard seenKeys.insert(cacheKey).inserted else { continue }
            if let stored = entries?[cacheKey], Self.isFresh(stored, now: now) { continue }
            if inflight[inflightKey] != nil { continue }
            let groupKey = BatchGroupKey(mediaType: mediaType, apiKey: apiKey)
            if pendingCoalesceIDs[groupKey]?.contains(imdbID) == true { continue }
            byMediaType[mediaType, default: []].append(imdbID)
        }
        guard !byMediaType.isEmpty else { return }

        let singleFetcher = resolvedSingleRequest
        let batchFetcher = resolvedBatchRequest

        for mediaType in byMediaType.keys.sorted() {
            guard let ids = byMediaType[mediaType], !ids.isEmpty else { continue }
            for start in stride(from: 0, to: ids.count, by: Self.maxBatchSize) {
                guard !Task.isCancelled else { return }
                if let pausedUntil, pausedUntil > Date() { return }
                let end = min(ids.count, start + Self.maxBatchSize)
                let chunk = Array(ids[start..<end])
                let chunkTask = Task<[String: MdbListDetailsService.TitleResult], Never> {
                    await Self.executeGroupRequest(
                        ids: chunk,
                        mediaType: mediaType,
                        apiKey: apiKey,
                        singleRequest: singleFetcher,
                        batchRequest: batchFetcher
                    )
                }
                var registeredTasks: [(imdbID: String, cacheKey: String, inflightKey: String, task: Task<MdbListDetailsService.TitleResult, Never>)] = []
                registeredTasks.reserveCapacity(chunk.count)
                for imdbID in chunk {
                    let cacheKey = "\(mediaType):\(imdbID)"
                    let inflightKey = "\(cacheKey):\(apiKey)"
                    let perKeyTask = Task<MdbListDetailsService.TitleResult, Never> {
                        let map = await chunkTask.value
                        return map[imdbID] ?? .failed
                    }
                    inflight[inflightKey] = perKeyTask
                    registeredTasks.append((imdbID, cacheKey, inflightKey, perKeyTask))
                }
                let results = await chunkTask.value
                for (imdbID, cacheKey, inflightKey, perKeyTask) in registeredTasks {
                    if inflight[inflightKey] == perKeyTask { inflight[inflightKey] = nil }
                    _ = applyTitleResult(
                        results[imdbID] ?? .failed,
                        for: cacheKey,
                        fallbackStored: entries?[cacheKey]?.ratings
                    )
                }
            }
        }
    }

    private func enqueueCoalescedTask(
        imdbID: String,
        mediaType: String,
        apiKey: String,
        inflightKey: String
    ) -> Task<MdbListDetailsService.TitleResult, Never> {
        let groupKey = BatchGroupKey(mediaType: mediaType, apiKey: apiKey)
        var ids = pendingCoalesceIDs[groupKey] ?? []
        if !ids.contains(imdbID) {
            ids.append(imdbID)
            pendingCoalesceIDs[groupKey] = ids
        }

        let groupTask: Task<[String: MdbListDetailsService.TitleResult], Never>
        if let existing = pendingCoalesceTasks[groupKey] {
            groupTask = existing
        } else {
            let delayNanoseconds = batchWindowNanoseconds
            let task = Task<[String: MdbListDetailsService.TitleResult], Never> { [self] in
                if delayNanoseconds > 0 {
                    try? await Task.sleep(nanoseconds: delayNanoseconds)
                } else {
                    await Task.yield()
                }
                return await self.flushCoalesceGroup(groupKey)
            }
            pendingCoalesceTasks[groupKey] = task
            groupTask = task
        }

        let perKeyTask = Task<MdbListDetailsService.TitleResult, Never> {
            let map = await groupTask.value
            return map[imdbID] ?? .failed
        }
        inflight[inflightKey] = perKeyTask
        return perKeyTask
    }

    private var resolvedSingleRequest: @Sendable (String, String, String) async -> MdbListDetailsService.TitleResult {
        customSingleRequest ?? { imdbID, mediaType, apiKey in
            await MdbListDetailsService.requestTitleRatings(imdbID: imdbID, mediaType: mediaType, apiKey: apiKey)
        }
    }

    private var resolvedBatchRequest: @Sendable ([String], String, String) async -> MdbListDetailsService.BatchResult {
        customBatchRequest ?? { imdbIDs, mediaType, apiKey in
            await MdbListDetailsService.requestBatchRatings(imdbIDs: imdbIDs, mediaType: mediaType, apiKey: apiKey)
        }
    }

    private func flushCoalesceGroup(_ groupKey: BatchGroupKey) async -> [String: MdbListDetailsService.TitleResult] {
        let ids = pendingCoalesceIDs.removeValue(forKey: groupKey) ?? []
        pendingCoalesceTasks[groupKey] = nil
        guard !ids.isEmpty else { return [:] }
        return await Self.executeGroupRequest(
            ids: ids,
            mediaType: groupKey.mediaType,
            apiKey: groupKey.apiKey,
            singleRequest: resolvedSingleRequest,
            batchRequest: resolvedBatchRequest
        )
    }

    private nonisolated static func executeGroupRequest(
        ids: [String],
        mediaType: String,
        apiKey: String,
        singleRequest: @Sendable (String, String, String) async -> MdbListDetailsService.TitleResult,
        batchRequest: @Sendable ([String], String, String) async -> MdbListDetailsService.BatchResult
    ) async -> [String: MdbListDetailsService.TitleResult] {
        guard !ids.isEmpty else { return [:] }
        if ids.count == 1 {
            let id = ids[0]
            return [id: await singleRequest(id, mediaType, apiKey)]
        }
        var combined: [String: MdbListDetailsService.TitleResult] = [:]
        combined.reserveCapacity(ids.count)
        for start in stride(from: 0, to: ids.count, by: maxBatchSize) {
            let end = min(ids.count, start + maxBatchSize)
            let chunk = Array(ids[start..<end])
            let result = await batchRequest(chunk, mediaType, apiKey)
            switch result {
            case .items(let map):
                for id in chunk {
                    combined[id] = map[id].map { .ratings($0) } ?? .notFound
                }
            case .limitReached:
                for id in chunk { combined[id] = .limitReached }
            case .failed:
                for id in chunk { combined[id] = .failed }
            }
        }
        return combined
    }

    private func applyTitleResult(
        _ result: MdbListDetailsService.TitleResult,
        for key: String,
        fallbackStored: [String: Double]?
    ) -> [String: Double]? {
        switch result {
        case .ratings(let ratings):
            store(Entry(storedAt: Date(), ratings: ratings), for: key)
            return ratings
        case .notFound:
            store(Entry(storedAt: Date(), ratings: [:]), for: key)
            return [:]
        case .limitReached:
            if pausedUntil.map({ $0 <= Date() }) ?? true {
                mdbListLog.notice("MDBList daily request limit reached; ratings paused for an hour")
            }
            pausedUntil = Date().addingTimeInterval(Self.limitPause)
            return fallbackStored
        case .failed:
            return fallbackStored
        }
    }

    /// Stored ratings, for tests.
    func entry(for imdbID: String, mediaType: String) -> Entry? {
        loadIfNeeded()
        return entries?["\(mediaType):\(imdbID)"]
    }

    // MARK: - Disk

    private func loadIfNeeded() {
        guard entries == nil else { return }
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            entries = [:]
            return
        }
        let now = Date()
        entries = decoded.filter { now.timeIntervalSince($0.value.storedAt) < Self.lifetime }
    }

    private func store(_ entry: Entry, for key: String) {
        loadIfNeeded()
        entries?[key] = entry
        if let count = entries?.count, count > Self.maxEntries, let current = entries {
            let keep = current.sorted { $0.value.storedAt > $1.value.storedAt }.prefix(Self.maxEntries)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        scheduleSave()
    }

    private func scheduleSave() {
        guard fileURL != nil, saveTask == nil else { return }
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self.save()
        }
    }

    /// Writes pending changes now instead of two seconds later.
    func flushToDisk() {
        saveTask?.cancel()
        save()
    }

    private func save() {
        saveTask = nil
        guard let fileURL, let entries, let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

private struct TmdbVideosResponse: Decodable {
    let results: [TmdbVideoResult]
}

private struct TmdbVideoResult: Decodable {
    let key: String?
    let site: String?
    let type: String?
    let official: Bool?
    let publishedAt: String?

    enum CodingKeys: String, CodingKey {
        case key, site, type, official
        case publishedAt = "published_at"
    }

    var rank: Int {
        var value = 0
        if type?.caseInsensitiveCompare("Trailer") == .orderedSame { value += 100 }
        if official == true { value += 50 }
        if type?.caseInsensitiveCompare("Teaser") == .orderedSame { value += 25 }
        return value
    }
}

private struct TmdbPersonSearchResponse: Decodable {
    let results: [TmdbPersonSearchItem]
}

private struct TmdbPersonSearchItem: Decodable {
    let id: Int
    let name: String?
    let profilePath: String?
    let knownForDepartment: String?
    let popularity: Double?
    let adult: Bool?

    enum CodingKeys: String, CodingKey {
        case id, name, popularity, adult
        case profilePath = "profile_path"
        case knownForDepartment = "known_for_department"
    }
}

