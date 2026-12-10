import Foundation
import CryptoKit

/// A channel imported from one configured source. The source ID must be a
/// locally generated, stable identifier, not a playlist URL or credential.
struct IPTVChannel: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let sourceID: String
    let name: String
    let streamURL: URL
    let guideID: String?
    let logoURL: URL?
    let group: String?
    var catchupInfo: IPTVCatchupInfo? = nil
}

enum IPTVChannelImporter {
    /// Resolve channel and logo links relative to the final playlist URL.
    /// Ignore malformed entries without discarding other channels. Channel IDs
    /// do not expose raw stream URLs, which often include provider credentials.
    static func channels(
        from playlists: [IPTVPlaylistParser.Playlist],
        sourceID: String,
        baseURL: URL?
    ) throws -> [IPTVChannel] {
        guard !sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        var result: [IPTVChannel] = []
        var seen = Set<String>()
        var processedStreams = 0
        for playlist in playlists {
            for stream in playlist.streams {
                processedStreams += 1
                if processedStreams.isMultiple(of: 512) { try Task.checkCancellation() }
                guard processedStreams <= IPTVImportLimits.maximumChannels else {
                    throw IPTVChannelImportError.tooLarge
                }
                guard let url = webURL(stream.url, relativeTo: baseURL) else { continue }
                let title = nonempty(stream.title) ?? nonempty(stream.tvgName)
                guard let title else { continue }
                // Xtream provides a stable ID; M3U has no guaranteed unique ID,
                // so preserve distinct labels/groups that share one URL.
                let parts: [String]
                if let providerID = nonempty(stream.providerID) {
                    parts = [sourceID, "provider", providerID]
                } else {
                    parts = [sourceID, "m3u", url.absoluteString, title, nonempty(stream.tvgID) ?? "", nonempty(stream.groupTitle) ?? ""]
                }
                let identity = parts.map { "\($0.utf8.count):\($0)" }.joined()
                let digest = SHA256.hash(data: Data(identity.utf8))
                let id = digest.map { String(format: "%02x", $0) }.joined()
                guard seen.insert(id).inserted else { continue }
                result.append(IPTVChannel(
                    id: id, sourceID: sourceID, name: title, streamURL: url,
                    guideID: nonempty(stream.tvgID),
                    logoURL: stream.tvgLogo.flatMap { webURL($0, relativeTo: baseURL) },
                    group: nonempty(stream.groupTitle),
                    catchupInfo: stream.catchupInfo
                ))
            }
        }
        try Task.checkCancellation()
        return result
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func webURL(_ value: String, relativeTo baseURL: URL?) -> URL? {
        guard let text = nonempty(value), let url = URL(string: text, relativeTo: baseURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

enum IPTVChannelImportError: Error, Equatable {
    case tooLarge
}

// MARK: - IPTV Portal VOD Library Index

/// Profile-scoped, in-memory index of IPTV portal VOD Movies and Series (Xtream & Stalker).
/// Feeds:
/// - Home catalog rows (`IPTVVODLibraryIndex.shared.homeSections(for:)`)
/// - Direct Details metadata for portal-only titles (`metaForDetails(forContentId:)`)
/// - Playback sources in `StreamsRepository` alongside existing scrapers (`streams(...)`)
/// - Dedicated Movies & Series sections in `IPTVLiveView`
final class IPTVVODLibraryIndex: @unchecked Sendable {
    static let shared = IPTVVODLibraryIndex()
    static let changedNotification = Notification.Name("IPTVVODLibraryIndexDidChange")
    static let stalkerDeferredScheme = "stalker-vod"
    static let syncTTL: TimeInterval = 15 * 60
    static let defaultHomeRowLimit = 80

    private let lock = NSLock()
    private var profileID: String?
    private var sourcesByID: [UUID: IPTVSource] = [:]
    private var sourceOrder: [UUID] = []
    private var moviesBySource: [UUID: [IPTVVODItem]] = [:]
    private var seriesBySource: [UUID: [IPTVVODItem]] = [:]
    private var movieCategoriesBySource: [UUID: [IPTVStalkerCategory]] = [:]
    private var seriesCategoriesBySource: [UUID: [IPTVStalkerCategory]] = [:]
    private var loadedStalkerCategories: Set<String> = []
    private var itemsByContentID: [String: IPTVVODItem] = [:]
    private var seriesDetailsCache: [String: IPTVVODSeriesDetails] = [:]
    private var stalkerClientsBySource: [UUID: IPTVStalkerClient] = [:]
    private var moviesSyncedAt: [UUID: Date] = [:]
    private var seriesSyncedAt: [UUID: Date] = [:]
    private var catalogRevision: Int = 0
    private var activeSyncProfileID: String?
    private var activeSyncTask: Task<Void, Never>?

    private let xtreamClient: IPTVXtreamClient

    init(xtreamClient: IPTVXtreamClient = IPTVXtreamClient()) {
        self.xtreamClient = xtreamClient
    }

    // MARK: - Profile & Cache Management

    func clearAll() {
        lock.withLock {
            activeSyncTask?.cancel()
            activeSyncTask = nil
            activeSyncProfileID = nil
            profileID = nil
            sourcesByID.removeAll()
            sourceOrder.removeAll()
            moviesBySource.removeAll()
            seriesBySource.removeAll()
            movieCategoriesBySource.removeAll()
            seriesCategoriesBySource.removeAll()
            loadedStalkerCategories.removeAll()
            itemsByContentID.removeAll()
            seriesDetailsCache.removeAll()
            stalkerClientsBySource.removeAll()
            moviesSyncedAt.removeAll()
            seriesSyncedAt.removeAll()
            catalogRevision &+= 1
        }
        notifyChanged()
    }

    func removeProfile(_ targetProfileID: String) {
        let didClear: Bool = lock.withLock {
            guard profileID == targetProfileID else { return false }
            activeSyncTask?.cancel()
            activeSyncTask = nil
            activeSyncProfileID = nil
            profileID = nil
            sourcesByID.removeAll()
            sourceOrder.removeAll()
            moviesBySource.removeAll()
            seriesBySource.removeAll()
            movieCategoriesBySource.removeAll()
            seriesCategoriesBySource.removeAll()
            loadedStalkerCategories.removeAll()
            itemsByContentID.removeAll()
            seriesDetailsCache.removeAll()
            stalkerClientsBySource.removeAll()
            moviesSyncedAt.removeAll()
            seriesSyncedAt.removeAll()
            catalogRevision &+= 1
            return true
        }
        if didClear { notifyChanged() }
    }

    func registerStalkerClient(_ client: IPTVStalkerClient, for sourceID: UUID, profileID: String) {
        lock.withLock {
            ensureProfileLocked(profileID)
            stalkerClientsBySource[sourceID] = client
        }
    }

    func revision(for profileID: String) -> Int {
        lock.withLock {
            guard self.profileID == profileID else { return 0 }
            return catalogRevision
        }
    }

    func hasCachedCatalog(for sourceID: UUID, kind: IPTVVODKind, profileID: String) -> Bool {
        lock.withLock {
            guard self.profileID == profileID else { return false }
            switch kind {
            case .movie: return moviesBySource[sourceID] != nil
            case .series: return seriesBySource[sourceID] != nil
            }
        }
    }

    func cachedItems(for sourceID: UUID, kind: IPTVVODKind, profileID: String) -> [IPTVVODItem]? {
        lock.withLock {
            guard self.profileID == profileID else { return nil }
            switch kind {
            case .movie: return moviesBySource[sourceID]
            case .series: return seriesBySource[sourceID]
            }
        }
    }

    func cachedItems(for sourceIDs: [UUID], kind: IPTVVODKind, profileID: String) -> [IPTVVODItem] {
        lock.withLock {
            guard self.profileID == profileID else { return [] }
            var merged: [IPTVVODItem] = []
            var seen = Set<String>()
            for sourceID in sourceIDs {
                let items = (kind == .movie ? moviesBySource[sourceID] : seriesBySource[sourceID]) ?? []
                for item in items where seen.insert(item.id).inserted {
                    merged.append(item)
                }
            }
            return merged
        }
    }

    func categories(for sourceID: UUID, kind: IPTVVODKind, profileID: String) -> [IPTVStalkerCategory] {
        lock.withLock {
            guard self.profileID == profileID else { return [] }
            switch kind {
            case .movie: return movieCategoriesBySource[sourceID] ?? []
            case .series: return seriesCategoriesBySource[sourceID] ?? []
            }
        }
    }

    func categories(for sourceIDs: [UUID], kind: IPTVVODKind, profileID: String) -> [IPTVStalkerCategory] {
        lock.withLock {
            guard self.profileID == profileID else { return [] }
            var merged: [IPTVStalkerCategory] = []
            var seenTitles = Set<String>()
            for sourceID in sourceIDs {
                let list = (kind == .movie ? movieCategoriesBySource[sourceID] : seriesCategoriesBySource[sourceID]) ?? []
                for cat in list {
                    let key = cat.title.lowercased()
                    if seenTitles.insert(key).inserted {
                        merged.append(cat)
                    }
                }
            }
            return merged
        }
    }

    func storeCategories(_ categories: [IPTVStalkerCategory], kind: IPTVVODKind, for sourceID: UUID, profileID: String) {
        lock.withLock {
            ensureProfileLocked(profileID)
            switch kind {
            case .movie: movieCategoriesBySource[sourceID] = categories
            case .series: seriesCategoriesBySource[sourceID] = categories
            }
            catalogRevision &+= 1
        }
        notifyChanged()
    }

    func availability(for sourceIDs: [UUID], profileID: String) -> (hasMovies: Bool, hasSeries: Bool) {
        lock.withLock {
            guard self.profileID == profileID else { return (false, false) }
            let hasMovies = sourceIDs.contains { !(moviesBySource[$0] ?? []).isEmpty }
            let hasSeries = sourceIDs.contains { !(seriesBySource[$0] ?? []).isEmpty }
            return (hasMovies, hasSeries)
        }
    }

    func firstSourceID(with kind: IPTVVODKind, among sourceIDs: [UUID], profileID: String) -> UUID? {
        lock.withLock {
            guard self.profileID == profileID else { return nil }
            switch kind {
            case .movie:
                return sourceIDs.first { !(moviesBySource[$0] ?? []).isEmpty }
            case .series:
                return sourceIDs.first { !(seriesBySource[$0] ?? []).isEmpty }
            }
        }
    }

    func store(
        items: [IPTVVODItem],
        kind: IPTVVODKind,
        for source: IPTVSource,
        profileID: String,
        syncedAt: Date = Date()
    ) {
        lock.withLock {
            ensureProfileLocked(profileID)
            sourcesByID[source.id] = source
            if !sourceOrder.contains(source.id) {
                sourceOrder.append(source.id)
            }
            let previous: [IPTVVODItem]
            switch kind {
            case .movie:
                previous = moviesBySource[source.id] ?? []
                moviesBySource[source.id] = items
                moviesSyncedAt[source.id] = syncedAt
            case .series:
                previous = seriesBySource[source.id] ?? []
                seriesBySource[source.id] = items
                seriesSyncedAt[source.id] = syncedAt
            }
            for old in previous {
                itemsByContentID.removeValue(forKey: old.id)
            }
            for item in items {
                itemsByContentID[item.id] = item
            }
            catalogRevision &+= 1
        }
        notifyChanged()
    }

    func mergeCategoryItems(
        _ newItems: [IPTVVODItem],
        kind: IPTVVODKind,
        for source: IPTVSource,
        categoryID: String,
        profileID: String
    ) {
        let categoryKey = "\(source.id.uuidString)|\(kind.rawValue)|\(categoryID)"
        lock.withLock {
            ensureProfileLocked(profileID)
            sourcesByID[source.id] = source
            loadedStalkerCategories.insert(categoryKey)
            var current = (kind == .movie ? moviesBySource[source.id] : seriesBySource[source.id]) ?? []
            var seen = Set(current.map(\.id))
            for item in newItems {
                if seen.insert(item.id).inserted {
                    current.append(item)
                }
                itemsByContentID[item.id] = item
            }
            switch kind {
            case .movie:
                moviesBySource[source.id] = current
                if moviesSyncedAt[source.id] == nil { moviesSyncedAt[source.id] = Date() }
            case .series:
                seriesBySource[source.id] = current
                if seriesSyncedAt[source.id] == nil { seriesSyncedAt[source.id] = Date() }
            }
            catalogRevision &+= 1
        }
        notifyChanged()
    }

    func storeSeriesDetails(_ details: IPTVVODSeriesDetails, profileID: String) {
        lock.withLock {
            ensureProfileLocked(profileID)
            seriesDetailsCache[details.item.id] = details
            itemsByContentID[details.item.id] = details.item
        }
    }

    func cachedSeriesDetails(for seriesID: String) -> IPTVVODSeriesDetails? {
        lock.withLock { seriesDetailsCache[seriesID] }
    }

    func item(forContentID contentID: String) -> IPTVVODItem? {
        lock.withLock { itemsByContentID[contentID] }
    }

    // MARK: - Loading & Background Sync

    func syncConfiguredSources(profileID: String, force: Bool = false) async {
        guard !profileID.isEmpty else { return }
        let sources = ((try? IPTVSourceStore().load(profileID: profileID)) ?? [])
            .filter { $0.isEnabled && ($0.kind == .xtream || $0.kind == .stalker) }

        lock.withLock {
            ensureProfileLocked(profileID)
            let validIDs = Set(sources.map(\.id))
            sourceOrder = sources.map(\.id)
            for source in sources {
                sourcesByID[source.id] = source
            }
            for staleID in Array(sourcesByID.keys) where !validIDs.contains(staleID) {
                removeSourceLocked(staleID)
            }
        }
        if sources.isEmpty {
            notifyChanged()
            return
        }

        let existingTask: Task<Void, Never>? = lock.withLock {
            if !force, activeSyncProfileID == profileID, let task = activeSyncTask {
                return task
            }
            return nil
        }
        if let existingTask {
            await existingTask.value
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            for source in sources {
                if Task.isCancelled { return }
                let needsMovies = force || self.isStale(sourceID: source.id, kind: .movie, profileID: profileID)
                let needsSeries = force || self.isStale(sourceID: source.id, kind: .series, profileID: profileID)
                async let moviesTask: Void = {
                    if needsMovies {
                        _ = try? await self.loadCatalog(for: source, profileID: profileID, kind: .movie, force: force)
                    }
                }()
                async let seriesTask: Void = {
                    if needsSeries {
                        _ = try? await self.loadCatalog(for: source, profileID: profileID, kind: .series, force: force)
                    }
                }()
                _ = await (moviesTask, seriesTask)
            }
        }

        lock.withLock {
            if force { activeSyncTask?.cancel() }
            activeSyncProfileID = profileID
            activeSyncTask = task
        }
        await task.value
        lock.withLock {
            if activeSyncProfileID == profileID {
                activeSyncTask = nil
                activeSyncProfileID = nil
            }
        }
    }

    @discardableResult
    func loadCatalog(
        for source: IPTVSource,
        profileID: String,
        kind: IPTVVODKind,
        stalkerClient: IPTVStalkerClient? = nil,
        force: Bool = false
    ) async throws -> [IPTVVODItem] {
        if !force,
           !isStale(sourceID: source.id, kind: kind, profileID: profileID),
           let cached = cachedItems(for: source.id, kind: kind, profileID: profileID) {
            return cached
        }
        if let stalkerClient {
            registerStalkerClient(stalkerClient, for: source.id, profileID: profileID)
        }
        let items: [IPTVVODItem]
        switch source.kind {
        case .xtream:
            guard let url = URL(string: source.playlistURL),
                  let username = source.username, !username.isEmpty,
                  let password = source.password, !password.isEmpty else {
                throw IPTVSourceStoreError.invalidSource
            }
            let credentials = IPTVXtreamCredentials(
                server: url,
                username: username,
                password: password,
                output: source.transportPreference.xtreamOutput
            )
            switch kind {
            case .movie:
                items = try await xtreamClient.loadVODMovies(
                    credentials: credentials,
                    sourceID: source.id,
                    sourceName: source.name
                )
            case .series:
                items = try await xtreamClient.loadSeries(
                    credentials: credentials,
                    sourceID: source.id,
                    sourceName: source.name
                )
            }
        case .stalker:
            let client = try resolveOrCreateStalkerClient(for: source, profileID: profileID, provided: stalkerClient)
            let categoryList = (try? await client.loadVODCategories(kind: kind)) ?? []
            if !categoryList.isEmpty {
                storeCategories(categoryList, kind: kind, for: source.id, profileID: profileID)
            }
            switch kind {
            case .movie:
                items = try await client.loadVODMovies(sourceID: source.id, sourceName: source.name)
            case .series:
                items = try await client.loadSeries(sourceID: source.id, sourceName: source.name)
            }
        case .m3u, .addon:
            items = []
        }

        store(items: items, kind: kind, for: source, profileID: profileID)
        return items
    }

    /// Loads items on-demand for a specific Stalker category when the user selects it.
    func loadCategory(
        categoryTitle: String,
        for sources: [IPTVSource],
        profileID: String,
        kind: IPTVVODKind,
        stalkerClientsBySource: [UUID: IPTVStalkerClient] = [:]
    ) async -> [IPTVVODItem] {
        let trimmed = categoryTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return cachedItems(for: sources.map(\.id), kind: kind, profileID: profileID)
        }
        let targetLower = trimmed.lowercased()
        for source in sources where source.kind == .stalker {
            let categories = self.categories(for: source.id, kind: kind, profileID: profileID)
            guard let match = categories.first(where: { $0.title.lowercased() == targetLower }) else { continue }
            let categoryKey = "\(source.id.uuidString)|\(kind.rawValue)|\(match.id)"
            let alreadyLoaded = lock.withLock { self.profileID == profileID && loadedStalkerCategories.contains(categoryKey) }
            if alreadyLoaded { continue }

            guard let client = try? resolveOrCreateStalkerClient(
                for: source,
                profileID: profileID,
                provided: stalkerClientsBySource[source.id]
            ) else { continue }
            if let fetched = try? await client.loadVODCategory(
                categoryID: match.id,
                categoryTitle: match.title,
                kind: kind,
                sourceID: source.id,
                sourceName: source.name
            ) {
                mergeCategoryItems(fetched, kind: kind, for: source, categoryID: match.id, profileID: profileID)
            }
        }
        return cachedItems(for: sources.map(\.id), kind: kind, profileID: profileID)
    }

    // MARK: - Home Search Integration

    /// Searches enabled IPTV portal movies and series (both cached items and live Stalker search).
    func searchCatalog(
        query: String,
        profileID: String,
        maxResults: Int = 40
    ) async -> [NuvioMeta] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !profileID.isEmpty,
              profileID != "none" else { return [] }

        let portalSources = ((try? IPTVSourceStore().load(profileID: profileID)) ?? [])
            .filter { $0.isEnabled && ($0.kind == .xtream || $0.kind == .stalker) }
        guard !portalSources.isEmpty else { return [] }

        let needsInitialSync = portalSources.contains { source in
            !hasCachedCatalog(for: source.id, kind: .movie, profileID: profileID)
                && !hasCachedCatalog(for: source.id, kind: .series, profileID: profileID)
        }
        if needsInitialSync {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await self.syncConfiguredSources(profileID: profileID, force: false)
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                }
                _ = await group.next()
                group.cancelAll()
            }
        }

        let sourceIDs = portalSources.map(\.id)
        var candidateItems = cachedItems(for: sourceIDs, kind: .movie, profileID: profileID)
            + cachedItems(for: sourceIDs, kind: .series, profileID: profileID)

        let stalkerSources = portalSources.filter { $0.kind == .stalker }
        if !stalkerSources.isEmpty {
            let liveStalkerItems: [IPTVVODItem] = await withTaskGroup(of: [IPTVVODItem].self) { group in
                for source in stalkerSources {
                    group.addTask {
                        guard let client = try? self.resolveOrCreateStalkerClient(
                            for: source,
                            profileID: profileID,
                            provided: nil
                        ) else { return [] }
                        async let movies = (try? client.searchVOD(
                            query: trimmed,
                            kind: .movie,
                            sourceID: source.id,
                            sourceName: source.name
                        )) ?? []
                        async let series = (try? client.searchVOD(
                            query: trimmed,
                            kind: .series,
                            sourceID: source.id,
                            sourceName: source.name
                        )) ?? []
                        return await (movies + series)
                    }
                }
                var collected: [IPTVVODItem] = []
                for await batch in group {
                    collected.append(contentsOf: batch)
                }
                return collected
            }
            if !liveStalkerItems.isEmpty {
                lock.withLock {
                    ensureProfileLocked(profileID)
                    for item in liveStalkerItems {
                        itemsByContentID[item.id] = item
                    }
                }
                candidateItems.append(contentsOf: liveStalkerItems)
            }
        }

        let normalizedQuery = IPTVVODTitleMatcher.parseTitleAndYear(trimmed, explicitYear: nil).normalizedTitle
        let lowerQuery = trimmed.lowercased()
        let queryWords = normalizedQuery.split(separator: " ").map(String.init)

        var seenIDs = Set<String>()
        var scored: [(score: Int, item: IPTVVODItem)] = []
        for item in candidateItems where seenIDs.insert(item.id).inserted {
            let lowerName = item.name.lowercased()
            let normName = item.normalizedTitle
            let score: Int
            if !normalizedQuery.isEmpty && normName == normalizedQuery {
                score = 100
            } else if (!normalizedQuery.isEmpty && normName.hasPrefix(normalizedQuery)) || lowerName.hasPrefix(lowerQuery) {
                score = 80
            } else if (!normalizedQuery.isEmpty && normName.contains(normalizedQuery)) || lowerName.contains(lowerQuery) {
                score = 60
            } else if queryWords.count > 1 && queryWords.allSatisfy({ normName.contains($0) || lowerName.contains($0) }) {
                score = 45
            } else if let cat = item.category?.lowercased(), cat.contains(lowerQuery) {
                score = 25
            } else {
                continue
            }
            scored.append((score, item))
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.item.name.localizedCaseInsensitiveCompare(rhs.item.name) == .orderedAscending
            }
            .prefix(maxResults)
            .map { Self.meta(for: $0.item, details: nil) }
    }

