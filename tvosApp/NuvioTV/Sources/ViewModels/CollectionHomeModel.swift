import Foundation
import Combine

/// Browsing identity only. Playback continues to use the profile's existing
/// title/episode progress keys, regardless of which collection opened it.
struct CollectionHomeID: Hashable {
    let profileID: String
    let collectionID: String
    let folderID: String

    var key: String {
        [profileID, collectionID, folderID]
            .map { "\($0.utf8.count):\($0)" }.joined()
    }
}

struct CollectionHomeDestination: Identifiable, Equatable {
    let id: CollectionHomeID
    let collectionTitle: String
    let folder: TVCollectionFolderItem
    var templateID: String? = nil

    /// Display only: never rewrite synced folder titles or browsing identity.
    var sidebarTitle: String { CollectionGenreLocalization.title(for: self) }

    /// Classify the folder's configured sources, never the genres attached to
    /// its movie metadata or its editable/localized display name.
    var isGenreDestination: Bool {
        let style = folder.presentationStyle?.uppercased()
        guard style != "STREAMING_SERVICE", style != "STUDIO_FRANCHISE",
              !folder.sources.isEmpty else { return false }
        var hasGenreFilter = false
        for source in folder.sources {
            if source.normalizedProvider == "addon" {
                guard let genre = source.genre,
                      !genre.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                hasGenreFilter = true
                continue
            }
            guard source.normalizedProvider == "tmdb",
                  source.tmdbSourceType?.uppercased() == "DISCOVER",
                  let filters = source.filters else { return false }
            // A provider/company/network collection can also constrain genres;
            // those destinations must remain direct service/studio entries.
            let providerFilters = [filters.withWatchProviders, filters.withCompanies, filters.withNetworks]
            guard providerFilters.allSatisfy({
                $0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
            }) else { return false }
            if let genres = filters.withGenres,
               !genres.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                hasGenreFilter = true
            } else if !["315058", "9840"].contains(filters.withKeywords ?? "") {
                // Horror and Romance use keyword-based TV discovery in the
                // built-in template, alongside their movie genre filters.
                return false
            }
        }
        return hasGenreFilter
    }

    /// Preserve source and presentation edits when the tab shell is rebuilt.
    /// This value is used as a SwiftUI identity, never a persisted setting.
    var revision: CollectionHomeRevision {
        CollectionHomeRevision(id: id, folder: folder, collectionTitle: collectionTitle)
    }

    static func configured(profileID: String) -> [Self] {
        guard CollectionsStore.activeProfileId == profileID else { return [] }
        let sidebarIDs = CollectionSidebarPreferences.collectionIDs(profileID: profileID)
        var seen = Set<CollectionHomeID>()
        return CollectionsStore.collections().flatMap { collection in
            collection.folders.compactMap { folder -> Self? in
                guard sidebarIDs.contains(collection.id) else { return nil }
                let id = CollectionHomeID(profileID: profileID, collectionID: collection.id, folderID: folder.id)
                guard seen.insert(id).inserted else { return nil }
                return Self(
                    id: id,
                    collectionTitle: collection.title,
                    folder: TVCollectionFolderItem(
                        collectionId: collection.id, folder: folder,
                        sources: folder.resolvedSources,
                        viewMode: .followLayout, showAllTab: false
                    ),
                    templateID: collection.templateID
                )
            }
        }
    }
}

/// Independent local placement per profile. Existing Home visibility remains in
/// TVHomeCatalogOrder; no custom fields are added to the synced collection JSON.
enum CollectionSidebarPreferences {
    static let changedNotification = Notification.Name("CollectionSidebarPreferencesChanged")
    private static let key = "collectionSidebarCollectionIDs"

    static func collectionIDs(profileID: String?) -> Set<String> {
        Set(ProfileSettings.store(for: profileID).stringArray(forKey: key) ?? [])
    }

    static func setEnabled(_ enabled: Bool, collectionID: String, profileID: String?) {
        guard let profileID, !profileID.isEmpty, !collectionID.isEmpty else { return }
        var ids = collectionIDs(profileID: profileID)
        if enabled { ids.insert(collectionID) } else { ids.remove(collectionID) }
        ProfileSettings.store(for: profileID).set(ids.sorted(), forKey: key)
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }
}

