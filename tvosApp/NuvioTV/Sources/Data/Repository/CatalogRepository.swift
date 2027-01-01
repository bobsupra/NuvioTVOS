//
//  CatalogRepository.swift
//  NuvioTV
//
//  Repository protocol for catalog operations
//

import Foundation
import OSLog

enum HomeCatalogViewportUpdate: @unchecked Sendable {
    case catalogs([NuvioCatalog])
    case addonRows([TVHomeSection])
}

enum CatalogSearchReason: Equatable {
    case noActiveAddons
    case noSearchCatalogs
    case noResults
    case requestFailed

    var icon: String {
        switch self {
        case .noActiveAddons: return "square.stack.3d.up"
        case .noSearchCatalogs: return "text.magnifyingglass"
        case .noResults: return "magnifyingglass"
        case .requestFailed: return "wifi.exclamationmark"
        }
    }

    var title: String {
        switch self {
        case .noActiveAddons:
            return L10n.string("tvos_search_no_active_addons_title", fallback: "No active add-ons")
        case .noSearchCatalogs:
            return L10n.string(
                "tvos_search_no_search_catalogs_title",
                fallback: "No searchable catalogs in active add-ons"
            )
        case .noResults:
            return L10n.string("search_no_results_title", fallback: "No Results")
        case .requestFailed:
            return L10n.string(
                "search_error_network",
                fallback: "Couldn’t complete search. Check your connection and try again."
            )
        }
    }

    func subtitle(for query: String) -> String? {
        switch self {
        case .noActiveAddons:
            return L10n.string(
                "tvos_search_no_active_addons_subtitle",
                fallback: "Install or enable an add-on, or turn on Cinemeta, to search."
            )
        case .noSearchCatalogs:
            return L10n.string(
                "tvos_search_no_catalogs_subtitle",
                fallback: "Enable an add-on that provides a search catalog."
            )
        case .noResults:
            return L10n.format(
                "tvos_search_no_results_for",
                fallback: "No results for “%@”",
                query
            )
        case .requestFailed:
            return nil
        }
    }
}

struct CatalogSearchOutcome {
    let results: [NuvioMeta]
    let isComplete: Bool
    let reason: CatalogSearchReason?

    init(results: [NuvioMeta], isComplete: Bool, reason: CatalogSearchReason? = nil) {
        self.results = results
        self.isComplete = isComplete
        if let reason {
            self.reason = reason
        } else if results.isEmpty {
            self.reason = isComplete ? .noResults : .requestFailed
        } else {
            self.reason = nil
        }
    }
}

struct CatalogSearchProgress: @unchecked Sendable {
    let results: [NuvioMeta]
    let isFinal: Bool
    let isComplete: Bool
    let reason: CatalogSearchReason?

    init(
        results: [NuvioMeta],
        isFinal: Bool,
        isComplete: Bool,
        reason: CatalogSearchReason? = nil
    ) {
        self.results = results
        self.isFinal = isFinal
        self.isComplete = isComplete
        if let reason {
            self.reason = reason
        } else if isFinal && results.isEmpty {
            self.reason = isComplete ? .noResults : .requestFailed
        } else {
            self.reason = nil
        }
    }
}

private let catalogSearchLogger = Logger(subsystem: "com.pyksel.nuviotvos", category: "search")

private func logCatalogSearchOutcome(
    configuredManifests: Int,
    decodedManifests: Int,
    missingManifests: Int,
    advertisedCatalogs: Int,
    searchCapableCatalogs: Int,
    selectedTargets: Int,
    failedTargets: Int,
    totalResults: Int,
    isComplete: Bool
) {
    catalogSearchLogger.notice(
        "search configured_manifests=\(configuredManifests, privacy: .public) decoded_manifests=\(decodedManifests, privacy: .public) missing_manifests=\(missingManifests, privacy: .public) advertised_catalogs=\(advertisedCatalogs, privacy: .public) search_capable_catalogs=\(searchCapableCatalogs, privacy: .public) selected_targets=\(selectedTargets, privacy: .public) failed_targets=\(failedTargets, privacy: .public) total_results=\(totalResults, privacy: .public) complete=\(isComplete, privacy: .public)"
    )
}

/// Repository protocol for catalog operations
protocol CatalogRepository {
    /// Get catalogs for home screen
    func getHomeCatalogs() async throws -> [NuvioCatalog]

    /// Progressive Home variant: yields the accumulated catalog list whenever
    /// another provider row becomes available. Repositories that only support
    /// batch loading fall back to one yield from `getHomeCatalogs()`.
    func homeCatalogsProgressively() -> AsyncThrowingStream<[NuvioCatalog], Error>

    /// True when the latest Home request returned usable rows but one or more
    /// expected sources failed. Home uses this to replace a partial cache once.
    var homeCatalogLoadWasPartial: Bool { get }

    /// Stable description of what failed in the latest Home request, or nil
    /// when everything loaded. An unchanged signature across two attempts means
    /// the failure is permanent — a dead add-on URL, or a catalog its host
    /// always rejects — so retrying re-fetches every row to recover nothing.
    var homeCatalogFailureSignature: String? { get }

    /// Signature of the add-on and catalog settings the next Home request would
    /// read. Unchanged between loads means a reload rebuilds the same tree.
    var homeCatalogInputSignature: String { get }

    /// Get metadata for a specific content item. `type` ("movie"/"series") is
    /// carried from the catalog item so the correct meta endpoint is queried —
    /// series ids have no reliable marker to guess from.
    func getMetadata(id: String, type: String) async throws -> NuvioMeta

    /// Fetch current metadata without using an in-memory result from an earlier
    /// Home load. Up-next entries need this because episode guides can gain a
    /// title, overview, and still after the series record was first cached.
    func refreshMetadata(id: String, type: String) async throws -> NuvioMeta

    /// Get available streams for content
    func getStreams(id: String, type: String) async throws -> [NuvioStream]

    /// Fetch subtitle add-ons independently from streams. The player uses this
    /// after it opens so resume playback and early stream picks can keep filling
    /// an already-visible subtitle panel as slower providers finish.
    func subtitlesProgressively(id: String, type: String) -> AsyncStream<[NuvioSubtitle]>
    func subtitlesProgressively(
        id: String,
        type: String,
        videoHash: String?,
        videoSize: Int64?,
        filename: String?
    ) -> AsyncStream<[NuvioSubtitle]>

    /// Progressive variant of `getStreams`: yields the accumulated stream list
    /// each time another add-on returns, so the picker can show the first
    /// add-on's results immediately and keep filling in the rest as they land
    /// (mirrors how Stremio/Fusion surface streams). The default falls back to
    /// a single `getStreams` batch for repositories that don't override it.
    func streamsProgressively(id: String, type: String) -> AsyncStream<[NuvioStream]>

    /// Search for content
    func search(query: String) async throws -> [NuvioMeta]

    /// Search while preserving whether every configured source completed.
    func searchWithOutcome(query: String) async throws -> CatalogSearchOutcome

    /// Progressive search: yields merged results as individual sources respond,
    /// followed by a final progress event once all sources settle.
    func searchProgressively(query: String) -> AsyncThrowingStream<CatalogSearchProgress, Error>

    /// Browse catalog with pagination and filters
    func browseCatalog(
        contentType: String,
        catalogId: String,
        page: Int,
        genre: String?,
        year: Int?,
        sort: String?
    ) async throws -> CatalogPage

    /// Browse catalog using a Stremio skip offset.
    func browseCatalog(
        contentType: String,
        catalogId: String,
        skip: Int,
        genre: String?
    ) async throws -> CatalogPage

    /// Browse a Home catalog from its original add-on. A nil add-on id uses
    /// the built-in Cinemeta base URL.
    func browseCatalog(
        addonId: String?,
        contentType: String,
        catalogId: String,
        skip: Int,
        genre: String?
    ) async throws -> CatalogPage

    /// Browse a later page of a Home catalog from the add-on install its
    /// first page came from (`manifestURL`), when it's known.
    func browseCatalog(
        addonId: String?,
        manifestURL: String?,
        contentType: String,
        catalogId: String,
        skip: Int,
        genre: String?
    ) async throws -> CatalogPage

    /// Best-effort in-memory lookup of the host used to rate-limit/serialize
    /// requests for an add-on catalog without triggering network fetches.
    func cachedRateLimitHost(
        forAddonId addonId: String?,
        contentType: String?,
        catalogId: String?
    ) async -> String?

    /// Get available genres for content type
    func getGenres(contentType: String) async throws -> [String]

    /// Builds the list of discover catalog options from configured add-ons
    /// and built-in Cinemeta, mirroring Android's `buildDiscoverSources`.
    func getDiscoverSources() async -> [DiscoverCatalogOption]

    /// Browse a Discover catalog option with pagination and genre filter.
    func browseDiscover(
        option: DiscoverCatalogOption,
        page: Int,
        genre: String?
    ) async throws -> CatalogPage

    /// Same, starting after the `skip` items already received: an add-on
    /// chooses its own page size, so `page` alone does not say where a page starts.
    func browseDiscover(
        option: DiscoverCatalogOption,
        page: Int,
        skip: Int,
        genre: String?
    ) async throws -> CatalogPage

    /// Resolve a synced collection folder's add-on catalog sources into items.
    /// Unresolvable sources (unknown add-on ids, TMDB/Trakt) are skipped.
    func getCollectionFolderItems(sources: [NuvioCollectionCatalogSource], limit: Int) async -> [NuvioMeta]

    /// Cache lightweight catalog metadata in memory so details can render immediately.
    func cacheCatalogMetadata(_ meta: NuvioMeta)

    /// Returns previously cached metadata for the given content id, if present.
    func cachedMetadata(for id: String) -> NuvioMeta?
}

extension CatalogRepository {
    func cacheCatalogMetadata(_ meta: NuvioMeta) {}
    func cachedRateLimitHost(
        forAddonId addonId: String?,
        contentType: String?,
        catalogId: String?
    ) async -> String? {
        nil
    }
    func cachedMetadata(for id: String) -> NuvioMeta? {
        (self as? CinemetaCatalogRepository)?.cachedMetadata(for: id)
    }
    var homeCatalogLoadWasPartial: Bool { false }

    var homeCatalogFailureSignature: String? { nil }

    var homeCatalogInputSignature: String { "" }

    func searchWithOutcome(query: String) async throws -> CatalogSearchOutcome {
        CatalogSearchOutcome(results: try await search(query: query), isComplete: true)
    }

    func searchProgressively(query: String) -> AsyncThrowingStream<CatalogSearchProgress, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let outcome = try await self.searchWithOutcome(query: query)
                    guard !Task.isCancelled else {
                        continuation.finish()
                        return
                    }
                    continuation.yield(CatalogSearchProgress(
                        results: outcome.results,
                        isFinal: true,
                        isComplete: outcome.isComplete,
                        reason: outcome.reason
                    ))
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func getDiscoverSources() async -> [DiscoverCatalogOption] { [] }

    func browseDiscover(
        option: DiscoverCatalogOption,
        page: Int,
        genre: String?
    ) async throws -> CatalogPage {
        try await browseCatalog(
            contentType: option.type,
            catalogId: option.catalogId,
            page: page,
            genre: genre,
            year: nil,
            sort: nil
        )
    }

    func browseDiscover(
        option: DiscoverCatalogOption,
        page: Int,
        skip: Int,
        genre: String?
    ) async throws -> CatalogPage {
        try await browseDiscover(option: option, page: page, genre: genre)
    }

    func homeCatalogsProgressively() -> AsyncThrowingStream<[NuvioCatalog], Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                do {
                    let catalogs = try await getHomeCatalogs()
                    if !Task.isCancelled {
                        continuation.yield(catalogs)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func browseCatalog(
        addonId: String?,
        contentType: String,
        catalogId: String,
        skip: Int,
        genre: String?
    ) async throws -> CatalogPage {
        try await browseCatalog(
            contentType: contentType,
            catalogId: catalogId,
            skip: skip,
            genre: genre
        )
    }

    func browseCatalog(
        addonId: String?,
        manifestURL: String?,
        contentType: String,
        catalogId: String,
        skip: Int,
        genre: String?
    ) async throws -> CatalogPage {
        try await browseCatalog(
            addonId: addonId,
            contentType: contentType,
            catalogId: catalogId,
            skip: skip,
            genre: genre
        )
    }

    func refreshMetadata(id: String, type: String) async throws -> NuvioMeta {
        try await getMetadata(id: id, type: type)
    }

    /// Fallback progressive wrapper: emits the full `getStreams` result as a
    /// single batch. Repositories that fetch from multiple add-ons should
    /// override this to emit results as each add-on returns.
    func streamsProgressively(id: String, type: String) -> AsyncStream<[NuvioStream]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                do {
                    let streams = try await getStreams(id: id, type: type)
                    if !Task.isCancelled { continuation.yield(streams) }
                } catch {
                    print("Failed to load streams: \(error.localizedDescription)")
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func subtitlesProgressively(id: String, type: String) -> AsyncStream<[NuvioSubtitle]> {
        subtitlesProgressively(id: id, type: type, videoHash: nil, videoSize: nil, filename: nil)
    }

    func subtitlesProgressively(
        id: String,
        type: String,
        videoHash: String?,
        videoSize: Int64?,
        filename: String?
    ) -> AsyncStream<[NuvioSubtitle]> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}

/// One process-wide manifest response per URL. Personalized add-ons can rotate
/// their catalog declarations on every manifest request; Settings and Home
/// must decode the same response or their row identities immediately diverge.
struct StremioManifestDataEntry: @unchecked Sendable {
    let identity: UUID
    let data: Data
    let responseURL: URL?
    let urlCache: URLCache?
}

actor StremioManifestDataCache {
    static let shared = StremioManifestDataCache()
    private static let tracker = SimpleCountTracker()
    private static let manifestURLCache = URLCache.shared
    private static let manifestSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        config.waitsForConnectivity = false
        config.urlCache = manifestURLCache
        config.requestCachePolicy = .useProtocolCachePolicy
        // Plugins with catalogs, metadata or ratings (virtual add-ons).
        PluginAddonURLProtocol.install(in: config)
        return URLSession(configuration: config)
    }()

    static func telemetryMetrics() -> (count: Int, totalBytes: Int) {
        tracker.metrics
    }

    private struct InFlightEntry {
        let identity: UUID
        let task: Task<FetchResult?, Never>
        let urlCache: URLCache?
    }

    private struct FetchResult {
        let data: Data
        let responseURL: URL?
    }

    private var cachedData: [URL: StremioManifestDataEntry] = [:]
    private var inFlight: [URL: InFlightEntry] = [:]
    private var session: URLSession
    private var urlCache: URLCache?

    private init() {
        session = Self.manifestSession
        urlCache = Self.manifestURLCache
    }

    func setSessionForTesting(_ session: URLSession?, urlCache: URLCache? = nil) {
        inFlight.values.forEach { $0.task.cancel() }
        inFlight.removeAll()
        cachedData.removeAll()
        Self.tracker.reset()
        if let session {
            self.session = session
            self.urlCache = urlCache
        } else {
            self.session = Self.manifestSession
            self.urlCache = Self.manifestURLCache
        }
    }

    func data(for url: URL) async -> Data? {
        await dataEntry(for: url)?.data
    }

    func cachedDataEntry(for url: URL) -> StremioManifestDataEntry? {
        cachedData[url]
    }

    func dataEntry(for url: URL) async -> StremioManifestDataEntry? {
        if let entry = cachedData[url] { return entry }

        let flight: InFlightEntry
        if let current = inFlight[url] {
            flight = current
        } else {
            let flightSession = session
            let flightURLCache = urlCache
            let newFlight = InFlightEntry(
                identity: UUID(),
                task: Task<FetchResult?, Never> {
                    do {
                        var request = URLRequest(url: url)
                        request.timeoutInterval = 8
                        let (data, response) = try await flightSession.data(for: request)
                        guard let http = response as? HTTPURLResponse,
                              200..<300 ~= http.statusCode else { return nil }
                        return FetchResult(data: data, responseURL: http.url)
                    } catch {
                        return nil
                    }
                },
                urlCache: flightURLCache
            )
            inFlight[url] = newFlight
            flight = newFlight
        }

        let result = await flight.task.value
        return publish(result, for: url, from: flight)
    }

    private func publish(
        _ result: FetchResult?,
        for url: URL,
        from flight: InFlightEntry
    ) -> StremioManifestDataEntry? {
        guard let current = inFlight[url], current.identity == flight.identity else {
            // Another waiter may have published this same flight first. Return
            // only its matching cache entry, or the completed value to its
            // existing waiter. Stale flights never republish cache state.
            if let entry = cachedData[url], entry.identity == flight.identity {
                return entry
            }
            guard let result else { return nil }
            return StremioManifestDataEntry(
                identity: flight.identity,
                data: result.data,
                responseURL: result.responseURL,
                urlCache: flight.urlCache
            )
        }

        inFlight.removeValue(forKey: url)
        guard let result else { return nil }
        let entry = StremioManifestDataEntry(
            identity: flight.identity,
            data: result.data,
            responseURL: result.responseURL,
            urlCache: flight.urlCache
        )
        cachedData[url] = entry
        updateTelemetry()
        return entry
    }

    func discardCachedData(for url: URL, matching failedEntry: StremioManifestDataEntry) {
        if let entry = cachedData[url],
           entry.identity == failedEntry.identity,
           entry.data == failedEntry.data {
            cachedData.removeValue(forKey: url)
            updateTelemetry()
        }

        guard let urlCache = failedEntry.urlCache else { return }
        var cacheURLs = [url]
        if let responseURL = failedEntry.responseURL, responseURL != url {
            cacheURLs.append(responseURL)
        }
        for cacheURL in cacheURLs {
            let request = URLRequest(url: cacheURL)
            if let response = urlCache.cachedResponse(for: request), response.data == failedEntry.data {
                urlCache.removeCachedResponse(for: request)
            }
        }
    }

    private func updateTelemetry() {
        let totalBytes = cachedData.values.reduce(0) { $0 + $1.data.count }
        Self.tracker.set(count: cachedData.count, bytes: totalBytes)
    }

    func clear() {
        cachedData.removeAll()
        inFlight.removeAll()
        Self.tracker.reset()
    }
}

/// One selectable add-on catalog, offered by the Collections editor when
/// choosing what a folder shows.
struct AddonCatalogOption: Identifiable {
    let addonId: String
    let addonName: String
    let type: String
    let catalogId: String
    let catalogName: String
    var id: String { "\(addonId)_\(type)_\(catalogId)" }
}

struct StreamAddonPreference: Codable, Equatable {
    let url: String
    var enabled: Bool
    var name: String?

    enum CodingKeys: String, CodingKey {
        case url
        case enabled
        case name
    }

    init(url: String, enabled: Bool = true, name: String? = nil) {
        self.url = url
        self.enabled = enabled
        self.name = name
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decode(String.self, forKey: .url)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        name = try container.decodeIfPresent(String.self, forKey: .name)
    }
}

/// Live Cinemeta-backed catalog and metadata repository for the tvOS app.
final class CinemetaCatalogRepository: CatalogRepository {
    private struct AddonHomeProviderPlan: @unchecked Sendable {
        let index: Int
        let manifestURL: URL
        let addonID: String
        let displayName: String
        let declaredCatalogCount: Int
        let eligible: [AddonManifestCatalog]
        let showType: Bool
        let customTitles: [String: String]
    }

    private struct AddonHomeProviderResult: @unchecked Sendable {
        let plan: AddonHomeProviderPlan
        var catalogs: [NuvioCatalog]
        var missing: [AddonManifestCatalog]
    }
    private struct AddonHomeCatalogProgress: @unchecked Sendable {
        let providerIndex: Int
        let rowIndex: Int
        let catalog: NuvioCatalog
    }
    private struct AddonManifestDiscoveryEvent: @unchecked Sendable {
        let index: Int
        let manifestURL: URL
        let manifest: AddonManifest?
    }
    private struct AddonHomeLoadResult: @unchecked Sendable {
        let catalogs: [NuvioCatalog]
        let hadFailures: Bool
        let diagnostic: String
    }

    static private(set) var homeAddonFetchDiagnostic = "not started"
    private(set) var homeCatalogLoadWasPartial = false
    private(set) var homeCatalogFailureSignature: String?
    /// An add-on row used up its time during `homeCatalogsProgressively`, whose stream only
    /// says what came.
    var onHomeCatalogTimeout: ((Error) -> Void)?

    /// Identifies the profile-scoped sources available to Search. Both search
    /// layouts use this to discard cached results after a catalog toggle or sync.
    static var searchSourceSignature: String {
        let profileID = ProfileSettings.activeProfileID ?? "default"
        return [
            profileID,
            isCinemetaEnabled ? "1" : "0",
            configuredStreamAddonManifestURLs.map(\.absoluteString).joined(separator: ","),
            AniListSettings.sourceSignature,
            "iptv-vod:\(IPTVVODLibraryIndex.shared.revision(for: profileID))"
        ].joined(separator: "|")
    }

    /// Everything a Home request reads before it can decide which rows exist.
    /// Sorted so an unordered set or dictionary cannot produce a spurious
    /// difference between two otherwise identical snapshots.
    var homeCatalogInputSignature: String {
        let cinemetaEnabled = Self.isCinemetaEnabled
        let simklPlanEnabled = SimklSettingsStore.isPlanToWatchHomeCatalogsEnabled
            && SimklRuntimeSession.authenticatedState() != nil
        let urls = Self.configuredStreamAddonManifestURLs
            .map(\.absoluteString)
            .joined(separator: "|")
        let disabled = TVHomeCatalogOrder.disabledCatalogKeys()
            .sorted()
            .joined(separator: ",")
        let disabledAddonIDs = TVHomeCatalogOrder.disabledAddonIDs().sorted().joined(separator: ",")
        let disabledAddonNames = TVHomeCatalogOrder.disabledAddonNames().sorted().joined(separator: ",")
        let deleted = TVHomeCatalogOrder.deletedCatalogKeys()
            .sorted()
            .joined(separator: ",")
        let followAddonOrder = TVHomeCatalogOrder.isFollowAddonOrderEnabled()
        let order = followAddonOrder
            ? ""
            : TVHomeCatalogOrder.syncedCatalogOrderIndex()
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: ",")
        let customTitles = TVHomeCatalogOrder.customCatalogTitles()
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ",")
        let visibility = TVHomeCatalogOrder.homeVisibilityContext()
        let folderSources = Set(visibility.collectionSources.map {
            "\($0.addonIdentifier)\u{1F}\($0.contentType)\u{1F}\($0.catalogID)"
        }).sorted().joined(separator: "|")
        let explicitHomeKeys = visibility.explicitHomeKeys.sorted().joined(separator: ",")
        let showType = ProfileSettings.current.object(forKey: SettingsKey.homeCatalogShowType) as? Bool ?? true
        return "cinemeta:\(cinemetaEnabled) simklPlan:\(simklPlanEnabled) urls:[\(urls)] disabled:[\(disabled)] disabledAddonIDs:[\(disabledAddonIDs)] disabledAddonNames:[\(disabledAddonNames)] deleted:[\(deleted)] followAddonOrder:\(followAddonOrder) order:[\(order)] customTitles:[\(customTitles)] folderSources:[\(folderSources)] explicitHome:[\(explicitHomeKeys)] showType:\(showType) metadata:[\(Self.metadataCacheContext)] homeTmdb:\(TmdbDetailsService.useHomeEnrichment) \(AniListSettings.sourceSignature)"
    }
    private let baseURL = URL(string: "https://v3-cinemeta.strem.io")!
    private static var cachedMetaById: [String: NuvioMeta] = [:]
    private static var cachedFullMetaIds: Set<String> = []
    private static var cachedMetadataContext: String?
    // Read live settings, never the TaskLocal snapshot of an older request.
    static var metadataCacheContext: String {
        let store = ProfileSettings.current
        let flags = [SettingsKey.tmdbEnabled, SettingsKey.tmdbUseBasicInfo, SettingsKey.tmdbUseArtwork]
            .map { "\($0)=\(store.object(forKey: $0) as? Bool ?? ($0 != SettingsKey.tmdbEnabled))" }
            .joined(separator: ",")
        return "\(ProfileSettings.activeProfileID ?? "default")|\(TmdbMetadataLanguage.resolvedLanguage(in: store))|\(flags)"
    }

    // Called only while holding the metadata cache's barrier.
    private static func prepareMetadataCache(for context: String) -> Bool {
        guard context == metadataCacheContext else { return false }
        guard TmdbDetailsService.preferredLanguage == TmdbMetadataLanguage.resolvedLanguage(in: ProfileSettings.current) else { return false }
        if cachedMetadataContext != context {
            cachedMetaById.removeAll()
            cachedFullMetaIds.removeAll()
            cachedMetadataContext = context
        }
        return true
    }
    private static let metadataCacheQueue = DispatchQueue(label: "nuvio.catalog.metadata-cache", attributes: .concurrent)
    private let genres = [
        "Action", "Adventure", "Animation", "Biography", "Comedy",
        "Crime", "Documentary", "Drama", "Family", "Fantasy",
        "History", "Horror", "Mystery", "Romance", "Sci-Fi",
        "Sport", "Thriller", "War", "Western", "Reality-TV",
        "Talk-Show", "Game-Show"
    ]

    static func cachedMetadata(for id: String) -> NuvioMeta? {
        let context = metadataCacheContext
        return metadataCacheQueue.sync {
            cachedMetadataContext == context ? cachedMetaById[id] : nil
        }
    }

    func cachedMetadata(for id: String) -> NuvioMeta? {
        Self.cachedMetadata(for: id)
    }

    static func clearMetadataCache() {
        metadataCacheQueue.sync(flags: .barrier) {
            cachedMetaById.removeAll()
            cachedFullMetaIds.removeAll()
            cachedMetadataContext = nil
        }
    }

    func isCachedFullMetadata(id: String) -> Bool {
        let context = Self.metadataCacheContext
        return Self.metadataCacheQueue.sync {
            guard Self.cachedMetadataContext == context,
                  Self.cachedFullMetaIds.contains(id),
                  let cached = Self.cachedMetaById[id] else {
                return false
            }
            return !(cached.isSeries && (cached.videos?.isEmpty ?? true))
        }
    }

    func cacheMetadata(
        _ meta: NuvioMeta,
        requestedID: String? = nil,
        context: String? = nil,
        markAsFull: Bool? = nil
    ) {
        let context = context ?? Self.metadataCacheContext
        guard !Task.isCancelled else { return }
        let shouldMarkFull = markAsFull ?? !(meta.isSeries && (meta.videos?.isEmpty ?? true))
        Self.metadataCacheQueue.sync(flags: .barrier) {
            guard Self.prepareMetadataCache(for: context) else { return }
            if let requestedID {
                Self.cachedMetaById[requestedID] = meta
                if shouldMarkFull {
                    Self.cachedFullMetaIds.insert(requestedID)
                } else {
                    Self.cachedFullMetaIds.remove(requestedID)
                }
            }
            Self.cachedMetaById[meta.id] = meta
            if shouldMarkFull {
                Self.cachedFullMetaIds.insert(meta.id)
            } else {
                Self.cachedFullMetaIds.remove(meta.id)
            }
        }
    }