    func loadSeriesDetails(
        for series: IPTVVODItem,
        source: IPTVSource? = nil,
        profileID: String? = nil,
        stalkerClient: IPTVStalkerClient? = nil
    ) async throws -> IPTVVODSeriesDetails {
        if let cached = cachedSeriesDetails(for: series.id) {
            return cached
        }
        let resolvedSource = source ?? sourceFor(id: series.sourceID)
        guard let resolvedSource else { throw IPTVSourceStoreError.invalidSource }
        let activeProfile = profileID ?? lock.withLock { self.profileID } ?? ProfileSettings.activeProfileID ?? ""

        let details: IPTVVODSeriesDetails
        switch resolvedSource.kind {
        case .xtream:
            guard let url = URL(string: resolvedSource.playlistURL),
                  let username = resolvedSource.username, !username.isEmpty,
                  let password = resolvedSource.password, !password.isEmpty else {
                throw IPTVSourceStoreError.invalidSource
            }
            let credentials = IPTVXtreamCredentials(
                server: url,
                username: username,
                password: password,
                output: resolvedSource.transportPreference.xtreamOutput
            )
            details = try await xtreamClient.loadSeriesInfo(credentials: credentials, series: series)
        case .stalker:
            let client = try resolveOrCreateStalkerClient(for: resolvedSource, profileID: activeProfile, provided: stalkerClient)
            details = try await client.loadSeriesDetails(series)
        case .m3u, .addon:
            details = IPTVVODSeriesDetails(
                item: series,
                plot: series.plot,
                backdropURL: series.backdropURL,
                cast: [],
                director: [],
                genres: [],
                seasons: [],
                episodesBySeason: [:]
            )
        }

        storeSeriesDetails(details, profileID: activeProfile)
        return details
    }