/// TV App card styles set in a collection's folder editor, per profile, on this Apple TV only.
/// As with the sidebar placement above, nothing is added to the synced collection JSON, so other
/// devices and Nuvio's other apps keep each folder's tile shape.
enum CollectionTVAppCardStyles {
    static let storageKey = "collectionTVAppCardStyles"

    /// A collection's styles by folder id.
    static func styles(collectionID: String, profileID: String?) -> [String: TVAppHome.FolderCardStyle] {
        styles(collectionID: collectionID, in: ProfileSettings.store(for: profileID))
    }

    static func styles(collectionID: String, in defaults: UserDefaults) -> [String: TVAppHome.FolderCardStyle] {
        let all = defaults.dictionary(forKey: storageKey) as? [String: [String: String]] ?? [:]
        return (all[collectionID] ?? [:]).compactMapValues(TVAppHome.FolderCardStyle.init(rawValue:))
    }

    /// Replaces a collection's styles. A folder left out has its tile shape's size.
    static func setStyles(
        _ styles: [String: TVAppHome.FolderCardStyle],
        collectionID: String,
        profileID: String?
    ) {
        setStyles(styles, collectionID: collectionID, in: ProfileSettings.store(for: profileID))
    }

    static func setStyles(
        _ styles: [String: TVAppHome.FolderCardStyle],
        collectionID: String,
        in defaults: UserDefaults
    ) {
        guard !collectionID.isEmpty else { return }
        var all = defaults.dictionary(forKey: storageKey) as? [String: [String: String]] ?? [:]
        let raw = styles.isEmpty ? nil : styles.mapValues(\.rawValue)
        // An unchanged write still posts UserDefaults.didChangeNotification, which both settings
        // syncs answer with a snapshot compare.
        guard all[collectionID] != raw else { return }
        all[collectionID] = raw
        if all.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(all, forKey: storageKey)
        }
    }
}

struct CollectionHomeRevision: Hashable {
    let id: CollectionHomeID
    let folder: TVCollectionFolderItem
    let collectionTitle: String
}

struct CollectionHomeFailure: Identifiable, Equatable {
    let id: String
    let title: String
}

/// Owns a single collection folder's data. It never calls the global Home loader and
/// never writes the user's Home order, visibility, progress or synced JSON.
@MainActor
final class CollectionHomeModel: ObservableObject {
    let destination: CollectionHomeDestination
    let store = TVHomeStore()
    @Published private(set) var failures: [CollectionHomeFailure] = []
    @Published private(set) var retryingRows: Set<String> = []
    private let repository: CatalogRepository
    private var generation: UInt = 0
    private var pageTasks: [String: Task<Void, Never>] = [:]
    private var sourcesByRow: [String: NuvioCollectionSource] = [:]
    private var sourceErrors: [String: String] = [:]
    /// Installed add-on catalog names, so a row/folder titled only by its
    /// `catalogId` resolves to the catalogue's display name (as the grid
    /// browser does via `loadAddonCatalogNames`).
    private var installedAddonCatalogs: [AddonCatalogOption] = []
    private var lastInputSignature: String?
    private var rowOrder: [String: Int] = [:]
    private var logoPrefetchTasks: [String: Task<Void, Never>] = [:]
    private var pendingLogoItems: [NuvioMeta] = []
    private var requestedLogoItems: Set<String> = []
    private var preparedHeroMetadata: [String: NuvioMeta] = [:]
    private var preparedHeroOrder: [String] = []
    private var heroMetadataContext: String?

    init(destination: CollectionHomeDestination, repository: CatalogRepository) {
        self.destination = destination
        self.repository = repository
    }

    struct PaginationResult: Equatable {
        let displayItems: [NuvioMeta]
        let nextCursor: Int
        let hasMore: Bool
    }

    nonisolated static func calculatePagination(
        page: CatalogPage,
        source: NuvioCollectionSource,
        requestedCursor: Int,
        pageSize: Int = 40
    ) -> PaginationResult {
        if source.normalizedProvider == "addon" {
            let consumedCount = min(page.items.count, pageSize)
            let displayItems = Array(page.items.prefix(pageSize))
            let nextCursor = requestedCursor + consumedCount
            let hasMore = !page.items.isEmpty && (page.hasMore || page.items.count > pageSize)
            return PaginationResult(
                displayItems: displayItems,
                nextCursor: nextCursor,
                hasMore: hasMore
            )
        } else {
            return PaginationResult(
                displayItems: page.items,
                nextCursor: page.nextSkip ?? requestedCursor,
                hasMore: !page.items.isEmpty && page.hasMore
            )
        }
    }