    private static func hasCanonicalIMDbStreamIdentity(_ meta: NuvioMeta) -> Bool {
        NuvioMeta.canonicalImdbID(from: meta.streamId) != nil
    }

    static func isFullMetadata(_ meta: NuvioMeta) -> Bool {
        let isMovieOrSeries = meta.isSeries || meta.type
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == "movie"
        if isMovieOrSeries && !hasCanonicalIMDbStreamIdentity(meta) {
            return false
        }
        if meta.isSeries {
            return meta.videos?.isEmpty == false
        } else {
            return (meta.tmdbId != nil && meta.tmdbId! > 0)
                || (meta.director != nil && !meta.director!.isEmpty)
                || (meta.trailerYtIds != nil && !meta.trailerYtIds!.isEmpty)
                || (meta.trailerStreams != nil && !meta.trailerStreams!.isEmpty)
        }
    }

    private static let networkSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        config.waitsForConnectivity = false
        // Plugins with catalogs, metadata or ratings (virtual add-ons).
        PluginAddonURLProtocol.install(in: config)
        return URLSession(configuration: config)
    }()
    private static var networkSessionOverrideForTesting: URLSession?

    static func setNetworkSessionForTesting(_ session: URLSession?) {
        networkSessionOverrideForTesting = session
    }

    private static var sessionForRequests: URLSession {
        networkSessionOverrideForTesting ?? networkSession
    }

    func cacheCatalogMetadata(_ meta: NuvioMeta) {
        Self.cacheCatalogMetadata(meta)
    }

    static func cacheCatalogMetadata(_ meta: NuvioMeta) {
        cacheCatalogMetadata([meta], context: metadataCacheContext)
    }

    /// Caches a library snapshot using the metadata context captured when its
    /// asynchronous load began. A profile or metadata-settings change makes the
    /// whole snapshot stale, so none of it is written into the new context.
    static func cacheCatalogMetadata(_ metas: [NuvioMeta], context: String) {
        guard !metas.isEmpty else { return }
        metadataCacheQueue.sync(flags: .barrier) {
            guard prepareMetadataCache(for: context) else { return }
            for meta in metas {
                if !cachedFullMetaIds.contains(meta.id) {
                    cachedMetaById[meta.id] = meta
                }
                if let imdbId = meta.imdbId, !imdbId.isEmpty, imdbId != meta.id,
                   !cachedFullMetaIds.contains(imdbId) {
                    cachedMetaById[imdbId] = meta
                }
                if let tmdbId = meta.tmdbId, let imdbId = meta.imdbId, imdbId.hasPrefix("tt") {
                    let type = meta.isSeries ? "series" : "movie"
                    cacheImdb(imdbId, forTmdbId: tmdbId, type: type)
                }
            }
        }
    }

    private func cacheMetadata(_ items: [NuvioMeta], context: String) {
        guard !Task.isCancelled else { return }
        Self.metadataCacheQueue.sync(flags: .barrier) {
            guard Self.prepareMetadataCache(for: context) else { return }
            for item in items {
                if Self.cachedFullMetaIds.contains(item.id) {
                    continue
                }
                Self.cachedMetaById[item.id] = item
            }
        }
    }

    private func removeCachedMetadata(for id: String) {
        Self.metadataCacheQueue.sync(flags: .barrier) {
            _ = Self.cachedMetaById.removeValue(forKey: id)
            Self.cachedFullMetaIds.remove(id)
        }
    }

    func getHomeCatalogs() async throws -> [NuvioCatalog] {
        try await loadHomeCatalogs()
    }

    func homeCatalogsProgressively() -> AsyncThrowingStream<[NuvioCatalog], Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                do {
                    _ = try await self.loadHomeCatalogs { catalogs in
                        guard !Task.isCancelled else { return }
                        continuation.yield(catalogs)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func homeCatalogsForViewport() -> AsyncThrowingStream<HomeCatalogViewportUpdate, Error> {
        AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task {
                let activeProfileID = ProfileSettings.activeProfileID
                let discoveryTask = Task {
                    await self.discoverAddonHomeRows { rows in
                        guard !Task.isCancelled else { return }
                        continuation.yield(.addonRows(rows))
                    }
                }
                do {
                    let catalogs = try await self.loadHomeCatalogs(includeAddonRows: false) { update in
                        guard !Task.isCancelled else { return }
                        continuation.yield(.catalogs(update))
                    }
                    let discovery = await withTaskCancellationHandler {
                        await discoveryTask.value
                    } onCancel: {
                        discoveryTask.cancel()
                    }
                    try Task.checkCancellation()
                    guard ProfileSettings.activeProfileID == activeProfileID else { throw CancellationError() }
                    let builtinPartial = self.homeCatalogLoadWasPartial
                    let builtinFailure = self.homeCatalogFailureSignature
                    self.homeCatalogLoadWasPartial = builtinPartial || discovery.hadFailures
                    Self.homeAddonFetchDiagnostic = discovery.diagnostic
                    if self.homeCatalogLoadWasPartial {
                        let builtinPart = builtinFailure?.components(separatedBy: " addons:").first ?? "builtin:[]"
                        let addonPart = discovery.hadFailures ? discovery.diagnostic : ""
                        self.homeCatalogFailureSignature = "\(builtinPart) addons:[\(addonPart)]"
                    } else {
                        self.homeCatalogFailureSignature = nil
                    }
                    guard !catalogs.isEmpty || !discovery.sections.isEmpty || !self.homeCatalogLoadWasPartial else {
                        throw URLError(.cannotLoadFromNetwork)
                    }
                    continuation.finish()
                } catch {
                    discoveryTask.cancel()
                    _ = await discoveryTask.value
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Home placement is separate from enabling an add-on for streams or
    /// collection pages. Match the provider-level filters used by Home's UI.
    private static func isAddonVisibleOnHome(id: String, name: String) -> Bool {
        !TVHomeCatalogOrder.disabledAddonIDs().contains(id)
            && !TVHomeCatalogOrder.disabledAddonNames().contains(
                TVHomeCatalogOrder.normalizedAddonSourceName(name)
            )
    }

    /// How long Home waits for AniList's rows after its built-in rows before loading the
    /// add-on rows without them. AniList normally answers well within it.
    static let aniListHomeWait: TimeInterval = 1.5

    /// `task`'s value when it is ready within `seconds`, nil otherwise. The task keeps running.
    static func value<T>(of task: Task<T, Never>, within seconds: TimeInterval) async -> T? {
        let first = FirstValue<T>()
        return await withCheckedContinuation { continuation in
            first.start(continuation)
            Task { first.finish(await task.value) }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
                first.finish(nil)
            }
        }
    }

    private func loadHomeCatalogs(
        includeAddonRows: Bool = true,
        onUpdate: (([NuvioCatalog]) -> Void)? = nil
    ) async throws -> [NuvioCatalog] {
        let metadataContext = Self.metadataCacheContext
        homeCatalogLoadWasPartial = false
        homeCatalogFailureSignature = nil
        let cinemetaEnabled = Self.isCinemetaEnabled && Self.isAddonVisibleOnHome(
            id: Self.cinemetaAddonId, name: Self.cinemetaDisplayName
        )
        let showType = ProfileSettings.current.object(forKey: SettingsKey.homeCatalogShowType) as? Bool ?? true
        let customTitles = TVHomeCatalogOrder.customCatalogTitles()
        let specs: [(id: String, name: String, type: String, catalogId: String)] = [
            ("movie_top", TVHomeCatalogOrder.catalogDisplayTitle("Popular", contentType: "movie", showType: showType, addonName: Self.cinemetaDisplayName, customTitle: customTitles[TVHomeCatalogOrder.catalogSettingsKey(addonId: Self.cinemetaAddonId, contentType: "movie", catalogId: "top")]), "movie", "top"),
            ("series_top", TVHomeCatalogOrder.catalogDisplayTitle("Popular", contentType: "series", showType: showType, addonName: Self.cinemetaDisplayName, customTitle: customTitles[TVHomeCatalogOrder.catalogSettingsKey(addonId: Self.cinemetaAddonId, contentType: "series", catalogId: "top")]), "series", "top"),
            ("movie_rating", TVHomeCatalogOrder.catalogDisplayTitle("Top Rated", contentType: "movie", showType: showType, addonName: Self.cinemetaDisplayName, customTitle: customTitles[TVHomeCatalogOrder.catalogSettingsKey(addonId: Self.cinemetaAddonId, contentType: "movie", catalogId: "imdbRating")]), "movie", "imdbRating"),
            ("series_rating", TVHomeCatalogOrder.catalogDisplayTitle("Top Rated", contentType: "series", showType: showType, addonName: Self.cinemetaDisplayName, customTitle: customTitles[TVHomeCatalogOrder.catalogSettingsKey(addonId: Self.cinemetaAddonId, contentType: "series", catalogId: "imdbRating")]), "series", "imdbRating")
        ]
        let homeVisibility = TVHomeCatalogOrder.homeVisibilityContext()
        // Settings → Integrations → AniList: its rows, asked from this Apple TV beside the
        // rows below. They never hold those up: when AniList has not answered by the time the
        // built-in rows are there, the add-on rows load and AniList's join when it answers.
        let aniListRows = Task { await AniListService.homeCatalogs() }
        let cinemetaManifestURL = baseURL.appendingPathComponent("manifest.json")
        let eligibleBuiltInIndices = Set(specs.indices.filter { index in
            let spec = specs[index]
            return cinemetaEnabled && CatalogHomeVisibilityResolver.shouldInclude(
                addonID: Self.cinemetaAddonId,
                contentType: spec.type,
                catalogID: spec.catalogId,
                collectionSources: homeVisibility.collectionSources,
                manifestURL: cinemetaManifestURL,
                explicitHomeKeys: homeVisibility.explicitHomeKeys,
                disabledHomeKeys: homeVisibility.disabledCatalogKeys
            )
        })

        // Load only Cinemeta rows eligible for Home. Hidden rows must not
        // consume requests or delay the visible catalogs and add-ons.
        var pages = Array<[NuvioMeta]?>(repeating: nil, count: specs.count)
        if !eligibleBuiltInIndices.isEmpty {
            await withTaskGroup(of: (Int, [NuvioMeta]?).self) { group in
                for (index, spec) in specs.enumerated() where eligibleBuiltInIndices.contains(index) {
                    group.addTask {
                        let page = try? await self.fetchCatalog(
                            type: spec.type,
                            catalogId: spec.catalogId,
                            skip: nil,
                            search: nil,
                            genre: nil
                        )
                        return (index, page?.isEmpty == false ? page : nil)
                    }
                }
                for await (index, page) in group {
                    pages[index] = page
                }
            }
        }
        try Task.checkCancellation()

        func builtInCatalogs() -> [NuvioCatalog] {
            guard cinemetaEnabled else { return [] }
            var result: [NuvioCatalog] = []
            for (index, spec) in specs.enumerated() {
                guard eligibleBuiltInIndices.contains(index), let page = pages[index] else { continue }
                cacheMetadata(page, context: metadataContext)
                result.append(
                    NuvioCatalog(
                        id: spec.id,
                        name: spec.name,
                        description: spec.name,
                        itemIds: page.map(\.id),
                        items: page,
                        contentType: spec.type,
                        catalogId: spec.catalogId,
                        addonId: Self.cinemetaAddonId,
                        addonName: Self.cinemetaDisplayName,
                        manifestURL: cinemetaManifestURL.absoluteString
                    )
                )
            }
            return result
        }

        // Publish Cinemeta before optional Simkl rows so its ready pages are not
        // held behind an independent account request.
        var catalogs = builtInCatalogs()
        if !catalogs.isEmpty { onUpdate?(catalogs) }
        let simklCatalogs = await simklPlanToWatchCatalogs()
        if !simklCatalogs.isEmpty {
            catalogs.append(contentsOf: simklCatalogs)
            onUpdate?(catalogs)
        }

        // AniList's rows, when they are already there (nil: AniList is still answering).
        let earlyAniListRows = await Self.value(of: aniListRows, within: Self.aniListHomeWait)
        let aniListCatalogs = earlyAniListRows ?? []
        if !aniListCatalogs.isEmpty {
            for catalog in aniListCatalogs {
                cacheMetadata(catalog.items ?? [], context: metadataContext)
            }
            catalogs.append(contentsOf: aniListCatalogs)
            onUpdate?(catalogs)
        }

        // Retry only missing rows once after a short backoff. Successful rows
        // remain usable and are never discarded because a sibling host request
        // failed.
        let missing = pages.indices.filter { eligibleBuiltInIndices.contains($0) && pages[$0] == nil }
        async let retriedPages = retryMissingBuiltInPages(missing, specs: specs)

        // Start add-on hosts before optional built-in retries finish. A slow retry
        // should not keep independent providers waiting behind it.
        var progressiveAddonCatalogs: [NuvioCatalog] = []
        var lastProgressiveUpdateCount = 0
        let initialBaseCatalogCount = catalogs.count
        var addonResult: (catalogs: [NuvioCatalog], hadFailures: Bool) = ([], false)
        if includeAddonRows {
            addonResult = await addonHomeCatalogs { [weak self] updatedCatalogs in
                guard let self, !Task.isCancelled else { return }
                progressiveAddonCatalogs = updatedCatalogs
                lastProgressiveUpdateCount = progressiveAddonCatalogs.count
                onUpdate?(catalogs + self.orderedAddonCatalogs(progressiveAddonCatalogs))
            }
        }
        try Task.checkCancellation()
        for (index, page) in await retriedPages where page != nil {
            pages[index] = page
        }
        try Task.checkCancellation()

        let retriedBuiltIns = builtInCatalogs() + simklCatalogs + aniListCatalogs
        let baseCatalogsChanged = retriedBuiltIns.count != initialBaseCatalogCount
        catalogs = retriedBuiltIns + addonResult.catalogs
        if baseCatalogsChanged { onUpdate?(catalogs) }
        // Always publish the complete final tree when the last response fell
        // inside the throttle window. This also makes the next Home snapshot
        // reflect every catalog, not just the last timed update.
        if lastProgressiveUpdateCount != addonResult.catalogs.count {
            onUpdate?(catalogs)
        }
        // AniList answered after the add-on rows started: its rows join the built-in ones now.
        if earlyAniListRows == nil {
            let lateAniListRows = await aniListRows.value
            try Task.checkCancellation()
            if !lateAniListRows.isEmpty {
                for catalog in lateAniListRows {
                    cacheMetadata(catalog.items ?? [], context: metadataContext)
                }
                catalogs.insert(contentsOf: lateAniListRows, at: max(catalogs.count - addonResult.catalogs.count, 0))
                onUpdate?(catalogs)
            }
        }
        let missingBuiltIns = eligibleBuiltInIndices
            .filter { pages[$0] == nil }
            .sorted()
            .map(String.init)
            .joined(separator: ",")
        homeCatalogLoadWasPartial = !missingBuiltIns.isEmpty || (includeAddonRows && addonResult.hadFailures)
        let addonFailureSummary = includeAddonRows ? Self.homeAddonFetchDiagnostic : ""
        // Built from the same per-add-on report the diagnostic uses, so the
        // signature changes whenever any row's outcome changes -- and only then.
        homeCatalogFailureSignature = homeCatalogLoadWasPartial
            ? "builtin:[\(missingBuiltIns)] addons:[\(addonFailureSummary)]"
            : nil
        if catalogs.isEmpty {
            guard !includeAddonRows || !homeCatalogLoadWasPartial else { throw URLError(.cannotLoadFromNetwork) }
            onUpdate?([])
            return []
        }
        return catalogs
    }

    private func retryMissingBuiltInPages(
        _ missing: [Int],
        specs: [(id: String, name: String, type: String, catalogId: String)]
    ) async -> [(Int, [NuvioMeta]?)] {
        guard !missing.isEmpty else { return [] }
        try? await Task.sleep(nanoseconds: 600_000_000)
        guard !Task.isCancelled else { return [] }
        return await withTaskGroup(of: (Int, [NuvioMeta]?).self) { group in
            for index in missing {
                let spec = specs[index]
                group.addTask {
                    let page = try? await self.fetchCatalog(
                        type: spec.type,
                        catalogId: spec.catalogId,
                        skip: nil,
                        search: nil,
                        genre: nil
                    )
                    return (index, page?.isEmpty == false ? page : nil)
                }
            }
            var results: [(Int, [NuvioMeta]?)] = []
            for await result in group { results.append(result) }
            return results
        }
    }

    private func simklPlanToWatchCatalogs() async -> [NuvioCatalog] {
        let metadataContext = Self.metadataCacheContext
        guard SimklSettingsStore.isPlanToWatchHomeCatalogsEnabled,
              Self.isAddonVisibleOnHome(id: "simkl", name: "Simkl"),
              SimklRuntimeSession.authenticatedState() != nil else {
            return []
        }
        let disabledKeys = TVHomeCatalogOrder.disabledCatalogKeys()
        let movieKey = TVHomeCatalogOrder.catalogSettingsKey(
            addonId: "simkl",
            contentType: "movie",
            catalogId: "plantowatch"
        )
        let seriesKey = TVHomeCatalogOrder.catalogSettingsKey(
            addonId: "simkl",
            contentType: "series",
            catalogId: "plantowatch"
        )
        let showType = ProfileSettings.current.object(forKey: SettingsKey.homeCatalogShowType) as? Bool ?? true
        let customTitles = TVHomeCatalogOrder.customCatalogTitles()

        var result: [NuvioCatalog] = []

        if !disabledKeys.contains(movieKey) {
            let movieItems = await SimklLibraryService.fetchPlanToWatchItems(
                type: "movie",
                repository: self
            )
            if !movieItems.isEmpty {
                cacheMetadata(movieItems, context: metadataContext)
                let title = TVHomeCatalogOrder.catalogDisplayTitle(
                    "Plan to Watch",
                    contentType: "movie",
                    showType: showType,
                    addonName: "Simkl",
                    customTitle: customTitles[movieKey]
                )
                result.append(
                    NuvioCatalog(
                        id: "addon_simkl_movie_plantowatch",
                        name: title,
                        description: title,
                        itemIds: movieItems.map(\.id),
                        items: movieItems,
                        contentType: "movie",
                        catalogId: "plantowatch",
                        addonId: "simkl",
                        addonName: "Simkl"
                    )
                )
            }
        }

        if !disabledKeys.contains(seriesKey) {
            let seriesItems = await SimklLibraryService.fetchPlanToWatchItems(
                type: "series",
                repository: self
            )
            if !seriesItems.isEmpty {
                cacheMetadata(seriesItems, context: metadataContext)
                let title = TVHomeCatalogOrder.catalogDisplayTitle(
                    "Plan to Watch",
                    contentType: "series",
                    showType: showType,
                    addonName: "Simkl",
                    customTitle: customTitles[seriesKey]
                )
                result.append(
                    NuvioCatalog(
                        id: "addon_simkl_series_plantowatch",
                        name: title,
                        description: title,
                        itemIds: seriesItems.map(\.id),
                        items: seriesItems,
                        contentType: "series",
                        catalogId: "plantowatch",
                        addonId: "simkl",
                        addonName: "Simkl"
                    )
                )
            }
        }

        return result
    }

    /// Home rows from configured add-ons. Providers are fetched concurrently by host, but
    /// each host's catalogs remain serial to preserve provider rate limits and manifest order.
    private func addonHomeCatalogs(
        onCatalogsUpdated: (([NuvioCatalog]) -> Void)? = nil
    ) async -> (catalogs: [NuvioCatalog], hadFailures: Bool) {
        let activeProfileID = ProfileSettings.activeProfileID
        let manifestURLs = Self.configuredStreamAddonManifestURLs
        let manifestHostGroups = Self.hostGroups(for: manifestURLs)
        let showType = ProfileSettings.current.object(forKey: SettingsKey.homeCatalogShowType) as? Bool ?? true
        let customTitles = TVHomeCatalogOrder.customCatalogTitles()
        let homeVisibility = TVHomeCatalogOrder.homeVisibilityContext()
        let deletedCatalogKeys = TVHomeCatalogOrder.deletedCatalogKeys()
        var manifests = Array<AddonManifest?>(repeating: nil, count: manifestURLs.count)
        var reportsByManifest = Array<String?>(repeating: nil, count: manifestURLs.count)
        Self.homeAddonFetchDiagnostic = "loading"

        // Resolve manifests from at most three distinct hosts at once. Manifests on one host
        // stay serial, so providers that share a rate limit never receive a burst.
        await withTaskGroup(of: [(Int, AddonManifest?)].self) { group in
            var nextGroup = 0
            for _ in 0..<min(3, manifestHostGroups.count) {
                let indices = manifestHostGroups[nextGroup]
                nextGroup += 1
                group.addTask {
                    var loaded: [(Int, AddonManifest?)] = []
                    for index in indices {
                        guard !Task.isCancelled else { break }
                        loaded.append((index, await self.manifest(for: manifestURLs[index])))
                    }
                    return loaded
                }
            }
            while let hostManifests = await group.next() {
                for (index, manifest) in hostManifests { manifests[index] = manifest }
                guard nextGroup < manifestHostGroups.count else { continue }
                let indices = manifestHostGroups[nextGroup]
                nextGroup += 1
                group.addTask {
                    var loaded: [(Int, AddonManifest?)] = []
                    for index in indices {
                        guard !Task.isCancelled else { break }
                        loaded.append((index, await self.manifest(for: manifestURLs[index])))
                    }
                    return loaded
                }
            }
        }
        guard !Task.isCancelled, ProfileSettings.activeProfileID == activeProfileID else {
            return ([], false)
        }

        // Apply discovery/order snapshots on the parent task in configured manifest order.
        var plans: [AddonHomeProviderPlan] = []
        for (manifestIndex, manifestURL) in manifestURLs.enumerated() {
            guard let manifest = manifests[manifestIndex] else {
                reportsByManifest[manifestIndex] = "\(manifestURL.host ?? "unknown"): manifest failed"
                continue
            }
            if let plan = makeAddonHomeProviderPlan(
                manifestIndex: manifestIndex,
                manifestURL: manifestURL,
                manifest: manifest,
                showType: showType,
                customTitles: customTitles,
                deletedCatalogKeys: deletedCatalogKeys,
                homeVisibility: homeVisibility
            ) {
                plans.append(plan)
            }
        }

        let providerHostGroups = Self.hostGroups(for: plans.map(\.manifestURL)).map { indices in
            indices.map { plans[$0] }
        }
        var progressiveRows = Array(repeating: [NuvioCatalog?](), count: manifestURLs.count)
        for plan in plans {
            progressiveRows[plan.index] = Array(repeating: nil, count: plan.eligible.count)
        }
        let initialReportsByManifest = reportsByManifest

        let (progressStream, progressContinuation) = AsyncStream.makeStream(of: AddonHomeCatalogProgress.self)
        let workTask = Task { () -> AddonHomeLoadResult in
            defer { progressContinuation.finish() }
            var finalReportsByManifest = initialReportsByManifest
            var firstPass = Array<AddonHomeProviderResult?>(repeating: nil, count: manifestURLs.count)
            await withTaskGroup(of: [AddonHomeProviderResult].self) { group in
                var nextGroup = 0
                for _ in 0..<min(3, providerHostGroups.count) {
                    let providers = providerHostGroups[nextGroup]
                    nextGroup += 1
                    group.addTask {
                        await self.loadAddonHostFirstPass(
                            providers,
                            activeProfileID: activeProfileID,
                            progress: progressContinuation
                        )
                    }
                }
                while let providerResults = await group.next() {
                    for result in providerResults { firstPass[result.plan.index] = result }
                    guard nextGroup < providerHostGroups.count else { continue }
                    let providers = providerHostGroups[nextGroup]
                    nextGroup += 1
                    group.addTask {
                        await self.loadAddonHostFirstPass(
                            providers,
                            activeProfileID: activeProfileID,
                            progress: progressContinuation
                        )
                    }
                }
            }
            guard !Task.isCancelled, ProfileSettings.activeProfileID == activeProfileID else {
                return AddonHomeLoadResult(catalogs: [], hadFailures: false, diagnostic: "")
            }

            // Retry only missing rows, after all independent hosts complete their first pass.
            let retryCandidates = firstPass.compactMap { $0 }.filter { !$0.missing.isEmpty }
            let retryHostGroups = Self.hostGroups(for: retryCandidates.map { $0.plan.manifestURL }).map { indices in
                indices.map { retryCandidates[$0] }
            }
            await withTaskGroup(of: [AddonHomeProviderResult].self) { group in
                var nextGroup = 0
                for _ in 0..<min(3, retryHostGroups.count) {
                    let providers = retryHostGroups[nextGroup]
                    nextGroup += 1
                    group.addTask {
                        await self.retryAddonHostMissingRows(
                            providers,
                            activeProfileID: activeProfileID,
                            progress: progressContinuation
                        )
                    }
                }
                while let retryResults = await group.next() {
                    for result in retryResults { firstPass[result.plan.index] = result }
                    guard nextGroup < retryHostGroups.count else { continue }
                    let providers = retryHostGroups[nextGroup]
                    nextGroup += 1
                    group.addTask {
                        await self.retryAddonHostMissingRows(
                            providers,
                            activeProfileID: activeProfileID,
                            progress: progressContinuation
                        )
                    }
                }
            }

            let finalResults = firstPass.compactMap { $0 }
            var catalogs: [NuvioCatalog] = []
            var hadFailures = initialReportsByManifest.contains(where: { $0 != nil })
            for result in finalResults {
                catalogs.append(contentsOf: result.catalogs)
                hadFailures = hadFailures || !result.missing.isEmpty
                finalReportsByManifest[result.plan.index] =
                    "\(result.plan.addonID): \(result.catalogs.count)/\(result.plan.eligible.count) loaded"
                        + ", \(result.plan.declaredCatalogCount) declared"
                        + ", failed \(result.missing.count)"
            }
            let reports = finalReportsByManifest.compactMap { $0 }
            let diagnostic = reports.isEmpty ? "no add-on catalogs" : reports.joined(separator: "; ")
            return AddonHomeLoadResult(
                catalogs: orderedAddonCatalogs(catalogs),
                hadFailures: hadFailures,
                diagnostic: diagnostic
            )
        }

        let addonResult = await withTaskCancellationHandler {
            var progressiveCount = 0
            var lastPublishedCount = 0
            var lastPublishedAt: UInt64?
            for await event in progressStream {
                guard progressiveRows.indices.contains(event.providerIndex),
                      progressiveRows[event.providerIndex].indices.contains(event.rowIndex) else { continue }
                progressiveRows[event.providerIndex][event.rowIndex] = event.catalog
                progressiveCount += 1
                let now = DispatchTime.now().uptimeNanoseconds
                guard lastPublishedAt == nil || now - (lastPublishedAt ?? 0) >= 1_500_000_000 else { continue }
                lastPublishedAt = now
                lastPublishedCount = progressiveCount
                onCatalogsUpdated?(progressiveRows.flatMap { $0.compactMap { $0 } })
            }
            let result = await workTask.value
            if progressiveCount != lastPublishedCount {
                onCatalogsUpdated?(progressiveRows.flatMap { $0.compactMap { $0 } })
            }
            return result
        } onCancel: {
            workTask.cancel()
            progressContinuation.finish()
        }
        Self.homeAddonFetchDiagnostic = addonResult.diagnostic
        return (addonResult.catalogs, addonResult.hadFailures)
    }

    private static func hostGroups(for urls: [URL]) -> [[Int]] {
        var hostOrder: [String] = []
        var grouped: [String: [Int]] = [:]
        for (index, url) in urls.enumerated() {
            let host = url.host?.lowercased() ?? url.absoluteString
            if grouped[host] == nil { hostOrder.append(host) }
            grouped[host, default: []].append(index)
        }
        return hostOrder.compactMap { grouped[$0] }
    }

    private func makeAddonHomeProviderPlan(
        manifestIndex: Int,
        manifestURL: URL,
        manifest: AddonManifest,
        showType: Bool,
        customTitles: [String: String],
        deletedCatalogKeys: Set<String>,
        homeVisibility: TVHomeCatalogOrder.HomeVisibilityContext
    ) -> AddonHomeProviderPlan? {
        guard manifest.id != Self.cinemetaAddonId else { return nil }
        let addonDisplayName = Self.streamAddonDisplayName(for: manifestURL, manifestName: manifest.displayName)
        let manifestEligible = (manifest.catalogs ?? []).filter { catalog in
            let settingsKey = TVHomeCatalogOrder.catalogSettingsKey(
                addonId: manifest.id,
                contentType: catalog.type,
                catalogId: catalog.id
            )
            let rowId = "addon_\(manifest.id)_\(catalog.type)_\(catalog.id)"
            return !deletedCatalogKeys.contains(settingsKey)
                && !deletedCatalogKeys.contains(rowId)
                && catalog.eligibleForHome
                && (!catalog.requiresGenre || catalog.firstGenreOption != nil)
        }
        let registeredRows = manifestEligible.map { catalog in
            let settingsKey = TVHomeCatalogOrder.catalogSettingsKey(
                addonId: manifest.id,
                contentType: catalog.type,
                catalogId: catalog.id
            )
            return TVHomeCatalogOrder.SnapshotRow(
                id: "addon_\(manifest.id)_\(catalog.type)_\(catalog.id)",
                title: TVHomeCatalogOrder.catalogDisplayTitle(
                    catalog.name ?? catalog.id,
                    contentType: catalog.type,
                    showType: showType,
                    addonName: addonDisplayName,
                    customTitle: customTitles[settingsKey]
                ),
                addonName: addonDisplayName,
                addonId: manifest.id,
                contentType: catalog.type,
                catalogId: catalog.id,
                manifestURL: manifestURL.absoluteString,
                manifestShowInHome: catalog.showInHome,
                settingsKey: settingsKey,
                posterShape: catalog.posterShape
            )
        }
        let manifestCatalogKeys = (manifest.catalogs ?? []).map { catalog in
            TVHomeCatalogOrder.catalogSettingsKey(
                addonId: manifest.id,
                contentType: catalog.type,
                catalogId: catalog.id
            )
        }
        TVHomeCatalogOrder.recordManifestCatalogOrder(manifestCatalogKeys, forManifestURL: manifestURL)
        TVHomeCatalogOrder.replaceSnapshotRows(
            forAddonID: manifest.id,
            addonName: addonDisplayName,
            with: registeredRows
        )
        guard Self.isAddonVisibleOnHome(id: manifest.id, name: addonDisplayName) else { return nil }

        let eligible = manifestEligible.filter { catalog in
            CatalogHomeVisibilityResolver.shouldInclude(
                addonID: manifest.id,
                contentType: catalog.type,
                catalogID: catalog.id,
                collectionSources: homeVisibility.collectionSources,
                manifestURL: manifestURL,
                explicitHomeKeys: homeVisibility.explicitHomeKeys,
                manifestShowInHome: catalog.showInHome,
                disabledHomeKeys: homeVisibility.disabledCatalogKeys
            )
        }
        return AddonHomeProviderPlan(
            index: manifestIndex,
            manifestURL: manifestURL,
            addonID: manifest.id,
            displayName: addonDisplayName,
            declaredCatalogCount: (manifest.catalogs ?? []).count,
            eligible: eligible,
            showType: showType,
            customTitles: customTitles
        )
    }

    private func discoverAddonHomeRows(
        onUpdate: @escaping ([TVHomeSection]) -> Void
    ) async -> (sections: [TVHomeSection], hadFailures: Bool, diagnostic: String) {
        let activeProfileID = ProfileSettings.activeProfileID
        let manifestURLs = Self.configuredStreamAddonManifestURLs
        let hostGroups = Self.hostGroups(for: manifestURLs)
        let showType = ProfileSettings.current.object(forKey: SettingsKey.homeCatalogShowType) as? Bool ?? true
        let customTitles = TVHomeCatalogOrder.customCatalogTitles()
        let deletedCatalogKeys = TVHomeCatalogOrder.deletedCatalogKeys()
        let homeVisibility = TVHomeCatalogOrder.homeVisibilityContext()
        var sectionsByManifest = Array<[TVHomeSection]?>(repeating: nil, count: manifestURLs.count)
        var failures = Array<String?>(repeating: nil, count: manifestURLs.count)
        var didPublish = false

        let (events, continuation) = AsyncStream.makeStream(of: AddonManifestDiscoveryEvent.self)
        let manifestTask = Task {
            defer { continuation.finish() }
            await withTaskGroup(of: Void.self) { group in
                var nextGroup = 0
                for _ in 0..<min(3, hostGroups.count) {
                    let indices = hostGroups[nextGroup]
                    nextGroup += 1
                    group.addTask {
                        for index in indices {
                            guard !Task.isCancelled else { break }
                            let url = manifestURLs[index]
                            continuation.yield(AddonManifestDiscoveryEvent(
                                index: index,
                                manifestURL: url,
                                manifest: await self.manifest(for: url)
                            ))
                        }
                    }
                }
                while await group.next() != nil {
                    guard nextGroup < hostGroups.count else { continue }
                    let indices = hostGroups[nextGroup]
                    nextGroup += 1
                    group.addTask {
                        for index in indices {
                            guard !Task.isCancelled else { break }
                            let url = manifestURLs[index]
                            continuation.yield(AddonManifestDiscoveryEvent(
                                index: index,
                                manifestURL: url,
                                manifest: await self.manifest(for: url)
                            ))
                        }
                    }
                }
            }
        }

        await withTaskCancellationHandler {
            for await event in events {
                guard !Task.isCancelled, ProfileSettings.activeProfileID == activeProfileID else {
                    manifestTask.cancel()
                    break
                }
                guard let manifest = event.manifest else {
                    failures[event.index] = "\(event.manifestURL.host ?? "unknown"): manifest failed"
                    continue
                }
                guard let plan = makeAddonHomeProviderPlan(
                    manifestIndex: event.index,
                    manifestURL: event.manifestURL,
                    manifest: manifest,
                    showType: showType,
                    customTitles: customTitles,
                    deletedCatalogKeys: deletedCatalogKeys,
                    homeVisibility: homeVisibility
                ) else { continue }
                sectionsByManifest[event.index] = addonHomeRowSections(for: plan)
                didPublish = true
                onUpdate(orderedAddonHomeRows(sectionsByManifest.compactMap { $0 }.flatMap { $0 }))
            }
        } onCancel: {
            manifestTask.cancel()
            continuation.finish()
        }
        await manifestTask.value

        let sections = orderedAddonHomeRows(sectionsByManifest.compactMap { $0 }.flatMap { $0 })
        if !didPublish { onUpdate(sections) }
        let reports = failures.compactMap { $0 }
        return (sections, !reports.isEmpty, reports.isEmpty ? "viewport descriptors ready" : reports.joined(separator: "; "))
    }

    private func addonHomeRowSections(for plan: AddonHomeProviderPlan) -> [TVHomeSection] {
        let rows = plan.eligible.map { catalog -> TVHomeSection in
            let settingsKey = TVHomeCatalogOrder.catalogSettingsKey(
                addonId: plan.addonID,
                contentType: catalog.type,
                catalogId: catalog.id
            )
            let title = TVHomeCatalogOrder.catalogDisplayTitle(
                catalog.name ?? catalog.id,
                contentType: catalog.type,
                showType: plan.showType,
                addonName: plan.displayName,
                customTitle: plan.customTitles[settingsKey]
            )
            return TVHomeSection(
                id: "addon_\(plan.addonID)_\(catalog.type)_\(catalog.id)",
                title: title,
                items: [],
                contentType: catalog.type,
                catalogId: catalog.id,
                addonId: plan.addonID,
                addonName: plan.displayName,
                catalogGenre: catalog.requiresGenre ? catalog.firstGenreOption : nil,
                manifestURL: plan.manifestURL.absoluteString,
                manifestShowInHome: catalog.showInHome,
                posterShape: catalog.posterShape,
                isLoadingPlaceholder: true
            )
        }
        return orderedAddonHomeRows(rows)
    }

    private func orderedAddonHomeRows(_ rows: [TVHomeSection]) -> [TVHomeSection] {
        var sectionsByID: [String: TVHomeSection] = [:]
        let catalogs = rows.map { row -> NuvioCatalog in
            sectionsByID[row.id] = row
            return NuvioCatalog(
                id: row.id,
                name: row.title,
                description: row.title,
                itemIds: [],
                items: [],
                contentType: row.contentType,
                catalogId: row.catalogId,
                addonId: row.addonId,
                addonName: row.addonName,
                catalogGenre: row.catalogGenre,
                manifestURL: row.manifestURL,
                manifestShowInHome: row.manifestShowInHome,
                posterShape: row.posterShape
            )
        }
        return orderedAddonCatalogs(catalogs).compactMap { sectionsByID[$0.id] }
    }

    private func loadAddonHostFirstPass(
        _ providers: [AddonHomeProviderPlan],
        activeProfileID: String?,
        progress: AsyncStream<AddonHomeCatalogProgress>.Continuation
    ) async -> [AddonHomeProviderResult] {
        var results: [AddonHomeProviderResult] = []
        for plan in providers {
            guard !Task.isCancelled, ProfileSettings.activeProfileID == activeProfileID else { break }
            var loaded: [NuvioCatalog] = []
            var missing: [AddonManifestCatalog] = []
            for (rowIndex, catalog) in plan.eligible.enumerated() {
                guard !Task.isCancelled, ProfileSettings.activeProfileID == activeProfileID else { break }
                if let row = await loadAddonHomeCatalog(catalog, provider: plan) {
                    loaded.append(row)
                    progress.yield(AddonHomeCatalogProgress(providerIndex: plan.index, rowIndex: rowIndex, catalog: row))
                } else if !Task.isCancelled {
                    missing.append(catalog)
                }
            }
            results.append(AddonHomeProviderResult(plan: plan, catalogs: loaded, missing: missing))
        }
        return results
    }

    private func retryAddonHostMissingRows(
        _ providers: [AddonHomeProviderResult],
        activeProfileID: String?,
        progress: AsyncStream<AddonHomeCatalogProgress>.Continuation
    ) async -> [AddonHomeProviderResult] {
        var results: [AddonHomeProviderResult] = []
        for var provider in providers {
            guard !Task.isCancelled, ProfileSettings.activeProfileID == activeProfileID else { break }
            var rowRank: [String: Int] = [:]
            for (index, catalog) in provider.plan.eligible.enumerated() {
                let key = "\(catalog.type)\u{1F}\(catalog.id)"
                if rowRank[key] == nil { rowRank[key] = index }
            }
            try? await Task.sleep(nanoseconds: 600_000_000)
            var stillMissing: [AddonManifestCatalog] = []
            for catalog in provider.missing {
                guard !Task.isCancelled, ProfileSettings.activeProfileID == activeProfileID else { break }
                if let row = await loadAddonHomeCatalog(catalog, provider: provider.plan) {
                    provider.catalogs.append(row)
                    if let rowIndex = rowRank["\(catalog.type)\u{1F}\(catalog.id)"] {
                        progress.yield(AddonHomeCatalogProgress(providerIndex: provider.plan.index, rowIndex: rowIndex, catalog: row))
                    }
                } else if !Task.isCancelled {
                    stillMissing.append(catalog)
                }
            }
            provider.missing = stillMissing
            provider.catalogs.sort { lhs, rhs in
                let lhsIndex = rowRank["\(lhs.contentType ?? "")\u{1F}\(lhs.catalogId ?? "")"] ?? Int.max
                let rhsIndex = rowRank["\(rhs.contentType ?? "")\u{1F}\(rhs.catalogId ?? "")"] ?? Int.max
                return lhsIndex < rhsIndex
            }
            results.append(provider)
        }
        return results
    }

    private func loadAddonHomeCatalog(
        _ catalog: AddonManifestCatalog,
        provider: AddonHomeProviderPlan
    ) async -> NuvioCatalog? {
        let metadataContext = Self.metadataCacheContext
        do {
            let genre = catalog.requiresGenre ? catalog.firstGenreOption : nil
            let url = try StremioCatalogURLBuilder.url(
                baseURL: provider.manifestURL.deletingLastPathComponent(),
                type: catalog.type,
                catalogId: catalog.id,
                genre: genre
            )
            let response: CinemetaCatalogResponse = try await fetch(url)
            let items = response.metas.map { $0.toMeta(fallbackType: catalog.type) }
            guard !items.isEmpty else { return nil }
            cacheMetadata(items, context: metadataContext)
            let key = TVHomeCatalogOrder.catalogSettingsKey(
                addonId: provider.addonID,
                contentType: catalog.type,
                catalogId: catalog.id
            )
            let title = TVHomeCatalogOrder.catalogDisplayTitle(
                catalog.name ?? catalog.id,
                contentType: catalog.type,
                showType: provider.showType,
                addonName: provider.displayName,
                customTitle: provider.customTitles[key]
            )
            return NuvioCatalog(
                id: "addon_\(provider.addonID)_\(catalog.type)_\(catalog.id)",
                name: title,
                description: title,
                itemIds: items.map(\.id),
                items: items,
                contentType: catalog.type,
                catalogId: catalog.id,
                addonId: provider.addonID,
                addonName: provider.displayName,
                catalogGenre: genre,
                manifestURL: provider.manifestURL.absoluteString,
                manifestShowInHome: catalog.showInHome,
                posterShape: catalog.posterShape ?? items.first(where: { $0.posterShape != nil })?.posterShape
            )
        } catch {
            if (error as? URLError)?.code == .timedOut { onHomeCatalogTimeout?(error) }
            return nil
        }
    }

    private func orderedAddonCatalogs(_ catalogs: [NuvioCatalog]) -> [NuvioCatalog] {
        guard !TVHomeCatalogOrder.isFollowAddonOrderEnabled() else { return catalogs }
        // Order the add-on rows to match the account's Home layout. Rows the
        // account hasn't placed keep their natural (manifest) order, after the
        // placed ones — mirroring the phone/Google-TV apps.
        let orderIndex = TVHomeCatalogOrder.syncedCatalogOrderIndex()
        guard !orderIndex.isEmpty else { return catalogs }
        return catalogs.enumerated()
            .sorted { lhs, rhs in
                let lKey = Self.accountCatalogKey(fromCatalogId: lhs.element.id)
                let rKey = Self.accountCatalogKey(fromCatalogId: rhs.element.id)
                let lRank = orderIndex[lKey] ?? Int.max
                let rRank = orderIndex[rKey] ?? Int.max
                return lRank != rRank ? lRank < rRank : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// Maps an add-on catalog's tvOS id (`addon_<addonId>_<type>_<catalogId>`)
    /// back to the account key format (`<addonId>_<type>_<catalogId>`) used by
    /// the synced Home layout.
    private static func accountCatalogKey(fromCatalogId id: String) -> String {
        id.hasPrefix("addon_") ? String(id.dropFirst("addon_".count)) : id
    }

    func getMetadata(id: String, type: String) async throws -> NuvioMeta {
        if let jellyfinMeta = await JellyfinLibraryIndex.shared.metaForDetails(forContentId: id) {
            return jellyfinMeta
        }
        if let plexMeta = await PlexLibraryIndex.shared.meta(forContentId: id) {
            return plexMeta
        }
        if let iptvVODMeta = await IPTVVODLibraryIndex.shared.metaForDetails(forContentId: id) {
            return iptvVODMeta
        }
        let cached = cachedMetadata(for: id)
        if let cached, isCachedFullMetadata(id: id) {
            return await TmdbDetailsService.localizedMetadata(for: cached)
        }

        return try await AddonHTTPCache.$storedCopyValidSince.withValue(Self.storedAddonAnswersValidSince(id)) {
            try await loadMetadata(id: id, type: type, cachedIsSeriesHint: cached?.isSeries)
        }
    }

    func refreshMetadata(id: String, type: String) async throws -> NuvioMeta {
        if let jellyfinMeta = await JellyfinLibraryIndex.shared.meta(forContentId: id) {
            return jellyfinMeta
        }
        if let plexMeta = await PlexLibraryIndex.shared.meta(forContentId: id) {
            return plexMeta
        }
        if let iptvVODMeta = await IPTVVODLibraryIndex.shared.metaForDetails(forContentId: id) {
            return iptvVODMeta
        }
        // A catalog can report `type: movie` while its nonempty videos prove
        // that it is a series. Keep that inference while replacing the cache,
        // otherwise refresh falls back to the wrong Cinemeta endpoint.
        let cachedIsSeriesHint = cachedMetadata(for: id)?.isSeries
        removeCachedMetadata(for: id)
        // Within the title's refresh window (kept across launches), the add-on answers stored
        // since that refresh are used without a request; otherwise this is a new refresh.
        let since = Self.storedAddonAnswersValidSince(id)
        let started = Date()
        let fresh = try await AddonHTTPCache.$storedCopyValidSince.withValue(since) {
            try await loadMetadata(id: id, type: type, cachedIsSeriesHint: cachedIsSeriesHint)
        }
        if since == nil { AddonRefreshTimes.shared?.noteRefreshed(id, now: started) }
        return fresh
    }

    /// For a title refreshed within its window, when that refresh started: add-on answers stored
    /// since then are used without a request. Nil for what the viewer is waiting on (Details sets
    /// `AniListClient.isInteractive`), which always asks the add-on, conditionally.
    private static func storedAddonAnswersValidSince(_ id: String) -> Date? {
        AniListClient.isInteractive ? nil : AddonRefreshTimes.shared?.refreshedAt(id)
    }

    private func loadMetadata(id: String, type: String, cachedIsSeriesHint: Bool? = nil) async throws -> NuvioMeta {
        let metadataContext = Self.metadataCacheContext
        // Settings → Integrations → AniList: `anilist:` titles come straight from AniList,
        // before add-ons that also serve them.
        if AniListService.isAniListTitle(id), let aniListMeta = try await AniListService.metadata(id: id) {
            cacheMetadata(aniListMeta, requestedID: id, context: metadataContext)
            return aniListMeta
        }
        // Query the correct endpoint based on the caller-provided type. The
        // Details screen uses a fresh repository (empty cache) so this always
        // fetches the full /meta payload — real episodes and per-episode ratings.
        let isSeries = Self.isSeriesType(type) || cachedIsSeriesHint == true
        let isLive = Self.isLiveContentType(type)
        let metaType = isSeries ? "series" : "movie"
        var lastError: Error?
        var resolvedId = NuvioMeta.canonicalImdbID(from: id) ?? id

        // Map tmdb:123 → imdb when TMDB is configured so Cinemeta can resolve.
        if id.hasPrefix("tmdb:"),
           let tmdbNum = Int(id.dropFirst(5)) {
            if let cachedImdb = cachedMetadata(for: id)?.imdbId, cachedImdb.hasPrefix("tt") {
                resolvedId = cachedImdb
            } else if let cachedImdb = Self.cachedImdb(forTmdbId: tmdbNum, type: metaType) {
                resolvedId = cachedImdb
            } else if let imdb = await Self.resolveImdbFromTmdb(tmdbId: tmdbNum, type: metaType) {
                resolvedId = imdb
            } else if let cachedTitle = cachedMetadata(for: id)?.name, !cachedTitle.isEmpty {
                if let searchImdb = await Self.resolveImdbFromCinemetaSearch(title: cachedTitle, year: cachedMetadata(for: id)?.year, type: metaType) {
                    resolvedId = searchImdb
                    Self.cacheImdb(searchImdb, forTmdbId: tmdbNum, type: metaType)
                }
            }
        }

        // Same for simkl:123. Simkl's recommendation payload carries only its
        // own id, so the trade happens here — once, for the card the user
        // opened — instead of for every card in the More Like This row.
        if id.hasPrefix("simkl:"),
           let imdb = await SimklDetailsService.resolveImdbID(
               simklID: String(id.dropFirst(6)),
               type: metaType
           ) {
            resolvedId = imdb
        }

        if id.hasPrefix("trakt:") {
            let slug = String(id.dropFirst(6))
            if let cachedImdb = cachedMetadata(for: id)?.imdbId, cachedImdb.hasPrefix("tt") {
                resolvedId = cachedImdb
            } else if let imdb = await TraktDetailsService.resolveImdbFromSlug(slug, isSeries: isSeries) {
                resolvedId = imdb
            }
        }

        if id.hasPrefix("wetrakr:"),
           let token = WeTrakrRuntimeSession.authenticatedState()?.accessToken,
           !token.isEmpty {
            let wetrakrNum = String(id.dropFirst("wetrakr:".count))
            let clientID = WeTrakrConfig.clientID(in: ProfileSettings.current)
            if let resolved = await WeTrakrProgressService.resolveExternalID(
                wetrakrID: wetrakrNum,
                isSeries: isSeries,
                token: token,
                clientID: clientID
            ) {
                resolvedId = resolved
            }
        }

        let resolvedCanonicalImdbID = NuvioMeta.canonicalImdbID(from: resolvedId)

        let typesToTry: [String]
        if isLive {
            typesToTry = [type]
        } else if type.lowercased() == metaType {
            typesToTry = [type]
        } else if isSeries {
            typesToTry = [metaType, type]
        } else {
            typesToTry = [type, metaType]
        }

        // 1. Query configured metadata add-ons concurrently if any exist
        var addonURLs: [(url: URL, candidateType: String)] = []
        for candidateType in typesToTry {
            let addons = await configuredAddons(supporting: "meta", type: candidateType, id: resolvedId)
            for addon in addons {
                if let metaURL = addon.metaURL(type: candidateType, id: resolvedId) {
                    addonURLs.append((metaURL, candidateType))
                }
            }
        }

        if !addonURLs.isEmpty {
            let addonResult = await withTaskGroup(of: (Int, NuvioMeta?).self, returning: NuvioMeta?.self) { group in
                for (index, (metaURL, candidateType)) in addonURLs.enumerated() {
                    group.addTask { [self] in
                        do {
                            let response: CinemetaMetaResponse = try await self.fetch(metaURL)
                            return (index, response.meta.toMeta(fallbackType: candidateType))
                        } catch {
                            return (index, nil)
                        }
                    }
                }

                // A faster fallback must wait until the add-ons ahead of it have failed,
                // or—for series—until an add-on ahead of it returned no episodes.
                var results = [NuvioMeta?](repeating: nil, count: addonURLs.count)
                var finished = [Bool](repeating: false, count: addonURLs.count)
                var next = 0
                var partialSeriesMeta: NuvioMeta?
                for await (index, meta) in group {
                    results[index] = meta
                    finished[index] = true
                    while next < finished.count && finished[next] {
                        if let result = results[next] {
                            if Self.needsSeriesEpisodesFallback(result, isSeriesHint: isSeries) {
                                partialSeriesMeta = partialSeriesMeta ?? result
                            } else {
                                group.cancelAll()
                                if let partialSeriesMeta {
                                    return Self.mergeSeriesMetadata(primary: partialSeriesMeta, fallback: result)
                                }
                                return result
                            }
                        }
                        next += 1
                    }
                }
                return partialSeriesMeta
            }
            if let addonResult {
                var resolvedAddonResult = addonResult
                if !isLive,
                   Self.needsSeriesEpisodesFallback(resolvedAddonResult, isSeriesHint: isSeries),
                   Self.isCinemetaMetadataEnabled {
                    var fallbackImdbId = NuvioMeta.canonicalImdbID(from: resolvedAddonResult.imdbId ?? "")
                        ?? NuvioMeta.canonicalImdbID(from: resolvedAddonResult.id)
                        ?? resolvedCanonicalImdbID
                    if fallbackImdbId == nil,
                       id.hasPrefix("tmdb:"),
                       !resolvedAddonResult.name.isEmpty {
                        fallbackImdbId = await Self.resolveImdbFromCinemetaSearch(
                            title: resolvedAddonResult.name,
                            year: resolvedAddonResult.year,
                            type: metaType
                        )
                        if let fallbackImdbId, let tmdbNum = Int(id.dropFirst(5)) {
                            Self.cacheImdb(fallbackImdbId, forTmdbId: tmdbNum, type: metaType)
                        }
                    }
                    if let fallbackImdbId {
                        let seriesURL = baseURL
                            .appendingPathComponent("meta")
                            .appendingPathComponent("series")
                            .appendingPathComponent("\(fallbackImdbId).json")
                        if let seriesResponse: CinemetaMetaResponse = try? await fetch(seriesURL) {
                            let seriesMeta = seriesResponse.meta.toMeta(fallbackType: "series")
                            if seriesMeta.videos?.isEmpty == false {
                                resolvedAddonResult = Self.mergeSeriesMetadata(
                                    primary: resolvedAddonResult,
                                    fallback: seriesMeta
                                )
                            }
                        }
                    }
                }
                let localized = await TmdbDetailsService.localizedMetadata(for: resolvedAddonResult)
                cacheMetadata(localized, requestedID: id, context: metadataContext)
                return localized
            }
        }

        // 2. Query upstream Cinemeta if enabled
        if !isLive, Self.isCinemetaMetadataEnabled, let resolvedCanonicalImdbID {
            for candidateType in Self.cinemetaMetadataTypesToTry(
                primaryType: metaType,
                canonicalImdbID: resolvedCanonicalImdbID
            ) {
                do {
                    let url = baseURL
                        .appendingPathComponent("meta")
                        .appendingPathComponent(candidateType)
                        .appendingPathComponent("\(resolvedId).json")
                    let response: CinemetaMetaResponse = try await fetch(url)
                    let rawMeta = response.meta.toMeta(fallbackType: candidateType)

                    // If Cinemeta returns a movie record with 0 videos for an IMDb ID, but it
                    // has series markers or Cinemeta's series endpoint has episodes, adopt the
                    // real series metadata instead of getting trapped by the hollow movie stub.
                    let looksLikeSeries = rawMeta.isSeries
                        || Self.isSeriesType(rawMeta.type)
                        || isSeries
                        || (rawMeta.releaseInfo?.contains("–") == true || rawMeta.releaseInfo?.contains("-") == true)
                    if candidateType == "movie" && (rawMeta.videos?.isEmpty ?? true) && looksLikeSeries {
                        let seriesURL = baseURL
                            .appendingPathComponent("meta")
                            .appendingPathComponent("series")
                            .appendingPathComponent("\(resolvedId).json")
                        if let seriesResponse: CinemetaMetaResponse = try? await fetch(seriesURL),
                           let seriesVideos = seriesResponse.meta.videos, !seriesVideos.isEmpty {
                            let seriesMeta = await TmdbDetailsService.localizedMetadata(
                                for: seriesResponse.meta.toMeta(fallbackType: "series")
                            )
                            cacheMetadata(seriesMeta, requestedID: id, context: metadataContext)
                            return seriesMeta
                        }
                    }

                    let meta = await TmdbDetailsService.localizedMetadata(for: rawMeta)
                    var resolvedResult = meta
                    if resolvedResult.imdbId == nil {
                        resolvedResult = resolvedResult.withImdbId(resolvedCanonicalImdbID)
                    }
                    if resolvedResult.tmdbId == nil, id.hasPrefix("tmdb:"), let tmdbNum = Int(id.dropFirst(5)) {
                        resolvedResult = resolvedResult.withTmdbId(tmdbNum)
                    }
                    if let imdb = resolvedResult.imdbId, imdb.hasPrefix("tt"), id.hasPrefix("tmdb:"), let tmdbNum = Int(id.dropFirst(5)) {
                        Self.cacheImdb(imdb, forTmdbId: tmdbNum, type: metaType)
                    }
                    cacheMetadata(resolvedResult, requestedID: id, context: metadataContext)
                    return resolvedResult
                } catch {
                    lastError = error
                }
            }
        }

        // If no /meta endpoint returned a response, check if the item was already cached from a catalog
        if let cached = cachedMetadata(for: id) ?? cachedMetadata(for: resolvedId) {
            var localized = await TmdbDetailsService.localizedMetadata(for: cached)
            if localized.imdbId == nil, let resolvedCanonicalImdbID {
                localized = localized.withImdbId(resolvedCanonicalImdbID)
            }
            if localized.tmdbId == nil, id.hasPrefix("tmdb:"), let tmdbNum = Int(id.dropFirst(5)) {
                localized = localized.withTmdbId(tmdbNum)
            }
            if let imdb = localized.imdbId, imdb.hasPrefix("tt"), id.hasPrefix("tmdb:"), let tmdbNum = Int(id.dropFirst(5)) {
                Self.cacheImdb(imdb, forTmdbId: tmdbNum, type: metaType)
            }
            cacheMetadata(localized, requestedID: id, context: metadataContext, markAsFull: false)
            return localized
        }

        // For Live TV / channel items or non-IMDb streams where the add-on provides streams
        // but no dedicated /meta endpoint, or when Cinemeta is down/disabled, synthesize fallback
        // NuvioMeta so details and playback can proceed instead of failing.
        let fallbackMeta = NuvioMeta(
            id: id,
            name: Self.fallbackTitle(forId: id),
            description: nil,
            posterUrl: resolvedId.hasPrefix("tt") ? "https://images.metahub.space/poster/small/\(resolvedId)/img" : nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: resolvedId.hasPrefix("tt") ? resolvedId : nil,
            tmdbId: id.hasPrefix("tmdb:") ? Int(id.dropFirst(5)) : nil,
            type: type,
            year: nil,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            status: nil,
            videos: nil,
            trailerYtIds: nil,
            externalRatings: nil
        )
        let enrichedFallback = await TmdbDetailsService.localizedMetadata(for: fallbackMeta)
        if enrichedFallback.name != Self.fallbackTitle(forId: id) || isLive || !resolvedId.hasPrefix("tt") {
            cacheMetadata(enrichedFallback, requestedID: id, context: metadataContext, markAsFull: false)
            return enrichedFallback
        }

        throw lastError ?? URLError(.badServerResponse)
    }

    private static func needsSeriesEpisodesFallback(_ meta: NuvioMeta, isSeriesHint: Bool) -> Bool {
        (isSeriesHint || meta.isSeries || isSeriesType(meta.type)) && (meta.videos?.isEmpty ?? true)
    }

    private static func mergeSeriesMetadata(primary: NuvioMeta, fallback: NuvioMeta) -> NuvioMeta {
        let merged = primary.enrichingMissingMetadata(from: fallback)
        if merged.videos?.isEmpty == false && !NuvioMeta.isSeriesType(merged.type) {
            return merged.withVideos(merged.videos)
        }
        return merged
    }

    static func cinemetaMetadataTypesToTry(primaryType: String, canonicalImdbID: String?) -> [String] {
        guard let canonicalImdbID,
              NuvioMeta.canonicalImdbID(from: canonicalImdbID) != nil else {
            return [primaryType]
        }

        let normalizedType = primaryType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalizedType {
        case "series": return ["series", "movie"]
        case "movie": return ["movie", "series"]
        default: return [primaryType]
        }
    }

    private static var tmdbToImdbCache: [String: String] = [:]
    private static let tmdbToImdbLock = NSLock()
    private static var titleToImdbCache: [String: String] = [:]
    private static let titleToImdbLock = NSLock()

    static func cachedImdb(forTmdbId tmdbId: Int, type: String) -> String? {
        tmdbToImdbLock.lock()
        defer { tmdbToImdbLock.unlock() }
        return tmdbToImdbCache["\(tmdbId):\(type)"]
    }

    static func cacheImdb(_ imdbId: String, forTmdbId tmdbId: Int, type: String) {
        tmdbToImdbLock.lock()
        defer { tmdbToImdbLock.unlock() }
        tmdbToImdbCache["\(tmdbId):\(type)"] = imdbId
    }

    private static func cachedImdb(forTitleKey key: String) -> String? {
        titleToImdbLock.lock()
        defer { titleToImdbLock.unlock() }
        return titleToImdbCache[key]
    }

    private static func cacheImdb(_ imdbId: String, forTitleKey key: String) {
        titleToImdbLock.lock()
        defer { titleToImdbLock.unlock() }
        if titleToImdbCache.count > 256 {
            titleToImdbCache.removeAll()
        }
        titleToImdbCache[key] = imdbId
    }

    /// Best-effort TMDB external_ids lookup so More Like This / production
    /// browse cards that only have `tmdb:` ids can still open in Cinemeta.
    static func resolveImdbFromTmdb(tmdbId: Int, type: String) async -> String? {
        let primaryMedia = isSeriesType(type) ? "tv" : "movie"
        if let cached = cachedImdb(forTmdbId: tmdbId, type: primaryMedia) {
            return cached
        }
        let apiKey: String = {
            if let key = TmdbDetailsService.resolvedApiKey(in: ProfileSettings.current), !key.isEmpty {
                return key
            }
            if let key = TmdbDetailsService.currentApiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                return key
            }
            return ""
        }()
        // A TMDB-backed collection is an explicit source choice, independent
        // of whether optional Details enrichment is enabled.
        if !apiKey.isEmpty {
            let fallbackMedia = primaryMedia == "tv" ? "movie" : "tv"
            for media in [primaryMedia, fallbackMedia] {
                var components = URLComponents(string: "https://api.themoviedb.org/3/\(media)/\(tmdbId)/external_ids")!
                components.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
                guard let url = components.url,
                      let (data, response) = try? await Self.networkSession.data(from: url),
                      let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let imdb = json["imdb_id"] as? String,
                      imdb.hasPrefix("tt") else {
                    continue
                }
                cacheImdb(imdb, forTmdbId: tmdbId, type: primaryMedia)
                return imdb
            }
        }
        if let imdb = await TraktDetailsService.resolveImdbID(tmdbId: tmdbId, isSeries: isSeriesType(type)) {
            cacheImdb(imdb, forTmdbId: tmdbId, type: primaryMedia)
            return imdb
        }
        return nil
    }

    static func resolveImdbFromCinemetaSearch(title: String, year: Int?, type: String) async -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let url = try? StremioCatalogURLBuilder.url(
            baseURL: URL(string: "https://v3-cinemeta.strem.io")!,
            type: type,
            catalogId: "top",
            skip: nil,
            search: trimmed,
            genre: nil
        ) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.setValue("Mozilla/5.0 (AppleTV; tvOS 18.0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await networkSession.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let catalog = try? JSONDecoder().decode(CinemetaCatalogResponse.self, from: data) else {
            return nil
        }
        let cleanTitle = trimmed.lowercased()
        let metas = catalog.metas.map { $0.toMeta(fallbackType: type) }
        for item in metas {
            let itemImdb = item.imdbId ?? (item.id.hasPrefix("tt") ? item.id : nil)
            guard let canonicalImdb = itemImdb.flatMap(NuvioMeta.canonicalImdbID(from:)) else { continue }
            let itemTitle = item.name.lowercased()
            if itemTitle == cleanTitle {
                if let year, let itemYear = item.year {
                    if abs(itemYear - year) <= 1 {
                        return canonicalImdb
                    }
                } else {
                    return canonicalImdb
                }
            }
        }
        return metas.compactMap { $0.imdbId.flatMap(NuvioMeta.canonicalImdbID(from:)) ?? NuvioMeta.canonicalImdbID(from: $0.id) }.first
    }

    /// Strict title/year/type Cinemeta lookup used for fallback subtitle
    /// resolution on library, server, and cloud files that lack an IMDb id.
    static func resolveBestImdbFromCinemetaSearch(
        title: String,
        year: Int?,
        isSeries: Bool
    ) async -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !Task.isCancelled else { return nil }
        let mediaType = isSeries ? "series" : "movie"
        let cacheKey = "\(mediaType)|\(SMBLibraryResolver.normalizeTitle(trimmed))|\(year ?? -1)"
        if let cached = cachedImdb(forTitleKey: cacheKey) {
            return cached
        }
        guard let url = try? StremioCatalogURLBuilder.url(
            baseURL: URL(string: "https://v3-cinemeta.strem.io")!,
            type: mediaType,
            catalogId: "top",
            skip: nil,
            search: trimmed,
            genre: nil
        ) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue("Mozilla/5.0 (AppleTV; tvOS 18.0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await networkSession.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let catalog = try? JSONDecoder().decode(CinemetaCatalogResponse.self, from: data) else {
            return nil
        }
        let candidates = catalog.metas.map { $0.toMeta(fallbackType: mediaType) }
        guard let matched = bestScoredImdbMatch(in: candidates, title: trimmed, year: year, isSeries: isSeries) else {
            return nil
        }
        cacheImdb(matched, forTitleKey: cacheKey)
        return matched
    }

    static func bestScoredImdbMatch(
        in candidates: [NuvioMeta],
        title: String,
        year: Int?,
        isSeries: Bool
    ) -> String? {
        let query = SMBLibraryResolver.QueryKey(title: title, year: year, isSeries: isSeries)
        let scored = candidates
            .compactMap { meta -> (imdb: String, score: Int)? in
                let rawImdb = meta.imdbId ?? meta.id
                guard let imdb = NuvioMeta.canonicalImdbID(from: rawImdb) else { return nil }
                return (imdb, SMBLibraryResolver.score(meta: meta, query: query))
            }
            .max { $0.score < $1.score }
        guard let matched = scored, matched.score >= SMBLibraryResolver.minimumScore else {
            return nil
        }
        return matched.imdb
    }

    private static func isSeriesType(_ type: String) -> Bool {
        NuvioMeta.isSeriesType(type)
    }

    static func isLiveContentType(_ type: String) -> Bool {
        switch type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "channel", "channels", "live", "livetv", "live-tv", "live_tv", "iptv", "radio", "sports", "sport", "stream", "streams", "event", "events", "broadcast", "feed":
            return true
        default:
            return false
        }
    }

    static func fallbackTitle(forId id: String) -> String {
        var title = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colonIndex = title.lastIndex(of: ":") {
            title = String(title[title.index(after: colonIndex)...])
        }
        if title.lowercased().hasPrefix("usatv_") {
            title = String(title.dropFirst("usatv_".count))
        } else if title.lowercased().hasPrefix("iptv_") {
            title = String(title.dropFirst("iptv_".count))
        } else if title.lowercased().hasPrefix("channel_") {
            title = String(title.dropFirst("channel_".count))
        }
        title = title.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { return id }
        let words = title.split(separator: " ")
        return words.map { word -> String in
            let lower = word.lowercased()
            if ["hd", "sd", "4k", "uhd", "tv", "fhd", "usa", "uk", "espn", "cnn", "hbo", "bbc", "tnt", "tbs", "cbs", "nbc", "abc", "fox"].contains(lower) {
                return word.uppercased()
            }
            return word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    /// Every enabled manifest URL — the manually entered one plus the list synced
    /// from the account — deduplicated in priority order.
    static var configuredStreamAddonManifestURLs: [URL] {
        configuredStreamAddonManifestURLs(in: ProfileSettings.current)
    }

    static func configuredStreamAddonManifestURLs(in defaults: UserDefaults) -> [URL] {
        let preferences = configuredStreamAddonPreferences(in: defaults)
        let installed = preferences.compactMap { preference -> URL? in
            guard preference.enabled else { return nil }
            return normalizedManifestURL(from: preference.url)
        }
        // Plugins with catalogs, metadata or ratings act as add-ons that exist
        // only on this Apple TV, and the AIOStreams addon
        // running on it; never part of the synced add-on list.
        let plugins = PluginAddonRegistry.shared.manifestURLs
        let aio = AIOStreamsHost.aioAddonURLs(besides: installed)
        // The AIOStreams addon at the place it was moved to in Settings → Add-ons;
        // never moved, after everything as before.
        if !aio.isEmpty,
           let index = AIOStreamsHost.addonInsertionIndex(
               installed: installed,
               configured: preferences.compactMap { normalizedManifestURL(from: $0.url) },
               placedBefore: AIOStreamsHost.addonPlacedBefore(in: defaults)
           ) {
            var ordered = installed
            ordered.insert(contentsOf: aio, at: index)
            return ordered + plugins
        }
        return installed + plugins + aio
    }

    static func configuredStreamAddonPreferences(in defaults: UserDefaults = ProfileSettings.current) -> [StreamAddonPreference] {
        var preferences: [StreamAddonPreference] = []
        if let json = defaults.string(forKey: SettingsKey.streamAddonManifestStates),
           let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([StreamAddonPreference].self, from: data) {
            preferences.append(contentsOf: decoded)
        }
        preferences.append(contentsOf: legacyStreamAddonURLs(in: defaults).map {
            StreamAddonPreference(url: $0.absoluteString, enabled: true)
        })
        return normalizedPreferences(preferences)
    }

    /// Full ordered add-on state for Settings. The legacy URL fields are still
    /// merged in so manually pasted add-ons appear even before a state blob exists.
    static var configuredStreamAddonPreferences: [StreamAddonPreference] {
        configuredStreamAddonPreferences(in: ProfileSettings.current)
    }

    static func setConfiguredStreamAddonPreferences(
        _ preferences: [StreamAddonPreference],
        in defaults: UserDefaults = ProfileSettings.current,
        knownManifestIDs: [String: String] = [:],
        profileID: String? = nil,
        isLocalEdit: Bool = true
    ) {
        if let profileID {
            defaults.set(profileID, forKey: "nuvio.tv.profile.settings.profileID")
        }
        let previous = configuredStreamAddonPreferences(in: defaults)
        let normalized = normalizedPreferences(preferences)
        let enabledURLs = normalized
            .filter(\.enabled)
            .map(\.url)

        if let data = try? JSONEncoder().encode(normalized),
           let json = String(data: data, encoding: .utf8) {
            defaults.set(json, forKey: SettingsKey.streamAddonManifestStates)
        } else {
            defaults.removeObject(forKey: SettingsKey.streamAddonManifestStates)
        }
        defaults.set(enabledURLs.first ?? "", forKey: SettingsKey.streamAddonManifestURL)
        defaults.set(enabledURLs.joined(separator: "\n"), forKey: SettingsKey.streamAddonManifestURLs)
        AddonCatalogRemovalStore.update(
            previous: previous, current: normalized,
            knownManifestIDs: knownManifestIDs, in: defaults, isLocalEdit: isLocalEdit
        )
        if previous != normalized {
            NotificationCenter.default.post(name: TrackingAddonService.configurationDidChangeNotification, object: nil)
        }
    }

    private static func legacyStreamAddonURLs(in defaults: UserDefaults) -> [URL] {
        var rawValues = defaults
            .string(forKey: SettingsKey.streamAddonManifestURLs)?
            .components(separatedBy: .newlines) ?? []

        if let single = defaults.string(forKey: SettingsKey.streamAddonManifestURL),
           !single.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rawValues.insert(single, at: 0)
        }

        return normalizedURLs(from: rawValues)
    }

    private static func normalizedPreferences(_ preferences: [StreamAddonPreference]) -> [StreamAddonPreference] {
        var seen: [String: StreamAddonPreference] = [:]
        var orderedKeys: [String] = []
        for preference in preferences {
            guard let url = normalizedManifestURL(from: preference.url) else { continue }
            let key = url.absoluteString
            if let existing = seen[key] {
                let mergedName = (existing.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? existing.name
                    : preference.name
                seen[key] = StreamAddonPreference(url: key, enabled: existing.enabled, name: mergedName)
            } else {
                seen[key] = StreamAddonPreference(url: key, enabled: preference.enabled, name: preference.name)
                orderedKeys.append(key)
            }
        }
        return orderedKeys.compactMap { seen[$0] }
    }

    private static func normalizedURLs(from rawValues: [String]) -> [URL] {
        var seen: Set<String> = []
        return rawValues.compactMap { rawValue -> URL? in
            guard let url = normalizedManifestURL(from: rawValue) else { return nil }
            guard seen.insert(url.absoluteString).inserted else { return nil }
            return url
        }
    }

    private func configuredAddons(supporting resource: String, type: String, id: String) async -> [StremioStreamAddon] {
        let urls = Self.configuredStreamAddonManifestURLs
        // Load missing manifests concurrently so a slow host cannot serialize
        // compatibility checks for every other add-on.
        await withTaskGroup(of: Void.self) { group in
            for manifestURL in urls {
                group.addTask { _ = await self.manifest(for: manifestURL) }
            }
        }

        var addons: [StremioStreamAddon] = []
        for manifestURL in urls {
            guard let manifest = await manifest(for: manifestURL),
                  manifest.supportsResource(resource, type: type, id: id) else { continue }
            addons.append(
                StremioStreamAddon(
                    name: Self.streamAddonDisplayName(for: manifestURL, manifestName: manifest.displayName),
                    manifestURL: manifestURL
                )
            )
        }
        return addons
    }

    static func normalizedManifestURL(from rawValue: String) -> URL? {
        var normalizedValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedValue.isEmpty else { return nil }

        if normalizedValue.lowercased().hasPrefix("stremio://") {
            normalizedValue = "https://\(String(normalizedValue.dropFirst("stremio://".count)))"
        } else if !normalizedValue.contains("://") {
            normalizedValue = "https://\(normalizedValue)"
        }

        guard let url = URL(string: normalizedValue),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil else {
            return nil
        }

        if url.lastPathComponent.lowercased().hasSuffix(".json") {
            return url
        }
        return url.appendingPathComponent("manifest.json")
    }

    static func streamAddonName(for manifestURL: URL) -> String {
        guard let host = manifestURL.host?.replacingOccurrences(of: "www.", with: ""),
              !host.isEmpty else {
            return "Custom Stream Add-on"
        }
        if host.localizedCaseInsensitiveContains("aiostreams") {
            return "AIOStreams"
        }
        return host
    }

    static func streamAddonDisplayName(
        for manifestURL: URL,
        manifestName: String? = nil,
        in defaults: UserDefaults = ProfileSettings.current
    ) -> String {
        let preferences = configuredStreamAddonPreferences(in: defaults)
        if let customName = preferences.first(where: {
            normalizedManifestURL(from: $0.url)?.absoluteString == manifestURL.absoluteString
        })?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !customName.isEmpty {
            return customName
        }
        if let manifestName = manifestName?.trimmingCharacters(in: .whitespacesAndNewlines), !manifestName.isEmpty {
            return manifestName
        }
        return streamAddonName(for: manifestURL)
    }

    func getStreams(id: String, type: String) async throws -> [NuvioStream] {
        // Shared discovery: request-key cache, per-add-on groups, timeouts.
        // Does not use the Big Buck Bunny sample fallback.
        await StreamsRepository.shared.collectStreams(type: type, videoId: id)
    }

    func streamsProgressively(id: String, type: String) -> AsyncStream<[NuvioStream]> {
        streamsProgressively(
            id: id,
            type: type,
            finishAfterStreamResults: false
        )
    }

    /// Source pickers do not need to wait for the shared discovery job's
    /// subtitle decoration phase. They can consume the stream list as each
    /// add-on responds and finish once every stream group has settled.
    func streamsProgressively(
        id: String,
        type: String,
        finishAfterStreamResults: Bool,
        forceRefresh: Bool = false,
        ignoresStoredAnswers: Bool = false
    ) -> AsyncStream<[NuvioStream]> {
        // Bridge shared discovery into a progressive flat list for callers that
        // still observe AsyncStream. Observation cancel must NOT cancel the
        // shared job (returning from playback reuses it).
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { @MainActor in
                let se = StreamsRepository.seasonEpisode(fromVideoId: id)
                let key = StreamsRepository.requestKey(
                    type: type,
                    videoId: id,
                    season: se.season,
                    episode: se.episode
                )
                StreamsRepository.shared.load(
                    type: type,
                    videoId: id,
                    season: se.season,
                    episode: se.episode,
                    forceRefresh: forceRefresh,
                    ignoresStoredAnswers: ignoresStoredAnswers
                )

                var lastCount = -1
                var lastLoading = true
                while !Task.isCancelled {
                    let snapshot = StreamsRepository.shared.state
                    guard snapshot.requestKey == key || snapshot.requestKey == nil else {
                        // A different title/episode took over; stop bridging.
                        break
                    }
                    if snapshot.hasResolvedTargets {
                        let streams = snapshot.allStreams
                        if streams.count != lastCount || snapshot.isAnyLoading != lastLoading {
                            lastCount = streams.count
                            lastLoading = snapshot.isAnyLoading
                            continuation.yield(streams)
                        }
                        let streamResultsResolved = snapshot.hasResolvedTargets
                            && !snapshot.groups.contains(where: \.isLoading)
                        if (finishAfterStreamResults && streamResultsResolved) || !snapshot.isAnyLoading {
                            break
                        }
                    }
                    try? await Task.sleep(nanoseconds: 80_000_000)
                }
                continuation.finish()
            }
            // Intentionally do not cancel StreamsRepository — only end observation.
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func subtitlesProgressively(
        id: String,
        type: String,
        videoHash: String? = nil,
        videoSize: Int64? = nil,
        filename: String? = nil
    ) -> AsyncStream<[NuvioSubtitle]> {
        subtitlesProgressively(
            id: id,
            type: type,
            videoHash: videoHash,
            videoSize: videoSize,
            filename: filename,
            context: nil
        )
    }

    func subtitlesProgressively(
        id: String,
        type: String,
        videoHash: String? = nil,
        videoSize: Int64? = nil,
        filename: String? = nil,
        context: SubtitleLookupContext? = nil
    ) -> AsyncStream<[NuvioSubtitle]> {
        let hasExtras = (videoHash != nil && !videoHash!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || (videoSize != nil && videoSize! > 0)
            || (filename != nil && !filename!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                let candidateURLs = Self.deduplicatedURLs(Self.configuredStreamAddonManifestURLs)
                let manifests = await self.loadManifestsConcurrently(urls: candidateURLs)
                guard !Task.isCancelled else {
                    continuation.finish()
                    return
                }

                let plan = await SubtitleLookupResolver.resolvePlan(
                    id: id,
                    type: type,
                    filename: filename,
                    context: context,
                    manifests: candidateURLs.compactMap { manifests[$0] }
                )
                guard !Task.isCancelled else {
                    continuation.finish()
                    return
                }

                let subtitleType = plan.subtitleType
                let addons = Self.subtitleAddons(
                    for: plan,
                    manifestURLs: candidateURLs,
                    manifests: manifests,
                    allowSyntheticExtrasFallback: hasExtras
                )
                let pluginProviders: [PluginScraperRecord]
                let pluginQuery: PluginSubtitleDiscovery.Query?
                if let pluginVideoID = plan.pluginVideoID {
                    let query = PluginSubtitleDiscovery.Query(
                        type: subtitleType,
                        videoID: pluginVideoID,
                        videoHash: videoHash,
                        videoSize: videoSize,
                        filename: filename
                    )
                    pluginQuery = query
                    pluginProviders = await PluginSubtitleDiscovery.providers(for: query)
                } else {
                    pluginQuery = nil
                    pluginProviders = []
                }
                // Answers by position: the add-ons in their order (two lookups each), then the plugins.
                var batches: [Int: [NuvioSubtitle]] = [:]
                let pluginPosition = addons.count * 2

                await withTaskGroup(of: (Int, [NuvioSubtitle]).self) { group in
                    // Subtitle plugins (Settings → Plugins) beside the add-ons.
                    if let pluginQuery {
                        for (offset, provider) in pluginProviders.enumerated() {
                            group.addTask { (pluginPosition + offset, await PluginSubtitleDiscovery.subtitles(from: provider, query: pluginQuery)) }
                        }
                    }

                    for (offset, entry) in addons.enumerated() {
                        // 1. Fast base ID-query endpoint (instant cache response < 300ms)
                        if let baseURL = entry.addon.subtitleURL(type: subtitleType, id: entry.requestID) {
                            let name = entry.addon.name
                            group.addTask { (offset * 2, await Self.fetchSubtitles(from: baseURL, source: name)) }
                        }

                        // 2. If videoHash / videoSize / filename extras are present, query the extra endpoint in parallel
                        if hasExtras, let extraURL = entry.addon.subtitleURL(
                            type: subtitleType,
                            id: entry.requestID,
                            videoHash: videoHash,
                            videoSize: videoSize,
                            filename: filename
                        ), extraURL != entry.addon.subtitleURL(type: subtitleType, id: entry.requestID) {
                            let name = entry.addon.name
                            group.addTask { (offset * 2 + 1, await Self.fetchSubtitles(from: extraURL, source: name)) }
                        }
                    }

                    for await (position, subtitles) in group {
                        guard !Task.isCancelled else { break }
                        // Merged in that order, not the order the answers come in.
                        batches[position] = subtitles
                        continuation.yield(batches.keys.sorted().reduce([]) { Self.mergedSubtitles($0, batches[$1] ?? []) })
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func fetchSubtitles(from url: URL, source: String) async -> [NuvioSubtitle] {
        await AIOStreamsHost.waitWhileWaking(for: url)
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            request.setValue("Mozilla/5.0 (AppleTV; tvOS 18.0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await (networkSessionOverrideForTesting ?? .shared).data(for: request)
            guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else { return [] }
            let decoded = try JSONDecoder().decode(StremioSubtitleResponse.self, from: data)
            return (decoded.subtitles ?? []).compactMap { $0.toNuvioSubtitle(source: source) }
        } catch {
            print("Failed to load subtitles from \(source): \(error.localizedDescription)")
            return []
        }
    }

    private func loadManifestsConcurrently(urls: [URL]) async -> [URL: AddonManifest] {
        guard !urls.isEmpty else { return [:] }
        return await withTaskGroup(of: (URL, AddonManifest?).self) { group in
            for url in urls {
                group.addTask {
                    let manifest = await self.manifest(for: url)
                    return (url, manifest)
                }
            }
            var result: [URL: AddonManifest] = [:]
            for await (url, manifest) in group {
                if let manifest {
                    result[url] = manifest
                }
            }
            return result
        }
    }

    private func loadSearchManifestsWithinDeadline(urls: [URL], seconds: TimeInterval) async -> [URL: AddonManifest] {
        guard !urls.isEmpty, !Task.isCancelled else { return [:] }
        let collector = SearchManifestLoadCollector(expectedCount: urls.count)
        let loads = urls.map { url in
            Task {
                let manifest = await self.manifest(for: url)
                collector.record(manifest, for: url)
            }
        }
        let timeout = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            collector.finish()
        }
        let manifests = await withTaskCancellationHandler {
            await collector.wait()
        } onCancel: {
            loads.forEach { $0.cancel() }
            collector.finish()
        }
        timeout.cancel()
        loads.forEach { $0.cancel() }
        return manifests
    }

    private static func deduplicatedURLs(_ urls: [URL]) -> [URL] {
        var seen: Set<URL> = []
        return urls.filter { seen.insert($0).inserted }
    }

    private static func subtitleAddons(
        for plan: SubtitleQueryPlan,
        manifestURLs: [URL],
        manifests: [URL: AddonManifest],
        allowSyntheticExtrasFallback: Bool
    ) -> [(addon: StremioSubtitleAddon, requestID: String)] {
        var addons: [(StremioSubtitleAddon, String)] = []
        for manifestURL in manifestURLs {
            guard let manifest = manifests[manifestURL],
                  let requestID = plan.requestID(
                    for: manifest,
                    allowSyntheticExtrasFallback: allowSyntheticExtrasFallback
                  ) else { continue }
            addons.append((
                StremioSubtitleAddon(
                    name: streamAddonDisplayName(for: manifestURL, manifestName: manifest.displayName),
                    manifestURL: manifestURL
                ),
                requestID
            ))
        }
        return addons
    }

    /// Enabled installed add-ons whose manifest advertises the Stremio `subtitles` resource.
    func configuredSubtitleAddons(id: String, type: String,
                                  manifestURLs: [URL]? = nil) async -> [StremioSubtitleAddon] {
        let subtitleType = Self.isSeriesType(type) ? "series" : "movie"
        var addons: [StremioSubtitleAddon] = []
        var seenURLs: Set<URL> = []
        let candidateURLs = (manifestURLs ?? Self.configuredStreamAddonManifestURLs)
            .filter { seenURLs.insert($0).inserted }

        let manifests = await loadManifestsConcurrently(urls: candidateURLs)
        for manifestURL in candidateURLs {
            guard let manifest = manifests[manifestURL],
                  manifest.supportsResource("subtitles", type: subtitleType, id: id) else { continue }
            addons.append(
                StremioSubtitleAddon(
                    name: Self.streamAddonDisplayName(for: manifestURL, manifestName: manifest.displayName),
                    manifestURL: manifestURL
                )
            )
        }
        return addons
    }

    private func fetchSubtitleAddons(
        id: String,
        type: String,
        addons: [StremioSubtitleAddon],
        videoHash: String? = nil,
        videoSize: Int64? = nil,
        filename: String? = nil
    ) async -> [NuvioSubtitle] {
        let subtitleType = Self.isSeriesType(type) ? "series" : "movie"
        var subtitles: [NuvioSubtitle] = []

        for addon in addons {
            guard let subtitleURL = addon.subtitleURL(
                type: subtitleType,
                id: id,
                videoHash: videoHash,
                videoSize: videoSize,
                filename: filename
            ) else { continue }
            do {
                let response: StremioSubtitleResponse = try await fetch(subtitleURL)
                subtitles += (response.subtitles ?? []).compactMap { $0.toNuvioSubtitle(source: addon.name) }
            } catch {
                print("Failed to load subtitles from \(addon.name): \(error.localizedDescription)")
            }
        }

        return Self.uniqueSubtitles(subtitles)
    }

    private static func mergedSubtitles(_ lhs: [NuvioSubtitle], _ rhs: [NuvioSubtitle]) -> [NuvioSubtitle] {
        var result = lhs
        var indexByURL: [String: Int] = [:]
        for (index, sub) in result.enumerated() {
            indexByURL[sub.url] = index
        }
        for sub in rhs {
            if let index = indexByURL[sub.url] {
                // An add-on's second answer updates its own entry; an earlier add-on's entry is kept.
                if result[index].source == sub.source {
                    result[index] = sub
                }
            } else {
                indexByURL[sub.url] = result.count
                result.append(sub)
            }
        }
        return result
    }

    private static func uniqueSubtitles(_ subtitles: [NuvioSubtitle]) -> [NuvioSubtitle] {
        var seen: Set<String> = []
        return subtitles.filter { subtitle in
            seen.insert(subtitle.url).inserted
        }
    }

    func search(query: String) async throws -> [NuvioMeta] {
        try await searchWithOutcome(query: query).results
    }

    func searchWithOutcome(query: String) async throws -> CatalogSearchOutcome {
        var finalOutcome: CatalogSearchOutcome?
        for try await progress in searchProgressively(query: query) where progress.isFinal {
            finalOutcome = CatalogSearchOutcome(
                results: progress.results,
                isComplete: progress.isComplete,
                reason: progress.reason
            )
        }
        return finalOutcome ?? CatalogSearchOutcome(results: [], isComplete: false)
    }

    private func fetchSearchTargetWithTimeout(
        baseURL: URL,
        type: String,
        catalogId: String,
        query: String,
        isAddon: Bool
    ) async -> (items: [NuvioMeta], succeeded: Bool) {
        guard !Task.isCancelled else { return ([], false) }
        do {
            let items: [NuvioMeta] = try await withThrowingTaskGroup(of: [NuvioMeta].self) { fetchGroup in
                fetchGroup.addTask {
                    try await self.fetchCatalog(
                        sourceBaseURL: baseURL,
                        type: type,
                        catalogId: catalogId,
                        skip: nil,
                        search: query,
                        genre: nil
                    )
                }
                fetchGroup.addTask {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                    try Task.checkCancellation()
                    throw URLError(.timedOut)
                }
                guard let first = try await fetchGroup.next() else { return [] }
                fetchGroup.cancelAll()
                return first
            }
            let tagged = isAddon ? items.map { $0.withIsFromAddon(true) } : items
            return (tagged, true)
        } catch {
            return ([], false)
        }
    }

    func searchProgressively(query: String) -> AsyncThrowingStream<CatalogSearchProgress, Error> {
        enum SearchProgressEvent: @unchecked Sendable {
            case aniList(AniListService.SearchResult)
            case iptvVOD([NuvioMeta])
            case manifestResolved(advertisedCatalogs: Int, searchCapableCatalogs: Int)
            case manifestFailed
            case target(addonRank: Int, catalogIndex: Int, items: [NuvioMeta], succeeded: Bool)
        }

        struct SearchSlotKey: Hashable, Comparable {
            let addonRank: Int
            let catalogIndex: Int

            static func < (lhs: SearchSlotKey, rhs: SearchSlotKey) -> Bool {
                if lhs.addonRank != rhs.addonRank {
                    return lhs.addonRank < rhs.addonRank
                }
                return lhs.catalogIndex < rhs.catalogIndex
            }
        }

        let metadataContext = Self.metadataCacheContext
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AsyncThrowingStream { continuation in
                continuation.yield(CatalogSearchProgress(results: [], isFinal: true, isComplete: true))
                continuation.finish()
            }
        }

        let builtInCinemetaManifestURL = baseURL.appendingPathComponent("manifest.json")
        let candidateURLs = Self.configuredStreamAddonManifestURLs.filter {
            $0.absoluteString.caseInsensitiveCompare(builtInCinemetaManifestURL.absoluteString) != .orderedSame
        }
        let cinemetaVisible = Self.isCinemetaEnabled
        let cinemetaBaseURL = baseURL
        let configuredManifestCount = candidateURLs.count
        let activeProfileID = ProfileSettings.activeProfileID ?? "default"

        return AsyncThrowingStream { continuation in
            let (events, eventContinuation) = AsyncStream<SearchProgressEvent>.makeStream()

            let producer = Task {
                await withTaskGroup(of: Void.self) { group in
                    // Settings → Integrations → AniList: anime straight from AniList, beside the add-ons.
                    group.addTask {
                        let aniList = await AniListService.search(trimmed)
                        guard !Task.isCancelled else { return }
                        eventContinuation.yield(.aniList(aniList))
                    }

                    // IPTV Portal VOD (Movies & Series) from configured Xtream / Stalker sources.
                    group.addTask {
                        let vodItems = await IPTVVODLibraryIndex.shared.searchCatalog(
                            query: trimmed,
                            profileID: activeProfileID
                        )
                        guard !Task.isCancelled else { return }
                        eventContinuation.yield(.iptvVOD(vodItems))
                    }

                    // Built-in Cinemeta searches immediately without waiting for add-on manifests.
                    if cinemetaVisible {
                        for (idx, type) in ["movie", "series"].enumerated() {
                            group.addTask {
                                let result = await self.fetchSearchTargetWithTimeout(
                                    baseURL: cinemetaBaseURL,
                                    type: type,
                                    catalogId: "top",
                                    query: trimmed,
                                    isAddon: false
                                )
                                guard !Task.isCancelled else { return }
                                eventContinuation.yield(
                                    .target(addonRank: 0, catalogIndex: idx, items: result.items, succeeded: result.succeeded)
                                )
                            }
                        }
                    }

                    // Discover each add-on's search-capable catalogs independently with a 2.5s manifest deadline
                    // so fast add-ons start and return results without waiting for slow/offline add-ons.
                    for (addonIdx, manifestURL) in candidateURLs.enumerated() {
                        group.addTask {
                            guard !Task.isCancelled else { return }
                            let manifests = await self.loadSearchManifestsWithinDeadline(urls: [manifestURL], seconds: 2.5)
                            guard !Task.isCancelled else { return }
                            guard let manifest = manifests[manifestURL] else {
                                eventContinuation.yield(.manifestFailed)
                                return
                            }

                            let sourceBaseURL = manifestURL.lastPathComponent.lowercased() == "manifest.json"
                                ? manifestURL.deletingLastPathComponent()
                                : manifestURL
                            let catalogs = manifest.catalogs ?? []
                            let searchCatalogs = catalogs.filter(\.supportsSearch)
                            eventContinuation.yield(
                                .manifestResolved(
                                    advertisedCatalogs: catalogs.count,
                                    searchCapableCatalogs: searchCatalogs.count
                                )
                            )

                            guard !searchCatalogs.isEmpty else { return }
                            await withTaskGroup(of: Void.self) { catalogGroup in
                                for (catIdx, catalog) in searchCatalogs.enumerated() {
                                    catalogGroup.addTask {
                                        let result = await self.fetchSearchTargetWithTimeout(
                                            baseURL: sourceBaseURL,
                                            type: catalog.type,
                                            catalogId: catalog.id,
                                            query: trimmed,
                                            isAddon: true
                                        )
                                        guard !Task.isCancelled else { return }
                                        eventContinuation.yield(
                                            .target(
                                                addonRank: addonIdx + 1,
                                                catalogIndex: catIdx,
                                                items: result.items,
                                                succeeded: result.succeeded
                                            )
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
                eventContinuation.finish()
            }

            let consumer = Task {
                var itemsBySlot: [SearchSlotKey: [NuvioMeta]] = [:]
                var aniListResults = AniListService.SearchResult.empty
                var iptvVODResults: [NuvioMeta] = []
                var decodedManifestCount = 0
                var decodedAddonSourceCount = 0
                var missingManifestCount = 0
                var advertisedCatalogCount = 0
                var searchCapableCatalogCount = 0
                var selectedTargets = cinemetaVisible ? 2 : 0
                var failedTargetCount = 0

                func mergedResults() -> [NuvioMeta] {
                    var addonResults = itemsBySlot.keys.sorted().flatMap { itemsBySlot[$0] ?? [] }
                    if AniListSettings.hidesCinemetaDuplicates, !aniListResults.items.isEmpty {
                        // Cinemeta's copy of an anime AniList found too.
                        addonResults.removeAll { $0.isFromAddon != true && aniListResults.matches($0) }
                    }
                    // AniList's cards keep their own id and nothing else: merging them with an add-on's
                    // copy would hand them its IMDb id.
                    return aniListResults.items + Self.deduplicatedSearchResults(addonResults + iptvVODResults)
                }

                for await event in events {
                    guard !Task.isCancelled else { break }
                    var hasNewItems = false
                    switch event {
                    case .aniList(let result):
                        aniListResults = result
                        hasNewItems = !result.items.isEmpty
                    case .iptvVOD(let items):
                        iptvVODResults = items
                        hasNewItems = !items.isEmpty
                    case .manifestResolved(let advertised, let searchCapable):
                        decodedManifestCount += 1
                        decodedAddonSourceCount += 1
                        advertisedCatalogCount += advertised
                        searchCapableCatalogCount += searchCapable
                        selectedTargets += searchCapable
                    case .manifestFailed:
                        missingManifestCount += 1
                    case .target(let addonRank, let catalogIndex, let items, let succeeded):
                        if !succeeded {
                            failedTargetCount += 1
                        } else if !items.isEmpty {
                            itemsBySlot[SearchSlotKey(addonRank: addonRank, catalogIndex: catalogIndex)] = items
                            hasNewItems = true
                        }
                    }

                    if hasNewItems, !Task.isCancelled {
                        let current = mergedResults()
                        if !current.isEmpty {
                            self.cacheMetadata(current, context: metadataContext)
                            continuation.yield(CatalogSearchProgress(
                                results: current,
                                isFinal: false,
                                isComplete: false,
                                reason: nil
                            ))
                        }
                    }
                }

                guard !Task.isCancelled else {
                    continuation.finish()
                    return
                }

                let deduplicated = mergedResults()
                if !deduplicated.isEmpty {
                    self.cacheMetadata(deduplicated, context: metadataContext)
                }

                let isComplete: Bool
                let reason: CatalogSearchReason?
                if selectedTargets == 0 {
                    if !aniListResults.items.isEmpty || !iptvVODResults.isEmpty {
                        isComplete = missingManifestCount == 0
                        reason = nil
                    } else {
                        isComplete = missingManifestCount == 0 && !aniListResults.failed
                        if missingManifestCount > 0 || aniListResults.failed {
                            reason = .requestFailed
                        } else if decodedAddonSourceCount == 0 && !cinemetaVisible {
                            reason = .noActiveAddons
                        } else {
                            reason = .noSearchCatalogs
                        }
                    }
                } else {
                    isComplete = missingManifestCount == 0 && failedTargetCount == 0 && !aniListResults.failed
                    reason = deduplicated.isEmpty ? (isComplete ? .noResults : .requestFailed) : nil
                }

                logCatalogSearchOutcome(
                    configuredManifests: configuredManifestCount,
                    decodedManifests: decodedManifestCount,
                    missingManifests: missingManifestCount,
                    advertisedCatalogs: advertisedCatalogCount,
                    searchCapableCatalogs: searchCapableCatalogCount,
                    selectedTargets: selectedTargets,
                    failedTargets: failedTargetCount,
                    totalResults: deduplicated.count,
                    isComplete: isComplete
                )

                continuation.yield(CatalogSearchProgress(
                    results: deduplicated,
                    isFinal: true,
                    isComplete: isComplete,
                    reason: reason
                ))
                continuation.finish()
            }

            continuation.onTermination = { _ in
                producer.cancel()
                consumer.cancel()
                eventContinuation.finish()
            }
        }
    }

    /// Search sources can identify the same title differently (for example,
    /// one source returns `tt123...` while another returns `tmdb:123`). Match
    /// canonical external ids first, then cross-match by canonical type, release
    /// year, and title for entries whose external ids do not conflict. This keeps
    /// remakes (different years) and movie/series pairs while removing duplicate posters.
    static func deduplicatedSearchResults(
        _ items: [NuvioMeta],
        preferAddonArtwork: Bool = CinemetaCatalogRepository.preferAddonArtworkInSearch
    ) -> [NuvioMeta] {
        guard items.count > 1 else { return items }

        var identityToIndex: [String: Int] = [:]
        var fallbackKeyToIndex: [String: Int] = [:]
        var result: [NuvioMeta] = []
        result.reserveCapacity(items.count)

        for item in items {
            let canonicalIdentityKeys = searchIdentityKeys(for: item)
            var identityKeys = canonicalIdentityKeys
            let sourceID = normalizedSearchIdentity(item.id)
            if !sourceID.isEmpty {
                identityKeys.insert("source:\(item.canonicalType):\(sourceID)")
            }
            let fallbackKey = searchFallbackKey(for: item)
            let itemIdentifiers = SearchCanonicalIdentifiers(from: item)

            // 1. Direct canonical identity match (highest priority)
            let matchIndexByIdentity = identityKeys.compactMap { identityToIndex[$0] }.first

            // 2. Fallback content match (type:year:normalizedTitle) when identity keys are disjoint
            // across add-ons, provided canonical IDs don't conflict in the same namespace.
            let matchIndexByFallback: Int? = {
                guard let fallbackKey, let candidateIndex = fallbackKeyToIndex[fallbackKey] else { return nil }
                let existingIdentifiers = SearchCanonicalIdentifiers(from: result[candidateIndex])
                guard !itemIdentifiers.conflicts(with: existingIdentifiers) else { return nil }
                return candidateIndex
            }()

            let existingIndex = matchIndexByIdentity ?? matchIndexByFallback

            if let existingIndex {
                // Merge any missing aliases or metadata from duplicate into the kept item
                let existing = result[existingIndex]
                let resolvedTmdb = existing.tmdbId ?? itemIdentifiers.tmdb
                let resolvedImdb = existing.imdbId ?? itemIdentifiers.imdb
                let resolvedPoster: String? = {
                    if preferAddonArtwork {
                        if item.isFromAddon == true, let addonPoster = trimmedNonEmpty(item.posterUrl) {
                            return addonPoster
                        }
                        if existing.isFromAddon == true, let existingPoster = trimmedNonEmpty(existing.posterUrl) {
                            return existingPoster
                        }
                    }
                    return trimmedNonEmpty(existing.posterUrl) ?? trimmedNonEmpty(item.posterUrl)
                }()
                let resolvedPosterShape = (preferAddonArtwork && item.isFromAddon == true ? item.posterShape : nil)
                    ?? existing.posterShape
                    ?? item.posterShape
                let resolvedIsFromAddon = (existing.isFromAddon == true || item.isFromAddon == true) ? true : nil
                let resolvedLandscapePoster: String? = {
                    if preferAddonArtwork {
                        if item.isFromAddon == true, let addonLandscape = trimmedNonEmpty(item.landscapePosterUrl) {
                            return addonLandscape
                        }
                        if existing.isFromAddon == true, let existingLandscape = trimmedNonEmpty(existing.landscapePosterUrl) {
                            return existingLandscape
                        }
                    }
                    return trimmedNonEmpty(existing.landscapePosterUrl) ?? trimmedNonEmpty(item.landscapePosterUrl)
                }()
                let resolvedBackdrop = (preferAddonArtwork && item.isFromAddon == true ? trimmedNonEmpty(item.backgroundUrl) : nil)
                    ?? (preferAddonArtwork && existing.isFromAddon == true ? trimmedNonEmpty(existing.backgroundUrl) : nil)
                    ?? trimmedNonEmpty(existing.backgroundUrl)
                    ?? trimmedNonEmpty(item.backgroundUrl)
                let resolvedLogo = (preferAddonArtwork && item.isFromAddon == true ? trimmedNonEmpty(item.logoUrl) : nil)
                    ?? trimmedNonEmpty(existing.logoUrl)
                    ?? trimmedNonEmpty(item.logoUrl)
                let resolvedYear = existing.year ?? item.year ?? parsedYear(from: item.releaseInfo)

                if resolvedTmdb != existing.tmdbId
                    || resolvedImdb != existing.imdbId
                    || resolvedPoster != existing.posterUrl
                    || resolvedLandscapePoster != existing.landscapePosterUrl
                    || resolvedBackdrop != existing.backgroundUrl
                    || resolvedLogo != existing.logoUrl
                    || resolvedYear != existing.year
                    || resolvedPosterShape != existing.posterShape
                    || resolvedIsFromAddon != existing.isFromAddon {
                    result[existingIndex] = NuvioMeta(
                        id: existing.id,
                        name: existing.name,
                        description: existing.description ?? item.description,
                        posterUrl: resolvedPoster,
                        backgroundUrl: resolvedBackdrop,
                        logoUrl: resolvedLogo,
                        imdbId: resolvedImdb,
                        tmdbId: resolvedTmdb,
                        type: existing.type,
                        year: resolvedYear,
                        genres: existing.genres ?? item.genres,
                        rating: existing.rating ?? item.rating,
                        releaseInfo: existing.releaseInfo ?? item.releaseInfo,
                        runtime: existing.runtime ?? item.runtime,
                        cast: existing.cast ?? item.cast,
                        director: existing.director ?? item.director,
                        writer: existing.writer ?? item.writer,
                        certification: existing.certification ?? item.certification,
                        country: existing.country ?? item.country,
                        language: existing.language ?? item.language,
                        released: existing.released ?? item.released,
                        status: existing.status ?? item.status,
                        videos: existing.videos ?? item.videos,
                        trailerYtIds: existing.trailerYtIds ?? item.trailerYtIds,
                        trailerStreams: existing.trailerStreams ?? item.trailerStreams,
                        externalRatings: existing.externalRatings ?? item.externalRatings,
                        posterShape: resolvedPosterShape,
                        isFromAddon: resolvedIsFromAddon,
                        landscapePosterUrl: resolvedLandscapePoster
                    )
                }

                // Register all identity keys (including newly learned canonical keys) to existing index
                let updatedCanonicalKeys = searchIdentityKeys(for: result[existingIndex])
                for key in updatedCanonicalKeys.union(identityKeys) {
                    identityToIndex[key] = existingIndex
                }
                if let fallbackKey, fallbackKeyToIndex[fallbackKey] == nil {
                    fallbackKeyToIndex[fallbackKey] = existingIndex
                }
            } else {
                let newIndex = result.count
                result.append(item)
                for key in identityKeys {
                    identityToIndex[key] = newIndex
                }
                if let fallbackKey {
                    fallbackKeyToIndex[fallbackKey] = newIndex
                }
            }
        }
        return result
    }

    private struct SearchCanonicalIdentifiers {
        let imdb: String?
        let tmdb: Int?
        let trakt: Int?
        let tvdb: Int?
        let kitsu: Int?
        let mal: Int?

        init(from meta: NuvioMeta) {
            self.imdb = NuvioMeta.canonicalImdbID(from: meta.imdbId ?? "")
                ?? NuvioMeta.canonicalImdbID(from: meta.id)
            self.tmdb = meta.tmdbId ?? CinemetaCatalogRepository.prefixedNumericID(from: meta.id, prefix: "tmdb")
            self.trakt = CinemetaCatalogRepository.prefixedNumericID(from: meta.id, prefix: "trakt")
            self.tvdb = CinemetaCatalogRepository.prefixedNumericID(from: meta.id, prefix: "tvdb")
            self.kitsu = CinemetaCatalogRepository.prefixedNumericID(from: meta.id, prefix: "kitsu")
            self.mal = CinemetaCatalogRepository.prefixedNumericID(from: meta.id, prefix: "mal")
        }

        func conflicts(with other: SearchCanonicalIdentifiers) -> Bool {
            if let a = imdb, let b = other.imdb, a.caseInsensitiveCompare(b) != .orderedSame {
                return true
            }
            if let a = tmdb, let b = other.tmdb, a != b {
                return true
            }
            if let a = trakt, let b = other.trakt, a != b {
                return true
            }
            if let a = tvdb, let b = other.tvdb, a != b {
                return true
            }
            if let a = kitsu, let b = other.kitsu, a != b {
                return true
            }
            if let a = mal, let b = other.mal, a != b {
                return true
            }
            return false
        }
    }

    private static func searchIdentityKeys(for meta: NuvioMeta) -> Set<String> {
        let type = meta.canonicalType
        var keys = Set<String>()

        if let imdb = NuvioMeta.canonicalImdbID(from: meta.imdbId ?? "")
            ?? NuvioMeta.canonicalImdbID(from: meta.id) {
            keys.insert("imdb:\(imdb)")
        }
        if let tmdb = meta.tmdbId ?? prefixedNumericID(from: meta.id, prefix: "tmdb") {
            keys.insert("tmdb:\(type):\(tmdb)")
        }
        for prefix in ["trakt", "tvdb", "kitsu", "mal"] {
            if let value = prefixedNumericID(from: meta.id, prefix: prefix) {
                keys.insert("\(prefix):\(type):\(value)")
            }
        }

        return keys
    }

    private static func searchFallbackKey(for meta: NuvioMeta) -> String? {
        let year = meta.year ?? parsedYear(from: meta.releaseInfo)
        guard let year, year > 0 else { return nil }
        let title = meta.name
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
        guard !title.isEmpty else { return nil }
        return "\(meta.canonicalType):\(year):\(title)"
    }

    private static func parsedYear(from releaseInfo: String?) -> Int? {
        guard let releaseInfo else { return nil }
        let trimmed = releaseInfo.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.prefix(4)
        return Int(digits)
    }

    private static func prefixedNumericID(from value: String, prefix: String) -> Int? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: true)
        guard parts.count >= 2,
              parts[0].caseInsensitiveCompare(prefix) == .orderedSame else {
            return nil
        }
        return parts.dropFirst().compactMap { Int($0) }.first(where: { $0 > 0 })
    }

    private static func normalizedSearchIdentity(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
    }

    func browseCatalog(
        contentType: String,
        catalogId: String,
        page: Int,
        genre: String?,
        year: Int?,
        sort: String?
    ) async throws -> CatalogPage {
        let metadataContext = Self.metadataCacheContext
        let resolvedCatalogId = sort ?? catalogId
        let skip = max(page - 1, 0) * 100
        let targetBaseURL = await baseURL(forAddonId: nil, contentType: contentType, catalogId: resolvedCatalogId) ?? baseURL
        let rawItems = try await fetchCatalog(
            sourceBaseURL: targetBaseURL,
            type: contentType,
            catalogId: resolvedCatalogId,
            skip: skip == 0 ? nil : skip,
            search: nil,
            genre: genre
        )
        let items: [NuvioMeta]
        if TmdbDetailsService.useHomeEnrichment {
            let initialCount = min(18, rawItems.count)
            let initialBatch = await TmdbDetailsService.localizedMetadata(for: Array(rawItems.prefix(initialCount)))
            items = initialBatch + Array(rawItems.dropFirst(initialCount))
        } else {
            items = rawItems
        }
        cacheMetadata(items, context: metadataContext)
        return CatalogPage(
            items: items,
            hasMore: !items.isEmpty,
            page: page,
            nextSkip: skip + items.count
        )
    }

    func browseCatalog(
        addonId: String?,
        contentType: String,
        catalogId: String,
        skip: Int,
        genre: String?
    ) async throws -> CatalogPage {
        try await browseCatalog(
            addonId: addonId,
            manifestURL: nil,
            contentType: contentType,
            catalogId: catalogId,
            skip: skip,
            genre: genre
        )
    }

    func browseCatalog(
        addonId: String?,
        manifestURL: String?,
        contentType: String,
        catalogId: String,
        skip: Int,
        genre: String?
    ) async throws -> CatalogPage {
        let metadataContext = Self.metadataCacheContext
        if addonId == AniListService.addonID {
            let page = await AniListService.browse(catalogId: catalogId, skip: skip, genre: genre)
            cacheMetadata(page.items, context: metadataContext)
            return page
        }
        if addonId == "simkl" || (addonId == nil && catalogId == "plantowatch") {
            let allItems = await SimklLibraryService.fetchPlanToWatchItems(
                type: contentType,
                repository: self
            )
            let pageItems = Array(allItems.dropFirst(skip).prefix(100))
            cacheMetadata(pageItems, context: metadataContext)
            return CatalogPage(
                items: pageItems,
                hasMore: skip + pageItems.count < allItems.count,
                page: 1,
                nextSkip: skip + pageItems.count
            )
        }

        let sourceBaseURL: URL
        if let installed = Self.installedManifestURL(manifestURL) {
            // The install the first page came from, as the first page used it.
            sourceBaseURL = installed.deletingLastPathComponent()
        } else if let addonId, !addonId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let resolved = await baseURL(
                forAddonId: addonId,
                contentType: contentType,
                catalogId: catalogId
            ) else {
                throw CollectionSourceError.invalidResponse(
                    "The add-on “\(addonId)” for “\(catalogId)” is not installed or available."
                )
            }
            sourceBaseURL = resolved
        } else if let resolved = await baseURL(
            forAddonId: nil,
            contentType: contentType,
            catalogId: catalogId
        ) {
            sourceBaseURL = resolved
        } else {
            sourceBaseURL = baseURL
        }

        let rawItems = try await fetchCatalog(
            sourceBaseURL: sourceBaseURL,
            type: contentType,
            catalogId: catalogId,
            skip: skip == 0 ? nil : skip,
            search: nil,
            genre: genre
        )
        let items: [NuvioMeta]
        if TmdbDetailsService.useHomeEnrichment {
            let initialCount = min(18, rawItems.count)
            let initialBatch = await TmdbDetailsService.localizedMetadata(for: Array(rawItems.prefix(initialCount)))
            items = initialBatch + Array(rawItems.dropFirst(initialCount))
        } else {
            items = rawItems
        }
        cacheMetadata(items, context: metadataContext)
        return CatalogPage(
            items: items,
            hasMore: !items.isEmpty,
            page: 1,
            nextSkip: skip + items.count
        )
    }

    func browseCatalog(
        contentType: String,
        catalogId: String,
        skip: Int,
        genre: String?
    ) async throws -> CatalogPage {
        let metadataContext = Self.metadataCacheContext
        let targetBaseURL = await baseURL(forAddonId: nil, contentType: contentType, catalogId: catalogId) ?? baseURL
        let rawItems = try await fetchCatalog(
            sourceBaseURL: targetBaseURL,
            type: contentType,
            catalogId: catalogId,
            skip: skip == 0 ? nil : skip,
            search: nil,
            genre: genre
        )
        let items: [NuvioMeta]
        if TmdbDetailsService.useHomeEnrichment {
            let initialCount = min(18, rawItems.count)
            let initialBatch = await TmdbDetailsService.localizedMetadata(for: Array(rawItems.prefix(initialCount)))
            items = initialBatch + Array(rawItems.dropFirst(initialCount))
        } else {
            items = rawItems
        }
        cacheMetadata(items, context: metadataContext)
        return CatalogPage(
            items: items,
            hasMore: !items.isEmpty,
            page: 1,
            nextSkip: skip + items.count
        )
    }

    func getGenres(contentType: String) async throws -> [String] {
        var candidateManifestURLs: [URL] = []
        if Self.isCinemetaEnabled {
            candidateManifestURLs.append(baseURL.appendingPathComponent("manifest.json"))
        }
        candidateManifestURLs.append(contentsOf: Self.configuredStreamAddonManifestURLs)

        for manifestURL in candidateManifestURLs {
            if let manifest = await manifest(for: manifestURL),
               let catalogs = manifest.catalogs {
                for catalog in catalogs where (catalog.type.caseInsensitiveCompare(contentType) == .orderedSame || AddonTransportUrls.isTypeEquivalent(catalog.type, contentType)) {
                    if let genreExtra = catalog.extra?.first(where: { $0.name.lowercased() == "genre" }),
                       let options = genreExtra.options, !options.isEmpty {
                        return options
                    }
                }
            }
        }
        return genres
    }

    /// Every selectable add-on catalog (Cinemeta's plus the configured
    /// add-ons'), for the Collections editor's source picker.
    func availableAddonCatalogs() async -> [AddonCatalogOption] {
        var options: [AddonCatalogOption] = []
        var manifestURLs: [URL] = []
        if Self.isCinemetaEnabled {
            manifestURLs.append(baseURL.appendingPathComponent("manifest.json"))
        }
        manifestURLs.append(contentsOf: Self.configuredStreamAddonManifestURLs)
        var seenAddonIds = Set<String>()

        for manifestURL in manifestURLs {
            guard let manifest = await manifest(for: manifestURL) else { continue }
            guard seenAddonIds.insert(manifest.id).inserted else { continue }
            let addonName = (manifest.name ?? "").isEmpty ? (manifestURL.host ?? manifest.id) : manifest.name!
            for catalog in manifest.catalogs ?? [] where catalog.eligibleForCollectionSource {
                options.append(
                    AddonCatalogOption(
                        addonId: manifest.id,
                        addonName: addonName,
                        type: catalog.type,
                        catalogId: catalog.id,
                        catalogName: catalog.name ?? catalog.id
                    )
                )
            }
        }
        return options
    }

    /// Builds the list of discover catalog options from configured add-ons
    /// and built-in Cinemeta, mirroring Android's `buildDiscoverSources`.
    func getDiscoverSources() async -> [DiscoverCatalogOption] {
        var manifestSources: [(name: String, manifestURL: URL)] = []
        for manifestURL in Self.configuredStreamAddonManifestURLs {
            manifestSources.append((name: Self.streamAddonName(for: manifestURL), manifestURL: manifestURL))
        }
        if Self.isCinemetaEnabled {
            manifestSources.append((name: "Cinemeta", manifestURL: baseURL.appendingPathComponent("manifest.json")))
        }

        var options: [DiscoverCatalogOption] = []
        var seenKeys = Set<String>()
        for source in manifestSources {
            guard let manifest = await manifest(for: source.manifestURL) else { continue }
            let addonName = Self.streamAddonDisplayName(for: source.manifestURL, manifestName: manifest.displayName)
            for catalog in manifest.catalogs ?? [] where catalog.supportsDiscover {
                let genreExtra = catalog.extra?.first { $0.name.lowercased() == "genre" }
                let genreOptions = genreExtra?.options ?? []
                let genreRequired = catalog.requiresGenre
                let supportsPagination = catalog.extra?.contains { $0.name.lowercased() == "skip" } ?? true
                let key = "\(manifest.id):\(catalog.type):\(catalog.id)"
                guard seenKeys.insert(key).inserted else { continue }
                options.append(
                    DiscoverCatalogOption(
                        key: key,
                        addonId: manifest.id,
                        addonName: addonName,
                        manifestURL: source.manifestURL,
                        type: catalog.type,
                        catalogId: catalog.id,
                        catalogName: catalog.name ?? catalog.id,
                        genreOptions: genreOptions,
                        genreRequired: genreRequired,
                        supportsPagination: supportsPagination
                    )
                )
            }
        }

        if options.isEmpty {
            options = [
                DiscoverCatalogOption(
                    key: "com.linvo.cinemeta:movie:top",
                    addonId: "com.linvo.cinemeta",
                    addonName: "Cinemeta",
                    manifestURL: baseURL.appendingPathComponent("manifest.json"),
                    type: "movie",
                    catalogId: "top",
                    catalogName: L10n.string("tvos_discover_popular", fallback: "Popular"),
                    genreOptions: genres,
                    genreRequired: false,
                    supportsPagination: true
                ),
                DiscoverCatalogOption(
                    key: "com.linvo.cinemeta:movie:imdbRating",
                    addonId: "com.linvo.cinemeta",
                    addonName: "Cinemeta",
                    manifestURL: baseURL.appendingPathComponent("manifest.json"),
                    type: "movie",
                    catalogId: "imdbRating",
                    catalogName: L10n.string("tvos_discover_top_rated", fallback: "Top Rated"),
                    genreOptions: genres,
                    genreRequired: false,
                    supportsPagination: true
                ),
                DiscoverCatalogOption(
                    key: "com.linvo.cinemeta:series:top",
                    addonId: "com.linvo.cinemeta",
                    addonName: "Cinemeta",
                    manifestURL: baseURL.appendingPathComponent("manifest.json"),
                    type: "series",
                    catalogId: "top",
                    catalogName: L10n.string("tvos_discover_popular", fallback: "Popular"),
                    genreOptions: genres,
                    genreRequired: false,
                    supportsPagination: true
                ),
                DiscoverCatalogOption(
                    key: "com.linvo.cinemeta:series:imdbRating",
                    addonId: "com.linvo.cinemeta",
                    addonName: "Cinemeta",
                    manifestURL: baseURL.appendingPathComponent("manifest.json"),
                    type: "series",
                    catalogId: "imdbRating",
                    catalogName: L10n.string("tvos_discover_top_rated", fallback: "Top Rated"),
                    genreOptions: genres,
                    genreRequired: false,
                    supportsPagination: true
                )
            ]
        }
        return options
    }

    /// Browse a Discover catalog option with pagination and genre filter.
    func browseDiscover(
        option: DiscoverCatalogOption,
        page: Int,
        genre: String?
    ) async throws -> CatalogPage {
        try await browseDiscover(option: option, page: page, skip: max(page - 1, 0) * 100, genre: genre)
    }

    func browseDiscover(
        option: DiscoverCatalogOption,
        page: Int,
        skip: Int,
        genre: String?
    ) async throws -> CatalogPage {
        let metadataContext = Self.metadataCacheContext
        let sourceBaseURL = option.manifestURL.lastPathComponent.lowercased() == "manifest.json"
            ? option.manifestURL.deletingLastPathComponent()
            : option.manifestURL
        let resolvedGenre = (genre?.isEmpty == false) ? genre : (option.genreRequired ? option.genreOptions.first : nil)
        let rawItems = try await fetchCatalog(
            sourceBaseURL: sourceBaseURL,
            type: option.type,
            catalogId: option.catalogId,
            skip: skip == 0 ? nil : skip,
            search: nil,
            genre: resolvedGenre
        )
        let items: [NuvioMeta]
        if TmdbDetailsService.useHomeEnrichment {
            let initialCount = min(18, rawItems.count)
            let initialBatch = await TmdbDetailsService.localizedMetadata(for: Array(rawItems.prefix(initialCount)))
            items = initialBatch + Array(rawItems.dropFirst(initialCount))
        } else {
            items = rawItems
        }
        cacheMetadata(items, context: metadataContext)
        return CatalogPage(
            items: items,
            hasMore: option.supportsPagination && !items.isEmpty && items.count >= 10,
            page: page,
            nextSkip: skip + items.count
        )
    }

    // MARK: - Synced collection folders

    /// Cinemeta's manifest id as it appears in the Android app's collection
    /// sources; resolves to the built-in `baseURL` without a manifest fetch.
    static let cinemetaAddonId = "com.linvo.cinemeta"
    /// Label for the built-in rows, which are served from `baseURL` rather than
    /// from a configured manifest that could supply a name.
    static let cinemetaDisplayName = "Cinemeta"

    /// A missing preference means Cinemeta is still the built-in default for
    /// fresh installs with no custom/synced add-ons. Once the account/local add-on
    /// list contains the Cinemeta manifest, its enabled flag is authoritative.
    /// If custom add-ons exist and Cinemeta is absent, Cinemeta is disabled.
    static func isCinemetaEnabled(in defaults: UserDefaults = ProfileSettings.current) -> Bool {
        if defaults.bool(forKey: SettingsKey.cinemetaDisabled) {
            return false
        }
        let manifestURL = "https://v3-cinemeta.strem.io/manifest.json"
        let preferences = configuredStreamAddonPreferences(in: defaults)
        if let preference = preferences.first(where: {
            normalizedManifestURL(from: $0.url)?.absoluteString == manifestURL
        }) {
            return preference.enabled
        }
        if !preferences.isEmpty {
            return false
        }
        return true
    }

    static var isCinemetaEnabled: Bool {
        isCinemetaEnabled(in: ProfileSettings.current)
    }

    /// Cinemeta metadata (/meta) resolution is enabled by default for canonical IMDb titles,
    /// even when custom stream add-on catalogs are installed without Cinemeta on the Home screen.
    /// It is disabled only when explicitly disabled via SettingsKey.cinemetaDisabled or when
    /// Cinemeta is present in preferences with enabled = false.
    static func isCinemetaMetadataEnabled(in defaults: UserDefaults = ProfileSettings.current) -> Bool {
        if defaults.bool(forKey: SettingsKey.cinemetaDisabled) {
            return false
        }
        let manifestURL = "https://v3-cinemeta.strem.io/manifest.json"
        let preferences = configuredStreamAddonPreferences(in: defaults)
        if let preference = preferences.first(where: {
            normalizedManifestURL(from: $0.url)?.absoluteString == manifestURL
        }) {
            return preference.enabled
        }
        return true
    }

    static var isCinemetaMetadataEnabled: Bool {
        isCinemetaMetadataEnabled(in: ProfileSettings.current)
    }

    static func setCinemetaDisabled(_ disabled: Bool, in defaults: UserDefaults = ProfileSettings.current) {
        defaults.set(disabled, forKey: SettingsKey.cinemetaDisabled)
    }

    static func preferAddonArtworkInSearch(in defaults: UserDefaults = ProfileSettings.current) -> Bool {
        defaults.object(forKey: SettingsKey.preferAddonArtworkInSearch) as? Bool ?? true
    }

    static var preferAddonArtworkInSearch: Bool {
        preferAddonArtworkInSearch(in: ProfileSettings.current)
    }

    static func setPreferAddonArtworkInSearch(_ enabled: Bool, in defaults: UserDefaults = ProfileSettings.current) {
        defaults.set(enabled, forKey: SettingsKey.preferAddonArtworkInSearch)
    }

    private func manifest(for url: URL) async -> AddonManifest? {
        guard let entry = await StremioManifestDataCache.shared.dataEntry(for: url) else {
            return nil
        }
        do {
            return try JSONDecoder().decode(AddonManifest.self, from: entry.data)
        } catch {
            await StremioManifestDataCache.shared.discardCachedData(for: url, matching: entry)
            return nil
        }
    }

    func getCollectionFolderItems(sources: [NuvioCollectionCatalogSource], limit: Int) async -> [NuvioMeta] {
        var items: [NuvioMeta] = []
        var seen = Set<String>()

        for source in sources {
            guard items.count < limit else { break }
            guard let base = await baseURL(
                forAddonId: source.addonId,
                contentType: source.type,
                catalogId: source.catalogId
            ) else { continue }
            do {
                let url = try StremioCatalogURLBuilder.url(
                    baseURL: base,
                    type: source.type,
                    catalogId: source.catalogId,
                    genre: source.genre
                )
                let response: CinemetaCatalogResponse = try await fetch(url)
                for meta in response.metas.map({ $0.toMeta(fallbackType: source.type) }) {
                    guard items.count < limit else { break }
                    guard seen.insert(meta.id).inserted else { continue }
                    cacheCatalogMetadata(meta)
                    items.append(meta)
                }
            } catch {
                // One dead source must not empty the whole folder row.
                continue
            }
        }
        return items
    }

    /// `manifestURL` when it's still one of the enabled add-ons, so a row
    /// kept from before an add-on was removed, disabled or reconfigured isn't
    /// sent to an install the viewer no longer uses.
    private static func installedManifestURL(_ manifestURL: String?) -> URL? {
        guard let raw = manifestURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw),
              url.lastPathComponent.lowercased() == "manifest.json" else { return nil }
        let enabled = Set(configuredStreamAddonManifestURLs.map(\.absoluteString))
        return enabled.contains(url.absoluteString) ? url : nil
    }

    /// Whether `manifest` lists the catalog (id, or the part before a comma,
    /// and an equivalent type when one is given).
    private static func manifest(_ manifest: AddonManifest, hasCatalog catalogId: String, contentType: String?) -> Bool {
        guard let catalogs = manifest.catalogs else { return false }
        let baseCatalogId = catalogId.components(separatedBy: ",").first ?? catalogId
        return catalogs.contains { cat in
            let idMatches = cat.id.caseInsensitiveCompare(catalogId) == .orderedSame ||
                            cat.id.caseInsensitiveCompare(baseCatalogId) == .orderedSame
            let typeMatches = contentType.map {
                cat.type.caseInsensitiveCompare($0) == .orderedSame || AddonTransportUrls.isTypeEquivalent(cat.type, $0)
            } ?? true
            return idMatches && typeMatches
        }
    }

    private func baseURL(
        forAddonId addonId: String?,
        contentType: String? = nil,
        catalogId: String? = nil
    ) async -> URL? {
        let raw = addonId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // 1. Direct URL provided as addonId (e.g. "https://example.com/manifest.json" or "https://example.com")
        if raw.hasPrefix("http://") || raw.hasPrefix("https://"),
           let directURL = URL(string: raw) {
            return directURL.lastPathComponent.lowercased() == "manifest.json"
                ? directURL.deletingLastPathComponent()
                : directURL
        }

        // 2. Composite ID provided (e.g. "addon:manifestId:https://example.com/manifest.json")
        var extractedManifestId: String?
        if raw.hasPrefix("addon:") {
            let components = raw.components(separatedBy: ":")
            if components.count >= 3,
               let schemeIndex = components.firstIndex(where: { $0 == "http" || $0 == "https" }) {
                let urlString = components[schemeIndex...].joined(separator: ":")
                if let url = URL(string: urlString) {
                    return url.lastPathComponent.lowercased() == "manifest.json"
                        ? url.deletingLastPathComponent()
                        : url
                }
            }
            if components.count >= 2 {
                extractedManifestId = components[1]
            }
        }

        // 3. Candidate manifest URLs from settings & preferences
        var candidateManifestURLs: [URL] = []
        candidateManifestURLs.append(contentsOf: Self.configuredStreamAddonManifestURLs)
        let allPrefURLs = Self.configuredStreamAddonPreferences.compactMap {
            Self.normalizedManifestURL(from: $0.url)
        }
        for u in allPrefURLs where !candidateManifestURLs.contains(u) {
            candidateManifestURLs.append(u)
        }

        // 4. Match by manifest.id or manifest URL. The same add-on can be
        // installed more than once with different configurations (lists,
        // tokens), and every copy reports the same manifest.id. Prefer the
        // copy that has this catalog: asking another copy for a later page
        // fails, and the row or grid stops loading after its first page.
        var firstIdMatch: URL?
        for manifestURL in candidateManifestURLs {
            if manifestURL.absoluteString == raw ||
               manifestURL.deletingLastPathComponent().absoluteString == raw {
                return manifestURL.deletingLastPathComponent()
            }
            if let manifest = await manifest(for: manifestURL) {
                if !raw.isEmpty,
                   (manifest.id == raw ||
                    manifest.id.caseInsensitiveCompare(raw) == .orderedSame ||
                    (extractedManifestId != nil && manifest.id.caseInsensitiveCompare(extractedManifestId!) == .orderedSame)) {
                    guard let catalogId, !catalogId.isEmpty else {
                        return manifestURL.deletingLastPathComponent()
                    }
                    if Self.manifest(manifest, hasCatalog: catalogId, contentType: contentType) {
                        return manifestURL.deletingLastPathComponent()
                    }
                    if firstIdMatch == nil { firstIdMatch = manifestURL.deletingLastPathComponent() }
                }
            }
        }
        if let firstIdMatch { return firstIdMatch }

        // 5. Cinemeta shortcuts (only if no configured add-on claimed the id above)
        if Self.isCinemetaEnabled,
           (raw == Self.cinemetaAddonId ||
            raw.caseInsensitiveCompare("cinemeta") == .orderedSame ||
            raw.caseInsensitiveCompare("com.linvo.cinemeta") == .orderedSame) {
            return baseURL
        }

        // 6. Match by catalogId and contentType in manifest.catalogs (Fallback for custom/recs/synced catalogs)
        if let catalogId, !catalogId.isEmpty {
            for manifestURL in candidateManifestURLs {
                if let manifest = await manifest(for: manifestURL),
                   Self.manifest(manifest, hasCatalog: catalogId, contentType: contentType) {
                    return manifestURL.deletingLastPathComponent()
                }
            }
        }

        // Match by contentType alone if looking for active discover catalog when Cinemeta is disabled
        if let contentType, !contentType.isEmpty, !Self.isCinemetaEnabled {
            for manifestURL in candidateManifestURLs {
                if let manifest = await manifest(for: manifestURL),
                   let catalogs = manifest.catalogs {
                    let hasMatchingCatalog = catalogs.contains { cat in
                        cat.type.caseInsensitiveCompare(contentType) == .orderedSame ||
                        AddonTransportUrls.isTypeEquivalent(cat.type, contentType)
                    }
                    if hasMatchingCatalog {
                        return manifestURL.deletingLastPathComponent()
                    }
                }
            }
        }

        // 7. Fallback
        if Self.isCinemetaEnabled {
            return baseURL
        }
        if let firstCandidate = candidateManifestURLs.first {
            return firstCandidate.deletingLastPathComponent()
        }
        return baseURL
    }

    func cachedRateLimitHost(
        forAddonId addonId: String?,
        contentType: String?,
        catalogId: String?
    ) async -> String? {
        let raw = addonId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if raw.hasPrefix("http://") || raw.hasPrefix("https://"),
           let directURL = URL(string: raw) {
            return directURL.host?.lowercased()
        }

        var extractedManifestId: String?
        if raw.hasPrefix("addon:") {
            let components = raw.components(separatedBy: ":")
            if components.count >= 3,
               let schemeIndex = components.firstIndex(where: { $0 == "http" || $0 == "https" }) {
                let urlString = components[schemeIndex...].joined(separator: ":")
                if let url = URL(string: urlString) {
                    return url.host?.lowercased()
                }
            }
            if components.count >= 2 {
                extractedManifestId = components[1]
            }
        }

        var candidateManifestURLs: [URL] = []
        candidateManifestURLs.append(contentsOf: Self.configuredStreamAddonManifestURLs)
        let allPrefURLs = Self.configuredStreamAddonPreferences.compactMap {
            Self.normalizedManifestURL(from: $0.url)
        }
        for url in allPrefURLs where !candidateManifestURLs.contains(url) {
            candidateManifestURLs.append(url)
        }

        var firstIdMatchHost: String?
        for manifestURL in candidateManifestURLs {
            if manifestURL.absoluteString == raw ||
               manifestURL.deletingLastPathComponent().absoluteString == raw {
                return manifestURL.host?.lowercased()
            }
            guard let entry = await StremioManifestDataCache.shared.cachedDataEntry(for: manifestURL),
                  let manifest = try? JSONDecoder().decode(AddonManifest.self, from: entry.data) else {
                continue
            }
            if !raw.isEmpty,
               (manifest.id == raw ||
                manifest.id.caseInsensitiveCompare(raw) == .orderedSame ||
                (extractedManifestId != nil && manifest.id.caseInsensitiveCompare(extractedManifestId!) == .orderedSame)) {
                guard let catalogId, !catalogId.isEmpty else {
                    return manifestURL.host?.lowercased()
                }
                if Self.manifest(manifest, hasCatalog: catalogId, contentType: contentType) {
                    return manifestURL.host?.lowercased()
                }
                if firstIdMatchHost == nil {
                    firstIdMatchHost = manifestURL.host?.lowercased()
                }
            }
        }
        if let firstIdMatchHost { return firstIdMatchHost }

        if Self.isCinemetaEnabled,
           (raw == Self.cinemetaAddonId ||
            raw.caseInsensitiveCompare("cinemeta") == .orderedSame ||
            raw.caseInsensitiveCompare("com.linvo.cinemeta") == .orderedSame) {
            return baseURL.host?.lowercased()
        }

        if let catalogId, !catalogId.isEmpty {
            for manifestURL in candidateManifestURLs {
                guard let entry = await StremioManifestDataCache.shared.cachedDataEntry(for: manifestURL),
                      let manifest = try? JSONDecoder().decode(AddonManifest.self, from: entry.data) else {
                    continue
                }
                if Self.manifest(manifest, hasCatalog: catalogId, contentType: contentType) {
                    return manifestURL.host?.lowercased()
                }
            }
        }

        return nil
    }

    private func fetchCatalog(
        sourceBaseURL: URL? = nil,
        type: String,
        catalogId: String,
        skip: Int?,
        search: String?,
        genre: String?
    ) async throws -> [NuvioMeta] {
        let url = try StremioCatalogURLBuilder.url(
            baseURL: sourceBaseURL ?? baseURL,
            type: type,
            catalogId: catalogId,
            skip: skip,
            search: search,
            genre: genre
        )
        let response: CinemetaCatalogResponse = try await fetch(url)
        return response.metas.map { $0.toMeta(fallbackType: type) }
    }

    private func fetch<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url)
        // A plugin's virtual add-on (a CloudStream extension's site) may take longer.
        let virtual = PluginAddonRegistry.isVirtualAddon(url)
        request.timeoutInterval = virtual ? PluginAddonURLProtocol.requestTimeout : 8
        request.setValue("Mozilla/5.0 (AppleTV; tvOS 18.0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        let session = virtual && Self.networkSessionOverrideForTesting == nil ? PluginAddonURLProtocol.session : Self.sessionForRequests
        // Catalog and meta GETs to add-ons are conditional (AddonHTTPCache); others are unchanged.
        let data = try await AddonHTTPCache.data(for: request, session: session)
        // Each concurrent add-on request gets its own decoder.
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            AddonHTTPCache.discard(url)
            throw error
        }
    }
}

/// Not `private`: the test target reaches the Stremio catalog/metas decoder
/// through `@testable import` to verify field mapping (e.g. `logo` → logoUrl).
struct CinemetaCatalogResponse: Decodable {
    let metas: [CinemetaMeta]

    private enum CodingKeys: String, CodingKey {
        case metas
    }

    /// A title that fails to decode (an `id` that is not a string, or none) is
    /// skipped, like `videos` in `CinemetaMeta`: it must not cost the row its other titles.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var metasContainer = try container.nestedUnkeyedContainer(forKey: .metas)
        var parsedMetas: [CinemetaMeta] = []
        while !metasContainer.isAtEnd {
            if let meta = try? metasContainer.decode(CinemetaMeta.self) {
                parsedMetas.append(meta)
            } else {
                _ = try? metasContainer.decode(DiscardedJSONValue.self)
            }
        }
        metas = parsedMetas
    }
}

/// The slice of a Stremio manifest the home screen needs: identity plus the
/// catalog list (user-configured add-ons like MDBList expose their custom
/// catalogs — Marvel, actors, lists — here).
private struct AddonManifest: Decodable, SubtitleManifestCapable, @unchecked Sendable {
    let id: String
    let name: String?
    let types: [String]?
    let idPrefixes: [String]?
    let resources: [AddonManifestResource]?
    let catalogs: [AddonManifestCatalog]?
    let ratingSources: [AddonRatingSource]?

    enum CodingKeys: String, CodingKey {
        case id, name, types, idPrefixes, resources, catalogs, ratingSources
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        types = try container.decodeIfPresent([String].self, forKey: .types)
        idPrefixes = try container.decodeIfPresent([String].self, forKey: .idPrefixes)
        resources = try container.decodeIfPresent([AddonManifestResource].self, forKey: .resources)
        catalogs = try container.decodeValidElementsIfPresent(of: AddonManifestCatalog.self, forKey: .catalogs)
        ratingSources = try container.decodeIfPresent([AddonRatingSource].self, forKey: .ratingSources)
    }

    var displayName: String? {
        name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    var hasSubtitlesResource: Bool {
        (resources ?? []).contains { $0.name.caseInsensitiveCompare("subtitles") == .orderedSame }
    }

    // Work around an Xcode 27 beta LICM optimizer crash in this small manifest loop.
    @_optimize(none)
    func supportsResource(_ name: String, type: String, id: String) -> Bool {
        guard let resources, !resources.isEmpty else { return false }
        let fallbackTypes = types ?? []
        let fallbackPrefixes = idPrefixes ?? []
        for resource in resources {
            if resource.name.caseInsensitiveCompare(name) == .orderedSame,
               resource.supportsType(type, fallbackTypes: fallbackTypes),
               resource.supportsId(id, fallbackPrefixes: fallbackPrefixes) {
                return true
            }
        }
        return false
    }

    @_optimize(none)
    func hasExplicitSubtitlePrefix(for id: String, type: String) -> Bool {
        guard let resources, !resources.isEmpty else { return false }
        let fallbackTypes = types ?? []
        let fallbackPrefixes = idPrefixes ?? []
        for resource in resources where resource.name.caseInsensitiveCompare("subtitles") == .orderedSame {
            guard resource.supportsType(type, fallbackTypes: fallbackTypes) else { continue }
            if resource.matchesExplicitPrefix(id, fallbackPrefixes: fallbackPrefixes) {
                return true
            }
        }
        return false
    }
}

private final class SearchManifestLoadCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int
    private var manifests: [URL: AddonManifest] = [:]
    private var continuation: CheckedContinuation<[URL: AddonManifest], Never>?
    private var finished = false

    init(expectedCount: Int) {
        remaining = expectedCount
    }

    func wait() async -> [URL: AddonManifest] {
        await withCheckedContinuation { continuation in
            lock.lock()
            if finished {
                let snapshot = manifests
                lock.unlock()
                continuation.resume(returning: snapshot)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func record(_ manifest: AddonManifest?, for url: URL) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        if let manifest { manifests[url] = manifest }
        remaining -= 1
        let completed = remaining == 0
        if completed { finished = true }
        let pendingContinuation = completed ? continuation : nil
        if completed { continuation = nil }
        let snapshot = manifests
        lock.unlock()
        pendingContinuation?.resume(returning: snapshot)
    }

    func finish() {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let pendingContinuation = continuation
        continuation = nil
        let snapshot = manifests
        lock.unlock()
        pendingContinuation?.resume(returning: snapshot)
    }
}

private struct AddonManifestResource: Decodable {
    let name: String
    let types: [String]
    let idPrefixes: [String]?

    enum CodingKeys: String, CodingKey {
        case name
        case types
        case idPrefixes
    }

    init(from decoder: Decoder) throws {
        let singleValue = try decoder.singleValueContainer()
        if let value = try? singleValue.decode(String.self) {
            name = value
            types = []
            idPrefixes = nil
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? container.decode(String.self, forKey: .name)) ?? ""
        types = (try? container.decode([String].self, forKey: .types)) ?? []
        idPrefixes = try? container.decode([String].self, forKey: .idPrefixes)
    }

    func supportsType(_ type: String, fallbackTypes: [String]) -> Bool {
        let supportedTypes = types.isEmpty ? fallbackTypes : types
        guard !supportedTypes.isEmpty else { return true }
        if supportedTypes.contains(where: { AddonTransportUrls.isTypeEquivalent($0, type) }) {
            return true
        }
        if CinemetaCatalogRepository.isLiveContentType(type) {
            return supportedTypes.contains(where: { CinemetaCatalogRepository.isLiveContentType($0) })
        }
        return false
    }

    func supportsId(_ id: String, fallbackPrefixes: [String]) -> Bool {
        let prefixes = (idPrefixes?.isEmpty == false) ? (idPrefixes ?? []) : fallbackPrefixes
        guard !prefixes.isEmpty else { return true }
        return prefixes.contains { id.lowercased().hasPrefix($0.lowercased()) }
    }

    func matchesExplicitPrefix(_ id: String, fallbackPrefixes: [String]) -> Bool {
        let prefixes = (idPrefixes?.isEmpty == false) ? (idPrefixes ?? []) : fallbackPrefixes
        guard !prefixes.isEmpty else { return false }
        return prefixes.contains { id.lowercased().hasPrefix($0.lowercased()) }
    }
}

struct AddonManifestCatalog: Decodable {
    let type: String
    let id: String
    let name: String?
    let showInHome: Bool?
    let extra: [AddonManifestCatalogExtra]?
    let extraRequired: [String]?
    let posterShape: String?

    enum CodingKeys: String, CodingKey {
        case type, id, name, showInHome, extra, extraRequired
        case posterShape
        case poster_shape
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        showInHome = try container.decodeIfPresent(Bool.self, forKey: .showInHome)
        extra = try container.decodeIfPresent([AddonManifestCatalogExtra].self, forKey: .extra)
        extraRequired = try container.decodeIfPresent([String].self, forKey: .extraRequired)
        posterShape = try container.decodeIfPresent(String.self, forKey: .posterShape)
            ?? container.decodeIfPresent(String.self, forKey: .poster_shape)
    }

    /// An explicit manifest opt-out hides the row from Home. Older manifests
    /// omit this field, so they retain the existing required-extra behavior.
    var eligibleForHome: Bool {
        showInHome != false && eligibleForCollectionSource
    }

    /// Search-only catalogs belong to Search, and required extras beyond
    /// `genre` cannot be supplied by Home or the Collections source picker.
    var eligibleForCollectionSource: Bool {
        let required = requiredExtraNames
        if required.contains("search") { return false }
        return required.allSatisfy { $0 == "genre" }
    }

    /// Search requires a declared search extra, with no other required extras.
    var supportsSearch: Bool {
        let extras = extra ?? []
        return extras.contains { $0.name == "search" }
            && extras.allSatisfy { $0.name == "search" || $0.isRequired != true }
    }

    /// Mirrors the Android app's `supportsDiscover()`
    var supportsDiscover: Bool {
        let required = requiredExtraNames
        if required.contains("search") { return false }
        return required.allSatisfy { extraName in
            if extraName == "genre" {
                let genreExtra = extra?.first { $0.name.lowercased() == "genre" }
                return (genreExtra?.options?.isEmpty == false)
            }
            if extraName == "skip" { return true }
            return false
        }
    }

    var requiresGenre: Bool { requiredExtraNames.contains("genre") }

    /// First declared genre option, used to satisfy a required-genre catalog.
    var firstGenreOption: String? {
        extra?.first { $0.name.lowercased() == "genre" }?.options?.first
    }

    private var requiredExtraNames: [String] {
        let structured = (extra ?? []).filter { $0.isRequired == true }.map { $0.name.lowercased() }
        let legacy = (extraRequired ?? []).map { $0.lowercased() }
        return structured + legacy
    }
}

struct AddonManifestCatalogExtra: Decodable {
    let name: String
    let isRequired: Bool?
    let options: [String]?

    enum CodingKeys: String, CodingKey {
        case name, isRequired, options
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        isRequired = try container.decodeIfPresent(Bool.self, forKey: .isRequired)
        options = try container.decodeValidElementsIfPresent(of: String.self, forKey: .options)
    }
}

extension KeyedDecodingContainer {
    /// `decodeIfPresent` for a list, without the elements that fail to decode:
    /// one malformed catalog or option must not cost the add-on its whole manifest.
    func decodeValidElementsIfPresent<Element: Decodable>(of type: Element.Type, forKey key: Key) throws -> [Element]? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        var list = try nestedUnkeyedContainer(forKey: key)
        var elements: [Element] = []
        while !list.isAtEnd {
            if let element = try? list.decode(Element.self) {
                elements.append(element)
            } else {
                _ = try? list.decode(DiscardedJSONValue.self)
            }
        }
        return elements
    }
}

struct CinemetaMetaResponse: Decodable {
    let meta: CinemetaMeta
}

private struct StremioStreamAddon {
    let name: String
    let manifestURL: URL

    func streamURL(type: String, id: String) -> URL? {
        AddonTransportUrls.buildResourceURL(
            manifestURL: manifestURL,
            resource: "stream",
            type: type,
            id: id
        )
    }

    func metaURL(type: String, id: String) -> URL? {
        AddonTransportUrls.buildResourceURL(
            manifestURL: manifestURL,
            resource: "meta",
            type: type,
            id: id
        )
    }
}

struct StremioSubtitleAddon {
    let name: String
    let manifestURL: URL

    func subtitleURL(
        type: String,
        id: String,
        videoHash: String? = nil,
        videoSize: Int64? = nil,
        filename: String? = nil
    ) -> URL? {
        AddonTransportUrls.buildSubtitleURL(
            manifestURL: manifestURL,
            type: type,
            id: id,
            videoHash: videoHash,
            videoSize: videoSize,
            filename: filename
        )
    }
}

struct StremioSubtitleResponse: Decodable {
    let subtitles: [StremioStreamSubtitle]?

    enum CodingKeys: String, CodingKey {
        case subtitles
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.subtitles = try? container.decodeIfPresent([StremioStreamSubtitle].self, forKey: .subtitles)
    }

    init(subtitles: [StremioStreamSubtitle]?) {
        self.subtitles = subtitles
    }
}

struct StremioStreamSubtitle: Decodable {
    let url: String?
    let language: String?
    let lang: String?
    let title: String?
    let name: String?
    let id: String?
    let label: String?

    enum CodingKeys: String, CodingKey {
        case url, language, lang, title, name, id, label
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.url = try? container.decodeIfPresent(String.self, forKey: .url)
        self.language = try? container.decodeIfPresent(String.self, forKey: .language)
        self.lang = try? container.decodeIfPresent(String.self, forKey: .lang)
        self.title = try? container.decodeIfPresent(String.self, forKey: .title)
        self.name = try? container.decodeIfPresent(String.self, forKey: .name)
        if let str = try? container.decodeIfPresent(String.self, forKey: .id) {
            self.id = str
        } else if let num = try? container.decodeIfPresent(Int.self, forKey: .id) {
            self.id = String(num)
        } else if let dbl = try? container.decodeIfPresent(Double.self, forKey: .id) {
            self.id = String(Int(dbl))
        } else {
            self.id = nil
        }
        self.label = try? container.decodeIfPresent(String.self, forKey: .label)
    }

    init(url: String?, language: String?, lang: String?, title: String?, name: String?, id: String?, label: String?) {
        self.url = url
        self.language = language
        self.lang = lang
        self.title = title
        self.name = name
        self.id = id
        self.label = label
    }

    func toNuvioSubtitle(source: String? = nil) -> NuvioSubtitle? {
        guard let subtitleURL = cleaned(url) else { return nil }
        let subtitleLanguage = cleaned(language) ?? cleaned(lang) ?? "Unknown"
        return NuvioSubtitle(
            url: subtitleURL,
            language: subtitleLanguage,
            label: cleaned(label) ?? cleaned(title) ?? cleaned(name) ?? cleaned(id),
            source: source
        )
    }

    private func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private extension String {
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct CinemetaMeta: Decodable {
    let id: String
    let name: String
    let type: String?
    let description: String?
    let poster: String?
    let background: String?
    let logo: String?
    let imdbRating: FlexibleString?
    let genres: [String]?
    let genre: [String]?
    let releaseInfo: String?
    let year: String?
    let runtime: String?
    let cast: FlexibleStringArray?
    let director: FlexibleStringArray?
    let writer: FlexibleStringArray?
    let certification: String?
    let country: String?
    let language: String?
    let released: String?
    let moviedbId: Int?
    let status: String?
    let videos: [CinemetaVideo]?
    let trailers: [CinemetaTrailer]?
    let trailerStreams: [CinemetaTrailerStream]?
    let imdbId: String?
    let posterShape: String?
    let landscapePoster: String?

    enum CodingKeys: String, CodingKey {
        case id, name, type, description, poster, background, logo, imdbRating
        case genres, genre, releaseInfo, year, runtime, cast, director, writer, certification, country, language, released
        case ageRating, contentRating, rated
        case status, videos, trailers, trailerStreams
        case moviedbId = "moviedb_id"
        case imdbId = "imdb_id"
        case posterShape
        case poster_shape
        case landscapePoster
        case landscape_poster
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = (try? container.decode(String.self, forKey: .name)) ?? ""
        type = try? container.decodeIfPresent(String.self, forKey: .type)
        description = try? container.decodeIfPresent(String.self, forKey: .description)
        poster = try? container.decodeIfPresent(String.self, forKey: .poster)
        background = try? container.decodeIfPresent(String.self, forKey: .background)
        logo = try? container.decodeIfPresent(String.self, forKey: .logo)
        imdbRating = try? container.decodeIfPresent(FlexibleString.self, forKey: .imdbRating)
        genres = try? container.decodeIfPresent([String].self, forKey: .genres)
        genre = try? container.decodeIfPresent([String].self, forKey: .genre)
        releaseInfo = try? container.decodeIfPresent(String.self, forKey: .releaseInfo)
        year = try? container.decodeIfPresent(String.self, forKey: .year)
        runtime = try? container.decodeIfPresent(String.self, forKey: .runtime)
        cast = try? container.decodeIfPresent(FlexibleStringArray.self, forKey: .cast)
        director = try? container.decodeIfPresent(FlexibleStringArray.self, forKey: .director)
        writer = try? container.decodeIfPresent(FlexibleStringArray.self, forKey: .writer)
        certification = (try? container.decodeIfPresent(String.self, forKey: .certification))
            ?? (try? container.decodeIfPresent(String.self, forKey: .ageRating))
            ?? (try? container.decodeIfPresent(String.self, forKey: .contentRating))
            ?? (try? container.decodeIfPresent(String.self, forKey: .rated))
        country = try? container.decodeIfPresent(String.self, forKey: .country)
        language = try? container.decodeIfPresent(String.self, forKey: .language)
        released = try? container.decodeIfPresent(String.self, forKey: .released)
        moviedbId = try? container.decodeIfPresent(Int.self, forKey: .moviedbId)
        status = try? container.decodeIfPresent(String.self, forKey: .status)
        if var videosContainer = try? container.nestedUnkeyedContainer(forKey: .videos) {
            var parsedVideos: [CinemetaVideo] = []
            while !videosContainer.isAtEnd {
                if let video = try? videosContainer.decode(CinemetaVideo.self) {
                    parsedVideos.append(video)
                } else {
                    _ = try? videosContainer.decode(DiscardedJSONValue.self)
                }
            }
            videos = parsedVideos
        } else {
            videos = nil
        }
        trailers = try? container.decodeIfPresent([CinemetaTrailer].self, forKey: .trailers)
        trailerStreams = try? container.decodeIfPresent([CinemetaTrailerStream].self, forKey: .trailerStreams)
        imdbId = try? container.decodeIfPresent(String.self, forKey: .imdbId)
        posterShape = (try? container.decodeIfPresent(String.self, forKey: .posterShape))
            ?? (try? container.decodeIfPresent(String.self, forKey: .poster_shape))
        landscapePoster = (try? container.decodeIfPresent(String.self, forKey: .landscapePoster))
            ?? (try? container.decodeIfPresent(String.self, forKey: .landscape_poster))
    }

    func toMeta(fallbackType: String) -> NuvioMeta {
        NuvioMeta(
            id: id,
            name: name,
            description: description,
            posterUrl: poster,
            backgroundUrl: background,
            logoUrl: logo,
            imdbId: canonicalImdbId,
            tmdbId: moviedbId,
            type: type ?? fallbackType,
            year: parsedYear,
            genres: genres ?? genre,
            rating: parsedImdbRating,
            releaseInfo: releaseInfo ?? year,
            runtime: runtime,
            cast: cast?.values,
            director: director?.values,
            writer: writer?.values,
            certification: certification,
            country: country,
            language: language,
            released: released,
            status: status,
            videos: videos?.compactMap { $0.toVideo() },
            trailerYtIds: trailerYtIds,
            trailerStreams: directTrailerStreams,
            externalRatings: nil,
            posterShape: posterShape,
            isFromAddon: nil,
            landscapePosterUrl: landscapePoster?.trimmedNonEmpty
        )
    }

    private var canonicalImdbId: String? {
        NuvioMeta.canonicalImdbID(from: imdbId ?? "")
            ?? NuvioMeta.canonicalImdbID(from: id)
    }

    private var parsedImdbRating: Double? {
        guard let value = imdbRating.flatMap({ Double($0.value) }), value.isFinite, value > 0 else { return nil }
        return value
    }

    private var trailerYtIds: [String] {
        var seen: Set<String> = []
        let trailerIds = trailers?.compactMap { $0.youtubeId } ?? []
        let streamYtIds = trailerStreams?.compactMap { stream -> String? in
            if let directYt = stream.ytId?.trimmedNonEmpty {
                return directYt
            }
            if let rawUrl = stream.url?.trimmedNonEmpty,
               let parsedUrl = URL(string: rawUrl) {
                return YouTubeTrailerResolver.youtubeVideoId(from: parsedUrl)
            }
            return nil
        } ?? []
        return (trailerIds + streamYtIds)
            .filter { YouTubeTrailerResolver.isYouTubeVideoId($0) && seen.insert($0).inserted }
    }

    private var directTrailerStreams: [NuvioTrailerStream]? {
        guard let trailerStreams, !trailerStreams.isEmpty else { return nil }
        var seen: Set<String> = []
        let resolved = trailerStreams.compactMap { stream -> NuvioTrailerStream? in
            guard let rawUrl = stream.url?.trimmedNonEmpty,
                  let parsedUrl = URL(string: rawUrl),
                  let scheme = parsedUrl.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  !YouTubeTrailerResolver.isYouTubePageURL(parsedUrl),
                  seen.insert(rawUrl).inserted else {
                return nil
            }
            let headers = stream.behaviorHints?.proxyHeaders?.request?.filter {
                !$0.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return NuvioTrailerStream(
                url: rawUrl,
                title: stream.title?.trimmedNonEmpty,
                name: stream.name?.trimmedNonEmpty,
                requestHeaders: headers?.isEmpty == false ? headers : nil
            )
        }
        return resolved.isEmpty ? nil : resolved
    }

    private var parsedYear: Int? {
        let source = releaseInfo ?? year ?? released
        guard let source else { return nil }
        let digits = source.prefix(4)
        return Int(digits)
    }
}

/// Stremio add-ons disagree on the shape of the people fields. The spec — and
/// Cinemeta itself — sends `cast`/`director`/`writer` as string arrays, while
/// AIO Metadata sends a single comma-separated string. Because
/// `CinemetaCatalogResponse` decodes a whole page of metas at once, and a
/// Swift optional tolerates a missing value but not a mismatched type, one
/// non-conforming entry used to throw and drop the entire catalog row from
/// Home. Accepting both shapes keeps one optional field from invalidating the
/// complete response.
///
/// Not `private`: the test target reaches it through `@testable import`.
struct FlexibleStringArray: Decodable {
    let values: [String]

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if let array = try? container.decode([String].self) {
            // Spec-compliant data passes through untouched. Anything that
            // decoded before this type existed must still decode identically,
            // down to padding: CastCrewSection keys its rows by the name
            // itself, so silently normalising entries here could collide two
            // rows that are distinct today.
            values = array
            return
        }

        if let joined = try? container.decode(String.self) {
            // A scalar here is a joined list, so split it back apart rather
            // than surfacing "A, B, C" as one cast member.
            values = joined.split(separator: ",").compactMap {
                String($0).trimmedNonEmpty
            }
            return
        }

        // Any other shape (numbers, objects) is dropped rather than thrown: a
        // malformed optional field must never cost us the catalog row.
        values = []
    }
}

// Internal so `CinemetaMeta` can stay Decodable for the test target.
struct CinemetaTrailer: Decodable {
    let source: String?
    let ytId: String?

    var youtubeId: String? {
        (source ?? ytId)?.trimmedNonEmpty
    }
}

struct CinemetaTrailerStream: Decodable {
    let ytId: String?
    let url: String?
    let title: String?
    let name: String?
    let behaviorHints: StreamAddonBehaviorHints?

    enum CodingKeys: String, CodingKey {
        case ytId, url, title, name, behaviorHints
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ytId = try? container.decodeIfPresent(String.self, forKey: .ytId)
        url = try? container.decodeIfPresent(String.self, forKey: .url)
        title = try? container.decodeIfPresent(String.self, forKey: .title)
        name = try? container.decodeIfPresent(String.self, forKey: .name)
        behaviorHints = try? container.decodeIfPresent(StreamAddonBehaviorHints.self, forKey: .behaviorHints)
    }
}

struct CinemetaVideo: Decodable {
    let id: String?
    let name: String?
    let title: String?
    let season: Int?
    let episode: Int?
    let number: Int?
    let thumbnail: String?
    let overview: String?
    let description: String?
    let released: String?
    let firstAired: String?
    // Cinemeta's /meta endpoint sends rating as a String ("7.7"), but its
    // catalog endpoint sends it as a number — decode either form.
    let rating: FlexibleString?

    enum CodingKeys: String, CodingKey {
        case id, name, title, season, episode, number, thumbnail, overview, description, released, firstAired, rating
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedId = (try? container.decodeIfPresent(FlexibleString.self, forKey: .id))?.value
        id = (decodedId?.isEmpty == false) ? decodedId : nil
        name = try? container.decodeIfPresent(String.self, forKey: .name)
        title = try? container.decodeIfPresent(String.self, forKey: .title)
        season = (try? container.decodeIfPresent(FlexibleInt.self, forKey: .season))?.value
        episode = (try? container.decodeIfPresent(FlexibleInt.self, forKey: .episode))?.value
        number = (try? container.decodeIfPresent(FlexibleInt.self, forKey: .number))?.value
        thumbnail = try? container.decodeIfPresent(String.self, forKey: .thumbnail)
        overview = try? container.decodeIfPresent(String.self, forKey: .overview)
        description = try? container.decodeIfPresent(String.self, forKey: .description)
        released = try? container.decodeIfPresent(String.self, forKey: .released)
        firstAired = try? container.decodeIfPresent(String.self, forKey: .firstAired)
        rating = try? container.decodeIfPresent(FlexibleString.self, forKey: .rating)
    }

    func toVideo() -> NuvioVideo? {
        // Skip entries without a usable season/episode (e.g. malformed extras).
        guard let season, let episodeNumber = episode ?? number else { return nil }
        return NuvioVideo(
            id: id ?? "\(season):\(episodeNumber)",
            title: name ?? title ?? "Episode \(episodeNumber)",
            season: season,
            episode: episodeNumber,
            thumbnail: thumbnail,
            overview: overview ?? description,
            released: released ?? firstAired,
            rating: normalizedRating
        )
    }

    /// Drop empty / zero ratings (catalog entries report "0") so the UI can fall
    /// back to the series-level rating instead of showing a meaningless 0.
    private var normalizedRating: String? {
        guard let raw = rating?.value.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if let numeric = Double(raw), numeric <= 0 { return nil }
        return raw
    }
}

private struct DiscardedJSONValue: Decodable {
    init(from decoder: Decoder) throws {
        _ = try? decoder.singleValueContainer()
    }
}

/// Decodes an integer that may arrive as an Int, an integral Double, or a numeric String.
struct FlexibleInt: Decodable {
    let value: Int

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self),
                  double.isFinite,
                  double == double.rounded(),
                  double >= Double(Int.min),
                  double <= Double(Int.max) {
            value = Int(double)
        } else if let string = try? container.decode(String.self),
                  let parsed = Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) {
            value = parsed
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected integer")
        }
    }
}

/// Decodes a JSON value that may arrive as either a string or a number.
/// Internal so `CinemetaVideo` can expose it to the test target.
struct FlexibleString: Decodable {
    let value: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            value = string
        } else if let double = try? container.decode(Double.self) {
            value = double == double.rounded() ? String(Int(double)) : String(double)
        } else {
            value = ""
        }
    }
}

/// In-memory mock catalog for unit tests and SwiftUI previews
class MockCatalogRepository: CatalogRepository {
    private var mockCachedMetadata: [String: NuvioMeta] = [:]

    func cacheCatalogMetadata(_ meta: NuvioMeta) {
        mockCachedMetadata[meta.id] = meta
        if let imdbId = meta.imdbId, !imdbId.isEmpty {
            mockCachedMetadata[imdbId] = meta
        }
    }

    func cachedMetadata(for id: String) -> NuvioMeta? {
        mockCachedMetadata[id]
    }

    func getCollectionFolderItems(sources: [NuvioCollectionCatalogSource], limit: Int) async -> [NuvioMeta] {
        []
    }


    // Mock data
    private let mockGenres = [
        "action", "adventure", "animation", "biography", "comedy",
        "crime", "documentary", "drama", "family", "fantasy",
        "film-noir", "history", "horror", "music", "musical",
        "mystery", "romance", "sci-fi", "sport", "thriller",
        "war", "western"
    ]

    private func generateMockMeta(id: String, type: String) -> NuvioMeta {
        let genres = mockGenres.shuffled().prefix(Int.random(in: 2...4))
        return NuvioMeta(
            id: id,
            name: "Sample \(type.capitalized) \(id)",
            description: "This is a sample \(type) with ID \(id). Lorem ipsum dolor sit amet, consectetur adipiscing elit.",
            posterUrl: "https://via.placeholder.com/300x450/1a1a1a/ffffff?text=\(type)+\(id)",
            backgroundUrl: "https://via.placeholder.com/1920x1080/1a1a1a/ffffff?text=BG",
            logoUrl: nil,
            imdbId: "tt\(String(format: "%07d", Int.random(in: 1...9999999)))",
            tmdbId: Int.random(in: 1...999999),
            type: type,
            year: Int.random(in: 2010...2024),
            genres: Array(genres),
            rating: Double.random(in: 6.0...9.5),
            releaseInfo: nil,
            runtime: "\(Int.random(in: 90...180)) min",
            cast: ["Actor 1", "Actor 2", "Actor 3"],
            director: ["Director Name"],
            writer: ["Writer Name"],
            certification: "PG-13",
            country: "USA",
            released: nil
        )
    }

    func getHomeCatalogs() async throws -> [NuvioCatalog] {
        // Simulate network delay
        try await Task.sleep(nanoseconds: 500_000_000) // 0.5 seconds

        return [
            NuvioCatalog(
                id: "trending_movies",
                name: "Trending Movies",
                description: "Popular movies right now",
                itemIds: (1...20).map { "movie_\($0)" },
                contentType: "movie",
                catalogId: "top"
            ),
            NuvioCatalog(
                id: "trending_series",
                name: "Trending Series",
                description: "Popular series right now",
                itemIds: (1...20).map { "series_\($0)" },
                contentType: "series",
                catalogId: "top"
            )
        ]
    }

    func getMetadata(id: String, type: String) async throws -> NuvioMeta {
        // Simulate network delay
        try await Task.sleep(nanoseconds: 300_000_000) // 0.3 seconds

        let resolvedType = type.isEmpty ? (id.hasPrefix("movie") ? "movie" : "series") : type
        return generateMockMeta(id: id, type: resolvedType)
    }

    // Declared in the class body (rather than relying on the protocol-extension
    // default) so test stubs can override it to answer specific /meta records.
    func refreshMetadata(id: String, type: String) async throws -> NuvioMeta {
        try await getMetadata(id: id, type: type)
    }

    func getStreams(id: String, type: String) async throws -> [NuvioStream] {
        // Simulate network delay
        try await Task.sleep(nanoseconds: 500_000_000) // 0.5 seconds

        return [
            NuvioStream(
                url: "https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/BigBuckBunny.mp4",
                name: "HD Stream",
                description: "1080p",
                addonName: "Sample Addon"
            ),
            NuvioStream(
                url: "https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/BigBuckBunny.mp4",
                name: "4K Stream",
                description: "2160p",
                addonName: "Sample Addon"
            )
        ]
    }

    func search(query: String) async throws -> [NuvioMeta] {
        // Simulate network delay
        try await Task.sleep(nanoseconds: 400_000_000) // 0.4 seconds

        guard !query.isEmpty else { return [] }

        // Return mock search results
        let movieResults = (1...5).map { generateMockMeta(id: "search_movie_\($0)", type: "movie") }
        let seriesResults = (1...5).map { generateMockMeta(id: "search_series_\($0)", type: "series") }

        return movieResults + seriesResults
    }

    func searchWithOutcome(query: String) async throws -> CatalogSearchOutcome {
        CatalogSearchOutcome(results: try await search(query: query), isComplete: true)
    }

    func searchProgressively(query: String) -> AsyncThrowingStream<CatalogSearchProgress, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let outcome = try await self.searchWithOutcome(query: query)
                    guard !Task.isCancelled else {
                        continuation.finish()
                        return
                    }
                    continuation.yield(CatalogSearchProgress(
                        results: outcome.results,
                        isFinal: true,
                        isComplete: outcome.isComplete,
                        reason: outcome.reason
                    ))
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func browseCatalog(
        contentType: String,
        catalogId: String,
        page: Int,
        genre: String?,
        year: Int?,
        sort: String?
    ) async throws -> CatalogPage {
        // Simulate network delay
        try await Task.sleep(nanoseconds: 600_000_000) // 0.6 seconds

        // Generate 20 items per page (standard pagination size)
        let startIndex = (page - 1) * 20 + 1
        let endIndex = page * 20

        let items = (startIndex...endIndex).map { index in
            var meta = generateMockMeta(id: "\(contentType)_\(index)", type: contentType)

            // Filter by genre if specified
            if let genre = genre {
                meta = NuvioMeta(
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
                    genres: [genre] + (meta.genres?.filter { $0 != genre } ?? []),
                    rating: meta.rating,
                    releaseInfo: meta.releaseInfo,
                    runtime: meta.runtime,
                    cast: meta.cast,
                    director: meta.director,
                    writer: meta.writer,
                    certification: meta.certification,
                    country: meta.country,
                    released: meta.released
                )
            }

            // Filter by year if specified
            if let year = year {
                meta = NuvioMeta(
                    id: meta.id,
                    name: meta.name,
                    description: meta.description,
                    posterUrl: meta.posterUrl,
                    backgroundUrl: meta.backgroundUrl,
                    logoUrl: meta.logoUrl,
                    imdbId: meta.imdbId,
                    tmdbId: meta.tmdbId,
                    type: meta.type,
                    year: year,
                    genres: meta.genres,
                    rating: meta.rating,
                    releaseInfo: meta.releaseInfo,
                    runtime: meta.runtime,
                    cast: meta.cast,
                    director: meta.director,
                    writer: meta.writer,
                    certification: meta.certification,
                    country: meta.country,
                    released: meta.released
                )
            }

            return meta
        }

        // Simulate having more pages (limit to 5 pages for demo)
        let hasMore = page < 5

        return CatalogPage(
            items: items,
            hasMore: hasMore,
            page: page,
            nextSkip: page * 20
        )
    }

    func browseCatalog(
        contentType: String,
        catalogId: String,
        skip: Int,
        genre: String?
    ) async throws -> CatalogPage {
        try await Task.sleep(nanoseconds: 600_000_000)

        let startIndex = skip + 1
        let endIndex = skip + 20
        let items = (startIndex...endIndex).map { index in
            generateMockMeta(id: "\(contentType)_\(index)", type: contentType)
        }

        return CatalogPage(
            items: items,
            hasMore: skip + items.count < 100,
            page: (skip / 20) + 1,
            nextSkip: skip + items.count
        )
    }

    func getGenres(contentType: String) async throws -> [String] {
        // Simulate network delay
        try await Task.sleep(nanoseconds: 200_000_000) // 0.2 seconds

        return mockGenres
    }

    func getDiscoverSources() async -> [DiscoverCatalogOption] {
        [
            DiscoverCatalogOption(
                key: "mock:movie:top",
                addonId: "mock.addon",
                addonName: "Mock Addon",
                manifestURL: URL(string: "https://example.com/manifest.json")!,
                type: "movie",
                catalogId: "top",
                catalogName: "Popular Movies",
                genreOptions: mockGenres,
                genreRequired: false,
                supportsPagination: true
            ),
            DiscoverCatalogOption(
                key: "mock:series:top",
                addonId: "mock.addon",
                addonName: "Mock Addon",
                manifestURL: URL(string: "https://example.com/manifest.json")!,
                type: "series",
                catalogId: "top",
                catalogName: "Popular Series",
                genreOptions: mockGenres,
                genreRequired: false,
                supportsPagination: true
            )
        ]
    }

    func browseDiscover(
        option: DiscoverCatalogOption,
        page: Int,
        genre: String?
    ) async throws -> CatalogPage {
        try await browseCatalog(
            contentType: option.type,
            catalogId: option.catalogId,
            page: page,
            genre: genre,
            year: nil,
            sort: nil
        )
    }
}

/// The first of two answers to reach `finish`; the other is dropped.
private final class FirstValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?
    private var finished = false

    func start(_ continuation: CheckedContinuation<T?, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func finish(_ value: T?) {
        lock.lock()
        guard !finished, let continuation else {
            lock.unlock()
            return
        }
        finished = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(returning: value)
    }
}

struct SubtitleLookupContext: Equatable, Sendable {
    let tmdbId: Int?
    let title: String?
    let year: Int?
    let season: Int?
    let episode: Int?
    let filename: String?

    init(
        tmdbId: Int? = nil,
        title: String? = nil,
        year: Int? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        filename: String? = nil
    ) {
        self.tmdbId = tmdbId
        self.title = title
        self.year = year
        self.season = season
        self.episode = episode
        self.filename = filename
    }
}

protocol SubtitleManifestCapable {
    var hasSubtitlesResource: Bool { get }
    func supportsResource(_ name: String, type: String, id: String) -> Bool
    func hasExplicitSubtitlePrefix(for id: String, type: String) -> Bool
}

extension SubtitleManifestCapable {
    var hasSubtitlesResource: Bool { true }
}

struct SubtitleQueryPlan: Equatable, Sendable {
    enum Strategy: Equatable, Sendable {
        case standard
        case anime
        case addonPrefixed
    }

    let rawID: String
    let subtitleType: String
    let strategy: Strategy
    let isSynthetic: Bool
    let candidates: [String]
    let animeAlternatives: [String]
    let pluginVideoID: String?

    func requestID(
        for manifest: any SubtitleManifestCapable,
        allowSyntheticExtrasFallback: Bool = false
    ) -> String? {
        guard manifest.hasSubtitlesResource else { return nil }
        switch strategy {
        case .anime:
            if manifest.supportsResource("subtitles", type: subtitleType, id: rawID) {
                return rawID
            }
            return animeAlternatives.first {
                manifest.supportsResource("subtitles", type: subtitleType, id: $0)
            }
        case .addonPrefixed:
            if manifest.hasExplicitSubtitlePrefix(for: rawID, type: subtitleType) {
                return rawID
            }
            if let match = candidates.first(where: {
                manifest.supportsResource("subtitles", type: subtitleType, id: $0)
            }) {
                return match
            }
            return animeAlternatives.first {
                manifest.supportsResource("subtitles", type: subtitleType, id: $0)
            }
        case .standard:
            if let match = candidates.first(where: {
                manifest.supportsResource("subtitles", type: subtitleType, id: $0)
            }) {
                return match
            }
            if isSynthetic && candidates.isEmpty && allowSyntheticExtrasFallback
                && manifest.supportsResource("subtitles", type: subtitleType, id: rawID) {
                return rawID
            }
            return animeAlternatives.first {
                manifest.supportsResource("subtitles", type: subtitleType, id: $0)
            }
        }
    }
}

enum SubtitleLookupResolver {
    private static let syntheticPrefixes = [
        "plex-", "plex:", "jellyfin-", "jellyfin:", "emby-", "emby:", "cloud:", "iptv-vod:", "iptv:", "smb:"
    ]
    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "avi", "mov", "webm", "ts", "m4v", "wmv", "iso", "img", "mpg", "mpeg", "flv", "m2ts"
    ]

    static func isSyntheticPlaybackID(_ id: String) -> Bool {
        let lower = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return syntheticPrefixes.contains { lower.hasPrefix($0) }
    }

    private static func isCloudID(_ id: String) -> Bool {
        id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("cloud:")
    }

    static func parseMediaFilename(_ filename: String, parentPath: String = "") -> ParsedMediaName? {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let ext = (trimmed as NSString).pathExtension.lowercased()
        let parseInput = videoExtensions.contains(ext) ? trimmed : "\(trimmed).mkv"
        return MediaFilenameParser.parse(filename: parseInput, parentPath: parentPath)
    }

    static func cleanTitleSearchTarget(
        title: String?,
        year: Int?,
        filename: String?,
        isSeries: Bool
    ) -> [(title: String, year: Int?, isSeries: Bool)] {
        var targets: [(title: String, year: Int?, isSeries: Bool)] = []
        var seen = Set<String>()

        func appendTarget(_ rawTitle: String, _ targetYear: Int?, _ targetSeries: Bool) {
            let clean = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            let key = "\(targetSeries)|\(clean.lowercased())|\(targetYear ?? -1)"
            if seen.insert(key).inserted {
                targets.append((clean, targetYear, targetSeries))
            }
        }

        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            let ext = (title as NSString).pathExtension.lowercased()
            let looksLikeReleaseFilename = videoExtensions.contains(ext)
                || (!title.contains(" ") && title.contains("."))
            if looksLikeReleaseFilename, let parsed = parseMediaFilename(title) {
                appendTarget(parsed.title, year ?? parsed.year, isSeries || parsed.isSeries)
            } else {
                let (strippedTitle, parenYear) = strippingTrailingYear(from: title)
                appendTarget(strippedTitle, year ?? parenYear, isSeries)
            }
        }

        if let filename = filename?.trimmingCharacters(in: .whitespacesAndNewlines), !filename.isEmpty,
           let parsed = parseMediaFilename(filename) {
            appendTarget(parsed.title, year ?? parsed.year, isSeries || parsed.isSeries)
        }

        return targets
    }

    private static func strippingTrailingYear(from title: String) -> (String, Int?) {
        let pattern = #"^(.*?)\s*[\(\[]?(19\d{2}|20\d{2})[\)\]]?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let nameRange = Range(match.range(at: 1), in: title),
              let yearRange = Range(match.range(at: 2), in: title),
              let parsedYear = Int(title[yearRange]) else {
            return (title, nil)
        }
        let cleaned = String(title[nameRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 2 else { return (title, nil) }
        return (cleaned, parsedYear)
    }

    static func resolvePlan(
        id: String,
        type: String,
        filename: String? = nil,
        context: SubtitleLookupContext? = nil,
        manifests: [any SubtitleManifestCapable] = [],
        resolveTmdbToImdb: @escaping @Sendable (Int, String) async -> String? = { tmdbId, type in
            await CinemetaCatalogRepository.resolveImdbFromTmdb(tmdbId: tmdbId, type: type)
        },
        resolveSimklToImdb: @escaping @Sendable (String, String) async -> String? = { simklID, type in
            await SimklDetailsService.resolveImdbID(simklID: simklID, type: type)
        },
        resolveTraktToImdb: @escaping @Sendable (String, Bool) async -> String? = { slug, isSeries in
            await TraktDetailsService.resolveImdbFromSlug(slug, isSeries: isSeries)
        },
        resolveWetrakrToImdb: @escaping @Sendable (String, Bool) async -> String? = { wetrakrID, isSeries in
            guard let token = WeTrakrRuntimeSession.authenticatedState()?.accessToken,
                  !token.isEmpty else { return nil }
            let clientID = WeTrakrConfig.clientID(in: ProfileSettings.current)
            return await WeTrakrProgressService.resolveExternalID(
                wetrakrID: wetrakrID,
                isSeries: isSeries,
                token: token,
                clientID: clientID
            )
        },
        resolveTitleToImdb: @escaping @Sendable (String, Int?, Bool) async -> String? = { title, year, isSeries in
            await CinemetaCatalogRepository.resolveBestImdbFromCinemetaSearch(
                title: title,
                year: year,
                isSeries: isSeries
            )
        },
        resolveAnimeAlternatives: @escaping @Sendable (String) async -> [String] = { videoId in
            await AniListStreamIds.alternatives(for: videoId)
        },
        resolveCinemetaAnimeAlternatives: @escaping @Sendable (String) async -> [String] = { videoId in
            await AniListStreamIds.cinemetaAlternatives(for: videoId)
        }
    ) async -> SubtitleQueryPlan {
        let baseId = StreamsRepository.baseContentId(from: id)
        let idSE = StreamsRepository.seasonEpisode(fromVideoId: id)
        let effectiveFilename = filename ?? context?.filename
        let parsedFilename = effectiveFilename.flatMap { parseMediaFilename($0) }
        let cloudFile = isCloudID(baseId)
        let season = idSE.season ?? context?.season ?? (cloudFile ? parsedFilename?.season : nil)
        let episode = idSE.episode ?? context?.episode ?? (cloudFile ? parsedFilename?.episode : nil)
        let inferredSeries = NuvioMeta.isSeriesType(type)
            || (cloudFile && season != nil && episode != nil)
        let subtitleType = inferredSeries ? "series" : "movie"

        func appendingEpisode(_ rootId: String) -> String {
            guard subtitleType == "series",
                  let season, let episode,
                  season >= 0, episode > 0,
                  StreamsRepository.seasonEpisode(fromVideoId: rootId).season == nil else {
                return rootId
            }
            return "\(rootId):\(season):\(episode)"
        }

        if AniListMetaBuilder.isAniListID(id) || AnimeSource.isOtherSourceTitle(id) {
            let someoneNeeds = manifests.contains {
                $0.hasSubtitlesResource && !$0.supportsResource("subtitles", type: subtitleType, id: id)
            }
            let alternatives = someoneNeeds ? await resolveAnimeAlternatives(id) : []
            let pluginID = alternatives.first { $0.hasPrefix("tt") } ?? id
            return SubtitleQueryPlan(
                rawID: id,
                subtitleType: subtitleType,
                strategy: .anime,
                isSynthetic: false,
                candidates: [id],
                animeAlternatives: alternatives,
                pluginVideoID: pluginID
            )
        }

        if let addonImdb = StreamsRepository.imdbRequestID(forAddonPrefixed: id) {
            let canonicalAddonImdb = appendingEpisode(addonImdb)
            let someoneNeeds = manifests.contains {
                $0.hasSubtitlesResource && !$0.supportsResource("subtitles", type: subtitleType, id: canonicalAddonImdb)
            }
            let animeAlts = someoneNeeds ? await resolveCinemetaAnimeAlternatives(canonicalAddonImdb) : []
            return SubtitleQueryPlan(
                rawID: id,
                subtitleType: subtitleType,
                strategy: .addonPrefixed,
                isSynthetic: false,
                candidates: [canonicalAddonImdb],
                animeAlternatives: animeAlts,
                pluginVideoID: canonicalAddonImdb
            )
        }

        if let directImdb = NuvioMeta.canonicalImdbID(from: baseId) {
            let canonical = appendingEpisode(directImdb)
            let someoneNeeds = manifests.contains {
                $0.hasSubtitlesResource && !$0.supportsResource("subtitles", type: subtitleType, id: canonical)
            }
            let animeAlts = someoneNeeds ? await resolveCinemetaAnimeAlternatives(canonical) : []
            return SubtitleQueryPlan(
                rawID: id,
                subtitleType: subtitleType,
                strategy: .standard,
                isSynthetic: false,
                candidates: [canonical],
                animeAlternatives: animeAlts,
                pluginVideoID: canonical
            )
        }

        let isSynthetic = isSyntheticPlaybackID(baseId)
        let lowerBase = baseId.lowercased()
        let tmdbNum: Int? = lowerBase.hasPrefix("tmdb:")
            ? Int(baseId.dropFirst(5))
            : context?.tmdbId

        var imdb: String? = nil
        if let tmdbNum, tmdbNum > 0 {
            imdb = await resolveTmdbToImdb(tmdbNum, subtitleType)
        } else if lowerBase.hasPrefix("simkl:") {
            imdb = await resolveSimklToImdb(String(baseId.dropFirst(6)), subtitleType)
        } else if lowerBase.hasPrefix("trakt:") {
            imdb = await resolveTraktToImdb(String(baseId.dropFirst(6)), subtitleType == "series")
        } else if lowerBase.hasPrefix("wetrakr:") {
            imdb = await resolveWetrakrToImdb(String(baseId.dropFirst(8)), subtitleType == "series")
        }

        if imdb == nil {
            let targets = cleanTitleSearchTarget(
                title: context?.title,
                year: context?.year,
                filename: effectiveFilename,
                isSeries: subtitleType == "series"
            )
            for target in targets {
                guard !Task.isCancelled else { break }
                if let found = await resolveTitleToImdb(target.title, target.year, target.isSeries) {
                    imdb = found
                    break
                }
            }
        }

        let resolvedImdb = imdb
            .flatMap(NuvioMeta.canonicalImdbID(from:))
            .map(appendingEpisode)
        let resolvedTmdb = tmdbNum
            .flatMap { $0 > 0 ? appendingEpisode("tmdb:\($0)") : nil }

        var candidates: [String] = []
        for candidate in [resolvedImdb, resolvedTmdb, isSynthetic ? nil : id].compactMap({ $0 }) {
            if !candidates.contains(candidate) {
                candidates.append(candidate)
            }
        }
        let pluginID = resolvedImdb ?? resolvedTmdb ?? (isSynthetic ? nil : id)

        return SubtitleQueryPlan(
            rawID: id,
            subtitleType: subtitleType,
            strategy: .standard,
            isSynthetic: isSynthetic,
            candidates: candidates,
            animeAlternatives: [],
            pluginVideoID: pluginID
        )
    }
}

/// Shared metadata/artwork enrichment resolver for Cloud files, synthetic
/// library titles missing server posters, and Continue Watching repair passes.
enum MetadataFallbackResolver {
    static let defaultTimeoutSeconds: TimeInterval = 1.5

    static func metahubFallbackPosterURL(for imdbID: String) -> String {
        "https://images.metahub.space/poster/small/\(imdbID)/img"
    }

    static func ensurePosterIfIMDbPresent(_ meta: NuvioMeta) -> NuvioMeta {
        if let existing = meta.posterUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            return meta
        }
        guard let imdb = (meta.imdbId.flatMap(NuvioMeta.canonicalImdbID(from:))
            ?? NuvioMeta.canonicalImdbID(from: meta.id)) else {
            return meta
        }
        return meta.withPosterUrl(metahubFallbackPosterURL(for: imdb))
    }

    static func searchTargets(
        title: String?,
        year: Int?,
        filename: String?,
        extraTitles: [String] = [],
        isSeries: Bool,
        excludingRawID rawID: String
    ) -> [(title: String, year: Int?, isSeries: Bool)] {
        var combined: [(title: String, year: Int?, isSeries: Bool)] = []
        var seen = Set<String>()

        func appendFrom(_ targets: [(title: String, year: Int?, isSeries: Bool)]) {
            for target in targets {
                let clean = target.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty,
                      clean.caseInsensitiveCompare(rawID) != .orderedSame,
                      !SubtitleLookupResolver.isSyntheticPlaybackID(clean) else { continue }
                let key = "\(target.isSeries)|\(clean.lowercased())|\(target.year ?? -1)"
                if seen.insert(key).inserted {
                    combined.append((clean, target.year, target.isSeries))
                }
            }
        }

        appendFrom(SubtitleLookupResolver.cleanTitleSearchTarget(
            title: title,
            year: year,
            filename: filename,
            isSeries: isSeries
        ))
        for extra in extraTitles {
            appendFrom(SubtitleLookupResolver.cleanTitleSearchTarget(
                title: extra,
                year: year,
                filename: nil,
                isSeries: isSeries
            ))
        }
        return combined
    }

    static func resolve(
        id: String,
        type: String,
        baseMeta: NuvioMeta? = nil,
        filename: String? = nil,
        extraTitles: [String] = [],
        timeoutSeconds: TimeInterval? = nil,
        resolveTmdbToImdb: @escaping @Sendable (Int, String) async -> String? = { tmdbId, metaType in
            await CinemetaCatalogRepository.resolveImdbFromTmdb(tmdbId: tmdbId, type: metaType)
        },
        resolveTitleToImdb: @escaping @Sendable (String, Int?, Bool) async -> String? = { title, year, isSeries in
            await CinemetaCatalogRepository.resolveBestImdbFromCinemetaSearch(
                title: title,
                year: year,
                isSeries: isSeries
            )
        },
        fetchMetadata: @escaping @Sendable (String, String) async -> NuvioMeta? = { lookupID, lookupType in
            try? await CinemetaCatalogRepository().getMetadata(id: lookupID, type: lookupType)
        }
    ) async -> NuvioMeta? {
        guard !Task.isCancelled else { return nil }
        if let timeoutSeconds, timeoutSeconds > 0 {
            enum Outcome {
                case completed(NuvioMeta?)
                case timedOut
            }
            return await withTaskGroup(of: Outcome.self) { group in
                group.addTask {
                    let result = await resolveCore(
                        id: id,
                        type: type,
                        baseMeta: baseMeta,
                        filename: filename,
                        extraTitles: extraTitles,
                        resolveTmdbToImdb: resolveTmdbToImdb,
                        resolveTitleToImdb: resolveTitleToImdb,
                        fetchMetadata: fetchMetadata
                    )
                    return .completed(result)
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                    return .timedOut
                }
                defer { group.cancelAll() }
                while let first = await group.next() {
                    switch first {
                    case .completed(let resolved):
                        return resolved
                    case .timedOut:
                        return nil
                    }
                }
                return nil
            }
        }
        return await resolveCore(
            id: id,
            type: type,
            baseMeta: baseMeta,
            filename: filename,
            extraTitles: extraTitles,
            resolveTmdbToImdb: resolveTmdbToImdb,
            resolveTitleToImdb: resolveTitleToImdb,
            fetchMetadata: fetchMetadata
        )
    }

    private static func resolveCore(
        id: String,
        type: String,
        baseMeta: NuvioMeta?,
        filename: String?,
        extraTitles: [String],
        resolveTmdbToImdb: @escaping @Sendable (Int, String) async -> String?,
        resolveTitleToImdb: @escaping @Sendable (String, Int?, Bool) async -> String?,
        fetchMetadata: @escaping @Sendable (String, String) async -> NuvioMeta?
    ) async -> NuvioMeta? {
        guard !Task.isCancelled else { return nil }
        let baseId = StreamsRepository.baseContentId(from: id)
        let isSeries = baseMeta?.isSeries == true || NuvioMeta.isSeriesType(type)
        let metaType = isSeries ? "series" : "movie"

        if let directImdb = baseMeta?.imdbId.flatMap(NuvioMeta.canonicalImdbID(from:))
            ?? NuvioMeta.canonicalImdbID(from: baseId) {
            if let fetched = await fetchMetadata(directImdb, metaType) {
                return ensurePosterIfIMDbPresent(fetched)
            }
            return baseMeta.map { ensurePosterIfIMDbPresent($0.withImdbId(directImdb)) }
        }

        let lowerBase = baseId.lowercased()
        let tmdbNum: Int? = lowerBase.hasPrefix("tmdb:")
            ? Int(baseId.dropFirst(5))
            : baseMeta?.tmdbId
        if let tmdbNum, tmdbNum > 0 {
            if let imdb = await resolveTmdbToImdb(tmdbNum, metaType),
               let canonicalImdb = NuvioMeta.canonicalImdbID(from: imdb) {
                if let fetched = await fetchMetadata(canonicalImdb, metaType) {
                    return ensurePosterIfIMDbPresent(fetched.withTmdbId(fetched.tmdbId ?? tmdbNum))
                }
                return ensurePosterIfIMDbPresent(
                    (baseMeta ?? NuvioMeta(id: canonicalImdb, name: baseMeta?.name ?? canonicalImdb, type: metaType))
                        .withImdbId(canonicalImdb)
                        .withTmdbId(tmdbNum)
                )
            }
            if let tmdbFetched = await fetchMetadata("tmdb:\(tmdbNum)", metaType) {
                return ensurePosterIfIMDbPresent(tmdbFetched)
            }
        }

        let targets = searchTargets(
            title: baseMeta?.name,
            year: baseMeta?.year,
            filename: filename,
            extraTitles: extraTitles,
            isSeries: isSeries,
            excludingRawID: baseId
        )
        for target in targets {
            guard !Task.isCancelled else { break }
            let targetType = target.isSeries ? "series" : "movie"
            if let imdb = await resolveTitleToImdb(target.title, target.year, target.isSeries),
               let canonicalImdb = NuvioMeta.canonicalImdbID(from: imdb) {
                if let fetched = await fetchMetadata(canonicalImdb, targetType) {
                    return ensurePosterIfIMDbPresent(fetched)
                }
                return NuvioMeta(
                    id: canonicalImdb,
                    name: target.title,
                    posterUrl: metahubFallbackPosterURL(for: canonicalImdb),
                    imdbId: canonicalImdb,
                    tmdbId: nil,
                    type: targetType,
                    year: target.year
                )
            }
        }

        return nil
    }
}