    // MARK: - Home Catalog Sections & Details Metadata

    func homeSections(for targetProfileID: String, maxItemsPerRow: Int = IPTVVODLibraryIndex.defaultHomeRowLimit) -> [TVHomeSection] {
        let snapshot: (order: [UUID], sources: [UUID: IPTVSource], movies: [UUID: [IPTVVODItem]], series: [UUID: [IPTVVODItem]]) = lock.withLock {
            guard profileID == targetProfileID else { return ([], [:], [:], [:]) }
            return (sourceOrder, sourcesByID, moviesBySource, seriesBySource)
        }
        guard !snapshot.order.isEmpty else { return [] }

        var sections: [TVHomeSection] = []
        let moviesLabel = L10n.string("iptv_vod_movies_title", fallback: "Movies")
        let seriesLabel = L10n.string("iptv_vod_series_title", fallback: "Series")

        for sourceID in snapshot.order {
            guard let source = snapshot.sources[sourceID] else { continue }
            if let movies = snapshot.movies[sourceID], !movies.isEmpty {
                let metas = movies.prefix(maxItemsPerRow).map { Self.meta(for: $0, details: nil) }
                sections.append(TVHomeSection(
                    id: TVHomeSection.iptvVODMoviesId(sourceID: sourceID),
                    title: "\(source.name) · \(moviesLabel)",
                    items: metas
                ))
            }
            if let series = snapshot.series[sourceID], !series.isEmpty {
                let metas = series.prefix(maxItemsPerRow).map { Self.meta(for: $0, details: nil) }
                sections.append(TVHomeSection(
                    id: TVHomeSection.iptvVODSeriesId(sourceID: sourceID),
                    title: "\(source.name) · \(seriesLabel)",
                    items: metas
                ))
            }
        }
        return sections
    }