    func cancel() {
        generation &+= 1
        pageTasks.values.forEach { $0.cancel() }
        pageTasks.removeAll()
        logoPrefetchTasks.values.forEach { $0.cancel() }
        logoPrefetchTasks.removeAll()
        pendingLogoItems.removeAll()
        requestedLogoItems.removeAll()
        preparedHeroMetadata.removeAll()
        preparedHeroOrder.removeAll()
        heroMetadataContext = nil
        retryingRows = []
        for index in store.sections.indices { store.sections[index].isLoadingMore = false }
    }

    private func isCurrent(_ expected: UInt) -> Bool {
        !Task.isCancelled && generation == expected
            && CollectionsStore.activeProfileId == destination.id.profileID
    }

    func releaseCatalogs() {
        cancel()
        store.reset()
        sourcesByRow.removeAll()
        sourceErrors.removeAll()
        failures = []
        rowOrder.removeAll()
        lastInputSignature = nil
    }

    var requiresReload: Bool {
        lastInputSignature != nil && lastInputSignature != inputSignature
    }

    private var inputSignature: String {
        let settings = ProfileSettings.store(for: destination.id.profileID)
        return [
            TmdbDetailsService.preferredLanguage,
            String(settings.bool(forKey: SettingsKey.tmdbEnabled)),
            String(settings.bool(forKey: SettingsKey.tmdbUseArtwork)),
            String(settings.bool(forKey: SettingsKey.tmdbUseBasicInfo)),
            String(settings.bool(forKey: SettingsKey.tmdbApplyToHome)),
            repository.homeCatalogInputSignature
        ].joined(separator: "|")
    }