    func metaForDetails(forContentId contentID: String) async -> NuvioMeta? {
        guard IPTVVODItem.isPortalVODContentID(contentID),
              let item = item(forContentID: contentID) else { return nil }
        if item.kind == .series {
            let details = try? await loadSeriesDetails(for: item)
            return Self.meta(for: item, details: details)
        }
        return Self.meta(for: item, details: nil)
    }

    static func meta(for item: IPTVVODItem, details: IPTVVODSeriesDetails?) -> NuvioMeta {
        let videos: [NuvioVideo]? = details.map { seriesDetails in
            seriesDetails.allEpisodes.map { ep in
                NuvioVideo(
                    id: ep.id,
                    title: ep.title,
                    season: ep.season,
                    episode: ep.episode,
                    thumbnail: ep.posterURL?.absoluteString,
                    overview: ep.plot,
                    released: nil,
                    rating: nil
                )
            }
        }
        let genres: [String]? = {
            if let detailed = details?.genres, !detailed.isEmpty { return detailed }
            return item.category.map { [$0] }
        }()
        return NuvioMeta(
            id: item.id,
            name: item.name,
            description: details?.plot ?? item.plot,
            posterUrl: item.posterURL?.absoluteString,
            backgroundUrl: (details?.backdropURL ?? item.backdropURL ?? item.posterURL)?.absoluteString,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: item.tmdbID,
            type: item.kind == .series ? "series" : "movie",
            year: item.year,
            genres: genres,
            rating: item.rating,
            releaseInfo: item.year.map(String.init),
            runtime: nil,
            cast: details?.cast.isEmpty == false ? details?.cast : nil,
            director: details?.director.isEmpty == false ? details?.director : nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            videos: videos
        )
    }

    // MARK: - Main Catalog Stream Matching & Stalker Deferred Resolution

    func matchingItems(
        contentID: String,
        type: String,
        titleHint: String?,
        yearHint: Int?,
        tmdbIDHint: Int?
    ) -> [IPTVVODItem] {
        if IPTVVODItem.isPortalVODContentID(contentID) {
            return item(forContentID: contentID).map { [$0] } ?? []
        }
        let kind: IPTVVODKind = NuvioMeta.isSeriesType(type) ? .series : .movie
        let parsedTMDB: Int? = {
            if let tmdbIDHint, tmdbIDHint > 0 { return tmdbIDHint }
            if contentID.lowercased().hasPrefix("tmdb:") {
                return Int(contentID.dropFirst(5))
            }
            return nil
        }()
        guard parsedTMDB != nil || (titleHint?.isEmpty == false) else { return [] }
        let candidates: [IPTVVODItem] = lock.withLock {
            switch kind {
            case .movie:
                return sourceOrder.flatMap { moviesBySource[$0] ?? [] }
            case .series:
                return sourceOrder.flatMap { seriesBySource[$0] ?? [] }
            }
        }
        return candidates.filter {
            IPTVVODTitleMatcher.matches(
                item: $0,
                kind: kind,
                tmdbID: parsedTMDB,
                title: titleHint,
                year: yearHint
            )
        }
    }