    /// Distinct hosts/providers load concurrently (up to 3 lanes), while
    /// catalogs sharing a host/provider stay serial to avoid rate-limit bursts.
    /// Transient failures get one automatic retry pass before surfacing in
    /// `failures`. Seeds placeholder rows immediately so Home-style skeleton
    /// strips render while catalogs stream in, then finalizes in source order.
    func load(identity: TVHomeContentIdentity, force: Bool) async -> String? {
        let signature = inputSignature
        if !force, store.isLoaded(for: identity), sourceErrors.isEmpty,
           lastInputSignature == signature {
            heroMetadataContext = CinemetaCatalogRepository.metadataCacheContext
            prefetchHeroLogos()
            return store.sections.allSatisfy { $0.items.isEmpty }
                ? L10n.string("collection_folder_empty", fallback: "No titles found in this folder") : nil
        }
        cancel()
        let expected = generation
        failures = []
        let token = store.beginLoad(for: identity)
        let resolver = CollectionSourceResolver(
            repository: repository,
            settings: ProfileSettings.store(for: destination.id.profileID)
        )
        let indexedSources = Array(destination.folder.sources.enumerated())
        guard !indexedSources.isEmpty else {
            sourcesByRow = [:]
            rowOrder = [:]
            sourceErrors = [:]
            lastInputSignature = signature
            store.sections = []
            store.hero = nil
            store.finishLoad(token, for: identity)
            return L10n.string("collection_folder_empty", fallback: "No titles found in this folder")
        }

        var rowSources: [String: NuvioCollectionSource] = [:]
        var order: [String: Int] = [:]
        for (index, source) in indexedSources {
            let rowID = "platform:\(destination.id.key):\(index)"
            rowSources[rowID] = source
            order[rowID] = index
        }
        sourcesByRow = rowSources
        rowOrder = order

        // Seed Home-style skeleton rows immediately so the user sees the folder's
        // layout right away instead of a full-screen loading spinner.
        store.hero = nil
        store.sections = indexedSources.map { index, source in
            TVHomeSection(
                id: "platform:\(destination.id.key):\(index)",
                title: CollectionSourceResolver.label(for: source, installedCatalogs: installedAddonCatalogs),
                items: [],
                isLoadingPlaceholder: true
            )
        }

        // Resolve add-on catalog display names before titling any newly arriving rows.
        if destination.folder.sources.contains(where: {
            $0.normalizedProvider == "addon"
                && ($0.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            let catalogs = await CinemetaCatalogRepository().availableAddonCatalogs()
            guard isCurrent(expected), store.isCurrentLoad(token, for: identity) else {
                store.cancelLoad(token, for: identity)
                return nil
            }
            installedAddonCatalogs = catalogs
            var updatedPlaceholders = store.sections
            var didUpdateTitle = false
            for (index, source) in indexedSources {
                let rowID = "platform:\(destination.id.key):\(index)"
                let resolvedTitle = CollectionSourceResolver.label(for: source, installedCatalogs: catalogs)
                if let sectionIndex = updatedPlaceholders.firstIndex(where: { $0.id == rowID }),
                   updatedPlaceholders[sectionIndex].title != resolvedTitle {
                    updatedPlaceholders[sectionIndex] = TVHomeSection(
                        id: rowID,
                        title: resolvedTitle,
                        items: [],
                        isLoadingPlaceholder: true
                    )
                    didUpdateTitle = true
                }
            }
            if didUpdateTitle {
                store.sections = updatedPlaceholders
            }
        } else {
            installedAddonCatalogs = []
        }

        var rows: [TVHomeSection] = []
        var errors: [String: String] = [:]
        // Browse sources grouped by host/provider lane so distinct providers run
        // concurrently while sources sharing a host/provider stay serial, plus an
        // automatic retry pass for transient failures. Each resolved row swaps
        // its placeholder in-place as soon as it arrives.
        let batch = await CollectionSourceResolver.loadBatch(
            sources: destination.folder.sources,
            laneForSource: { index, source in
                await resolver.resolvedConcurrencyLane(for: source, index: index)
            },
            fetch: { _, source in
                try await resolver.browse(source)
            },
            onPage: { [weak self] index, page in
                guard let self,
                      self.isCurrent(expected),
                      self.store.isCurrentLoad(token, for: identity),
                      indexedSources.indices.contains(index) else { return }
                let source = indexedSources[index].element
                let rowID = "platform:\(self.destination.id.key):\(index)"
                let pagination = Self.calculatePagination(
                    page: page, source: source, requestedCursor: 0
                )
                var row = TVHomeSection(
                    id: rowID,
                    title: CollectionSourceResolver.label(for: source, installedCatalogs: self.installedAddonCatalogs),
                    items: pagination.displayItems,
                    nextSkip: pagination.nextCursor,
                    hasMore: pagination.hasMore
                )
                row.isLoadingPlaceholder = false
                if let sectionIndex = self.store.sections.firstIndex(where: { $0.id == rowID }) {
                    self.store.sections[sectionIndex] = row
                }
                if let earliestHero = self.store.sections.lazy
                    .filter({ !$0.isLoadingPlaceholder })
                    .flatMap(\.items)
                    .first,
                   self.store.hero?.homeTitleIdentity != earliestHero.homeTitleIdentity {
                    self.store.hero = earliestHero
                }
                if !pagination.displayItems.isEmpty {
                    self.heroMetadataContext = CinemetaCatalogRepository.metadataCacheContext
                    self.prefetchHeroLogos(rowID: rowID, near: pagination.displayItems.first)
                }
            }
        )
        let pages = batch.pages
        guard isCurrent(expected), store.isCurrentLoad(token, for: identity) else {
            store.cancelLoad(token, for: identity)
            return nil
        }
        for (index, source) in indexedSources {
            let rowID = "platform:\(destination.id.key):\(index)"
            guard let page = pages[index] else {
                errors[rowID] = L10n.string("catalog_load_failed", fallback: "Catalog failed")
                continue
            }
            let pagination = Self.calculatePagination(
                page: page, source: source, requestedCursor: 0
            )
            var row = TVHomeSection(
                id: rowID,
                title: CollectionSourceResolver.label(for: source, installedCatalogs: installedAddonCatalogs),
                items: pagination.displayItems,
                nextSkip: pagination.nextCursor,
                hasMore: pagination.hasMore
            )
            row.isLoadingPlaceholder = false
            rows.append(row)
        }
        guard isCurrent(expected), store.isCurrentLoad(token, for: identity) else {
            store.cancelLoad(token, for: identity)
            return nil
        }
        guard signature == inputSignature else {
            store.cancelLoad(token, for: identity)
            return L10n.string("account_error_generic_retry", fallback: "Something went wrong. Please try again.")
        }
        sourcesByRow = rowSources
        rowOrder = order
        sourceErrors = errors
        lastInputSignature = signature
        store.sections = rows
        store.hero = rows.lazy.flatMap { $0.items }.first
        store.finishLoad(token, for: identity)
        refreshFailures()
        heroMetadataContext = CinemetaCatalogRepository.metadataCacheContext
        prefetchHeroLogos()
        if rows.allSatisfy({ $0.items.isEmpty }) {
            return errors.isEmpty
                ? L10n.string("collection_folder_empty", fallback: "No titles found in this folder")
                : L10n.string("account_error_generic_retry", fallback: "Something went wrong. Please try again.")
        }
        return nil
    }

    private func refreshFailures() {
        failures = sourceErrors.keys.sorted { (rowOrder[$0] ?? 0) < (rowOrder[$1] ?? 0) }
            .compactMap { id in
                sourcesByRow[id].map { CollectionHomeFailure(
                    id: id, title: CollectionSourceResolver.label(for: $0, installedCatalogs: installedAddonCatalogs)
                ) }
            }
    }

    func source(for rowID: String) -> NuvioCollectionSource? {
        sourcesByRow[rowID]
    }

    func preparedHero(for item: NuvioMeta) -> NuvioMeta {
        guard CollectionsStore.activeProfileId == destination.id.profileID,
              heroMetadataContext == CinemetaCatalogRepository.metadataCacheContext,
              let prepared = preparedHeroMetadata[item.homeTitleIdentity] else { return item }
        return item.fillingMissingHeroMetadata(from: prepared)
    }

    /// Warm only a small window around the current card. Replacing the pending
    /// queue on focus changes keeps older rows from delaying the new target.
    func prefetchHeroLogos(rowID: String? = nil, near item: NuvioMeta? = nil) {
        guard CollectionsStore.activeProfileId == destination.id.profileID,
              heroMetadataContext == CinemetaCatalogRepository.metadataCacheContext else { return }
        let row = rowID.flatMap { id in store.sections.first(where: { $0.id == id }) }
            ?? store.sections.first(where: { !$0.items.isEmpty })
        guard let row else { return }
        let index = item.flatMap { target in
            row.items.firstIndex(where: { $0.homeTitleIdentity == target.homeTitleIdentity })
        } ?? 0
        let start = max(0, index - 1)
        let end = min(row.items.count, index + 5)
        guard start < end else { return }
        var candidates = Array(row.items[start..<end])
        if let item {
            candidates.removeAll { $0.homeTitleIdentity == item.homeTitleIdentity }
            candidates.insert(item, at: 0)
        } else if let nextRow = store.sections.drop(while: { $0.id != row.id }).dropFirst().first {
            candidates.append(contentsOf: nextRow.items.prefix(2))
        }
        var seen = Set<String>()
        pendingLogoItems = candidates.filter { meta in
            seen.insert(meta.homeTitleIdentity).inserted
                && !requestedLogoItems.contains(meta.homeTitleIdentity)
        }
        drainLogoPrefetchQueue()
    }

    private func drainLogoPrefetchQueue() {
        guard CollectionsStore.activeProfileId == destination.id.profileID,
              heroMetadataContext == CinemetaCatalogRepository.metadataCacheContext else { return }
        while logoPrefetchTasks.count < 2, !pendingLogoItems.isEmpty {
            let item = pendingLogoItems.removeFirst()
            let key = item.homeTitleIdentity
            let expected = generation
            let context = heroMetadataContext
            let repository = self.repository
            requestedLogoItems.insert(key)
            logoPrefetchTasks[key] = Task { @MainActor [weak self] in
                defer {
                    if let self, self.generation == expected {
                        self.logoPrefetchTasks[key] = nil
                        self.drainLogoPrefetchQueue()
                    }
                }
                var prepared = item
                if item.logoUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                    // Mirror focused-card enrichment, including add-on metadata
                    // when TMDB is disabled, without decoding it on the UI actor.
                    let request = Task.detached(priority: .utility) {
                        try? await repository.getMetadata(id: item.id, type: item.type)
                    }
                    let fullMeta = await withTaskCancellationHandler {
                        await request.value
                    } onCancel: {
                        request.cancel()
                    }
                    guard !Task.isCancelled else { return }
                    if let fullMeta { prepared = item.fillingMissingHeroMetadata(from: fullMeta) }
                }
                guard let self, self.isCurrent(expected),
                      context == CinemetaCatalogRepository.metadataCacheContext else { return }
                // Shared with CachedHeroLogo: image decoding/caching remains in
                // the existing bounded cache, and simultaneous URL reads coalesce.
                if let value = prepared.logoUrl,
                   let url = URL(string: value),
                   ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    _ = await BackdropImageCache.shared.image(for: url)
                }
                guard self.isCurrent(expected),
                      context == CinemetaCatalogRepository.metadataCacheContext else { return }
                self.preparedHeroMetadata[key] = prepared
                self.preparedHeroOrder.append(key)
                if self.preparedHeroOrder.count > 24 {
                    let oldest = self.preparedHeroOrder.removeFirst()
                    self.preparedHeroMetadata[oldest] = nil
                    self.requestedLogoItems.remove(oldest)
                }
            }
        }
    }