    func resolveStreams(
        videoId: String,
        type: String,
        titleHint: String? = nil,
        yearHint: Int? = nil,
        tmdbIDHint: Int? = nil
    ) async -> [NuvioStream] {
        let contentID = Self.baseContentID(from: videoId)
        let se = Self.seasonEpisode(from: videoId)
        let matches = matchingItems(
            contentID: contentID,
            type: type,
            titleHint: titleHint,
            yearHint: yearHint,
            tmdbIDHint: tmdbIDHint
        )
        guard !matches.isEmpty else { return [] }

        var streams: [NuvioStream] = []
        for item in matches {
            if Task.isCancelled { break }
            switch item.kind {
            case .movie:
                if let stream = Self.makeMovieStream(for: item) {
                    streams.append(stream)
                }
            case .series:
                guard let season = se.season, let episode = se.episode else { continue }
                guard let details = try? await loadSeriesDetails(for: item),
                      let matchedEpisode = details.episodesBySeason[season]?.first(where: { $0.episode == episode }),
                      let stream = Self.makeEpisodeStream(for: item, episode: matchedEpisode) else { continue }
                streams.append(stream)
            }
        }
        return streams
    }

    static func makeMovieStream(for item: IPTVVODItem) -> NuvioStream? {
        let streamURLString: String?
        if let directURL = item.streamURL {
            streamURLString = directURL.absoluteString
        } else if let cmd = item.stalkerCommand, !cmd.isEmpty {
            streamURLString = stalkerDeferredURL(
                sourceID: item.sourceID,
                kind: .movie,
                command: cmd,
                episodeNumber: nil
            )?.absoluteString
        } else if item.sourceKind == .stalker {
            streamURLString = stalkerDeferredURL(
                sourceID: item.sourceID,
                kind: .movie,
                command: "movie_id:\(item.providerID)",
                episodeNumber: nil
            )?.absoluteString
        } else {
            streamURLString = nil
        }
        guard let streamURLString else { return nil }
        var detailParts = [item.name]
        if let ext = item.containerExtension?.uppercased(), !ext.isEmpty {
            detailParts.append(ext)
        }
        if let category = item.category, !category.isEmpty {
            detailParts.append(category)
        }
        return NuvioStream(
            url: streamURLString,
            name: "\(item.sourceName) (VOD)",
            description: detailParts.joined(separator: " · "),
            addonName: "IPTV Portal",
            filename: item.containerExtension.map { "\(item.name).\($0)" } ?? item.name
        )
    }

    static func makeEpisodeStream(for series: IPTVVODItem, episode: IPTVVODEpisode) -> NuvioStream? {
        let streamURLString: String?
        if let directURL = episode.streamURL {
            streamURLString = directURL.absoluteString
        } else if let cmd = episode.stalkerCommand, !cmd.isEmpty {
            streamURLString = stalkerDeferredURL(
                sourceID: series.sourceID,
                kind: .series,
                command: cmd,
                episodeNumber: episode.stalkerEpisodeNumber
            )?.absoluteString
        } else {
            streamURLString = nil
        }
        guard let streamURLString else { return nil }
        let label = "S\(String(format: "%02d", episode.season))E\(String(format: "%02d", episode.episode)) · \(episode.title)"
        return NuvioStream(
            url: streamURLString,
            name: "\(series.sourceName) (VOD)",
            description: label,
            addonName: "IPTV Portal",
            filename: "\(series.name) \(label)"
        )
    }

    static func stalkerDeferredURL(
        sourceID: UUID,
        kind: IPTVVODKind,
        command: String,
        episodeNumber: Int?
    ) -> URL? {
        let encodedCommand = Data(command.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var components = URLComponents()
        components.scheme = stalkerDeferredScheme
        components.host = sourceID.uuidString.lowercased()
        components.path = "/\(kind.rawValue)"
        var items = [URLQueryItem(name: "cmd", value: encodedCommand)]
        if let episodeNumber {
            items.append(URLQueryItem(name: "ep", value: String(episodeNumber)))
        }
        components.queryItems = items
        return components.url
    }

    static func parseStalkerDeferredURL(_ url: URL) -> (sourceID: UUID, kind: IPTVVODKind, command: String, episodeNumber: Int?)? {
        guard url.scheme?.lowercased() == stalkerDeferredScheme,
              let host = url.host,
              let sourceID = UUID(uuidString: host),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let kindRaw = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let kind = IPTVVODKind(rawValue: kindRaw),
              let encoded = components.queryItems?.first(where: { $0.name == "cmd" })?.value,
              !encoded.isEmpty else { return nil }
        var base64 = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64),
              let command = String(data: data, encoding: .utf8), !command.isEmpty else { return nil }
        let epNum = components.queryItems?.first(where: { $0.name == "ep" })?.value.flatMap(Int.init)
        return (sourceID, kind, command, epNum)
    }