    func retry(rowID: String) {
        guard sourceErrors[rowID] != nil else { return }
        requestPage(rowID: rowID)
    }

    func loadMore(rowID: String, currentItem: NuvioMeta) {
        guard sourceErrors[rowID] == nil,
              let row = store.sections.first(where: { $0.id == rowID }),
              row.hasMore,
              let itemIndex = row.items.firstIndex(where: { $0.homeTitleIdentity == currentItem.homeTitleIdentity }),
              itemIndex >= max(0, row.items.count - 8) else { return }
        requestPage(rowID: rowID)
    }

    private func requestPage(rowID: String) {
        guard lastInputSignature == inputSignature,
              let source = sourcesByRow[rowID], pageTasks[rowID] == nil else { return }
        let expected = generation
        let initialRow = store.sections.first(where: { $0.id == rowID })
        let cursor = initialRow?.nextSkip ?? 0
        let replacingInitialFailure = initialRow == nil
        retryingRows.insert(rowID)
        if let index = store.sections.firstIndex(where: { $0.id == rowID }) {
            store.sections[index].isLoadingMore = true
        }
        pageTasks[rowID] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == expected {
                    self.pageTasks[rowID] = nil
                    self.retryingRows.remove(rowID)
                    if let i = self.store.sections.firstIndex(where: { $0.id == rowID }) {
                        self.store.sections[i].isLoadingMore = false
                    }
                    self.refreshFailures()
                }
            }
            do {
                let page = try await CollectionSourceResolver(
                    repository: self.repository,
                    settings: ProfileSettings.store(for: self.destination.id.profileID)
                ).browse(source, cursor: cursor)
                guard self.isCurrent(expected), self.lastInputSignature == self.inputSignature else { return }
                let pagination = Self.calculatePagination(
                    page: page, source: source, requestedCursor: cursor
                )
                if replacingInitialFailure {
                    // A previously failed source takes its original position;
                    // retrying never appends a second occurrence of that row.
                    self.store.sections.append(TVHomeSection(
                        id: rowID, title: CollectionSourceResolver.label(for: source, installedCatalogs: self.installedAddonCatalogs),
                        items: pagination.displayItems, nextSkip: pagination.nextCursor,
                        hasMore: pagination.hasMore
                    ))
                    self.store.sections.sort { (self.rowOrder[$0.id] ?? 0) < (self.rowOrder[$1.id] ?? 0) }
                    if self.store.hero == nil { self.store.hero = pagination.displayItems.first }
                } else if let i = self.store.sections.firstIndex(where: { $0.id == rowID }) {
                    let existing = Set(self.store.sections[i].items.map(\.homeTitleIdentity))
                    self.store.sections[i].items.append(contentsOf: pagination.displayItems.filter {
                        !existing.contains($0.homeTitleIdentity)
                    })
                    self.store.sections[i].nextSkip = pagination.nextCursor
                    // Duplicate-only pages may precede new titles. Require an
                    // advancing provider cursor instead of new display items.
                    self.store.sections[i].hasMore = pagination.hasMore && pagination.nextCursor > cursor
                }
                self.sourceErrors[rowID] = nil
            } catch {
                guard self.isCurrent(expected) else { return }
                // Preserve cards and cursor; retry is an explicit native button.
                self.sourceErrors[rowID] = L10n.string("catalog_load_failed", fallback: "Catalog failed")
            }
        }
    }
}