    func resolveStalkerPlayback(from deferredURL: URL) async throws -> IPTVStalkerPlayback {
        guard let parsed = Self.parseStalkerDeferredURL(deferredURL),
              let source = sourceFor(id: parsed.sourceID),
              source.kind == .stalker else {
            throw IPTVStalkerError.invalidPortal
        }
        let activeProfile = lock.withLock { self.profileID } ?? ProfileSettings.activeProfileID ?? ""
        let client = try resolveOrCreateStalkerClient(for: source, profileID: activeProfile, provided: nil)
        return try await client.resolveVOD(
            command: parsed.command,
            kind: parsed.kind,
            episodeNumber: parsed.episodeNumber
        )
    }

    // MARK: - Internal Helpers

    private func isStale(sourceID: UUID, kind: IPTVVODKind, profileID: String, now: Date = Date()) -> Bool {
        lock.withLock {
            guard self.profileID == profileID else { return true }
            let syncedAt = kind == .movie ? moviesSyncedAt[sourceID] : seriesSyncedAt[sourceID]
            guard let syncedAt else { return true }
            return now.timeIntervalSince(syncedAt) >= Self.syncTTL
        }
    }

    private func sourceFor(id: UUID) -> IPTVSource? {
        if let existing = lock.withLock({ sourcesByID[id] }) { return existing }
        guard let activeProfile = lock.withLock({ self.profileID }) ?? ProfileSettings.activeProfileID,
              !activeProfile.isEmpty,
              let loaded = try? IPTVSourceStore().load(profileID: activeProfile),
              let found = loaded.first(where: { $0.id == id }) else { return nil }
        lock.withLock {
            ensureProfileLocked(activeProfile)
            sourcesByID[found.id] = found
        }
        return found
    }

    private func resolveOrCreateStalkerClient(
        for source: IPTVSource,
        profileID: String,
        provided: IPTVStalkerClient?
    ) throws -> IPTVStalkerClient {
        if let provided {
            registerStalkerClient(provided, for: source.id, profileID: profileID)
            return provided
        }
        if let existing = lock.withLock({ self.profileID == profileID ? stalkerClientsBySource[source.id] : nil }) {
            return existing
        }
        guard let portal = URL(string: source.playlistURL),
              let mac = source.mac else {
            throw IPTVSourceStoreError.invalidSource
        }
        let client = try IPTVStalkerClient(
            portal: portal,
            mac: mac,
            customUserAgent: source.customUserAgent
        )
        registerStalkerClient(client, for: source.id, profileID: profileID)
        return client
    }

    private func ensureProfileLocked(_ targetProfileID: String) {
        guard profileID != targetProfileID else { return }
        activeSyncTask?.cancel()
        activeSyncTask = nil
        activeSyncProfileID = nil
        profileID = targetProfileID
        sourcesByID.removeAll()
        sourceOrder.removeAll()
        moviesBySource.removeAll()
        seriesBySource.removeAll()
        movieCategoriesBySource.removeAll()
        seriesCategoriesBySource.removeAll()
        loadedStalkerCategories.removeAll()
        itemsByContentID.removeAll()
        seriesDetailsCache.removeAll()
        stalkerClientsBySource.removeAll()
        moviesSyncedAt.removeAll()
        seriesSyncedAt.removeAll()
        catalogRevision &+= 1
    }

    private func removeSourceLocked(_ sourceID: UUID) {
        sourcesByID.removeValue(forKey: sourceID)
        movieCategoriesBySource.removeValue(forKey: sourceID)
        seriesCategoriesBySource.removeValue(forKey: sourceID)
        let prefix = "\(sourceID.uuidString)|"
        loadedStalkerCategories = loadedStalkerCategories.filter { !$0.hasPrefix(prefix) }
        if let movies = moviesBySource.removeValue(forKey: sourceID) {
            for item in movies { itemsByContentID.removeValue(forKey: item.id) }
        }
        if let series = seriesBySource.removeValue(forKey: sourceID) {
            for item in series {
                itemsByContentID.removeValue(forKey: item.id)
                seriesDetailsCache.removeValue(forKey: item.id)
            }
        }
        stalkerClientsBySource.removeValue(forKey: sourceID)
        moviesSyncedAt.removeValue(forKey: sourceID)
        seriesSyncedAt.removeValue(forKey: sourceID)
        catalogRevision &+= 1
    }

    private func notifyChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.changedNotification, object: nil)
        }
    }

    private static func baseContentID(from videoId: String) -> String {
        let parts = videoId.split(separator: ":")
        if parts.count >= 3, Int(parts[parts.count - 1]) != nil, Int(parts[parts.count - 2]) != nil {
            return parts.dropLast(2).joined(separator: ":")
        }
        return videoId
    }

    private static func seasonEpisode(from videoId: String) -> (season: Int?, episode: Int?) {
        let parts = videoId.split(separator: ":")
        if parts.count >= 3,
           let episode = Int(parts[parts.count - 1]),
           let season = Int(parts[parts.count - 2]) {
            return (season, episode)
        }
        return (nil, nil)
    }
}
