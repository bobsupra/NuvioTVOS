import Foundation
import Combine
import OSLog

private let searchViewLogger = Logger(subsystem: "com.pyksel.nuviotvos", category: "search")

/// Content-type filter for the search screen.
enum SearchContentType: String, CaseIterable, Identifiable {
    case all, movie, series, people
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            return L10n.string("library_type_all", fallback: "All")
        case .movie:
            return L10n.string("type_movies", fallback: L10n.string("type_movie", fallback: "Movies"))
        case .series:
            return L10n.string("type_series_plural", fallback: L10n.string("type_series", fallback: "Series"))
        case .people:
            return L10n.string("search_type_people", fallback: "People")
        }
    }
}

@MainActor
class SearchViewModel: ObservableObject {
    @Published var searchText = ""
    @Published var results: [NuvioMeta] = [] {
        didSet { resultsRevision &+= 1 }
    }
    @Published var peopleResults: [TmdbPersonMetadata] = []
    @Published var strongPeopleResults: [TmdbPersonMetadata] = []
    @Published var isLoadingPeople = false
    @Published private(set) var peopleSearchAvailable: Bool
    /// Changes whenever `results` is set (see `ReleasedTitlesMemo`).
    private(set) var resultsRevision = 0
    @Published var isLoading = false
    @Published var error: String?
    @Published var emptyStateReason: CatalogSearchReason?
    @Published var selectedType: SearchContentType = .all
    @Published var recentSearches: [String] = []
    /// Off for a phone that searches for another profile than the television's: its words are neither kept nor shown there.
    var remembersSearches = true {
        didSet { if !remembersSearches, !recentSearches.isEmpty { recentSearches = [] } }
    }
    /// Last focused result card, kept here (outside the view, like
    /// `TVHomeStore.lastFocusedCardID`) so it survives the details push and
    /// returning restores that card instead of snapping to the first result.
    var lastFocusedResultID: String?

    var availableTypes: [SearchContentType] {
        peopleSearchAvailable
            ? SearchContentType.allCases
            : SearchContentType.allCases.filter { $0 != .people }
    }

    private let repository: CatalogRepository
    private let searchTimeout: TimeInterval
    private let peopleSearcher: (String) async -> [TmdbPersonMetadata]
    private let isPeopleSearchAvailableProvider: () -> Bool
    private var allResults: [NuvioMeta] = []
    var order = SearchResultOrder()
    private var cancellables = Set<AnyCancellable>()
    private var searchTask: Task<Void, Never>?
    private var peopleSearchTask: Task<Void, Never>?
    private var peopleSearchGeneration: UInt64 = 0
    private var searchTimeoutTask: Task<Void, Never>?
    private var searchGeneration: UInt64 = 0
    /// Runs after the raw search grid is visible: refreshes the top results'
    /// full `/meta` records so artwork and watched state match Discovery.
    /// Cancelled on every new query so stale enrichment can never be applied.
    private var enrichmentTask: Task<Void, Never>?
    /// Small in-memory cache makes repeated queries (including backspacing)
    /// instantaneous without keeping stale search data on disk. Stores the
    /// enriched results once the background enrichment finishes.
    private var cachedResults: [String: CatalogSearchOutcome] = [:]
    private var cacheOrder: [String] = []
    private var cachedPeopleResults: [String: [TmdbPersonMetadata]] = [:]
    private var peopleCacheOrder: [String] = []
    private var cachedSourceSignature = CinemetaCatalogRepository.searchSourceSignature
    private var sessionCommittedQuery: String?
    private var desiredQueryKey: String?
    private var inFlightQueryKey: String?
    private var displayedResultsQueryKey: String?
    private var hasReceivedResultsForGeneration = false
    /// The profile `recentSearches` was read from. The view model outlives
    /// profile switches, so history is only ever saved back to this profile.
    private var historyProfileScope = ProfileSettings.activeProfileScope

    init(
        repository: CatalogRepository = CinemetaCatalogRepository(),
        searchTimeout: TimeInterval = 10,
        peopleSearcher: @escaping (String) async -> [TmdbPersonMetadata] = {
            await TmdbDetailsService.searchPeople(query: $0)
        },
        isPeopleSearchAvailable: @escaping () -> Bool = {
            TmdbDetailsService.isPeopleSearchAvailable
        }
    ) {
        self.repository = repository
        self.searchTimeout = searchTimeout
        self.peopleSearcher = peopleSearcher
        self.isPeopleSearchAvailableProvider = isPeopleSearchAvailable
        self.peopleSearchAvailable = isPeopleSearchAvailable()
        historyProfileScope = ProfileSettings.activeProfileScope
        recentSearches = SearchHistoryStore.load()

        $searchText
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] text in
                self?.handleQueryChange(text)
            }
            .store(in: &cancellables)

        $searchText
            .dropFirst()
            .removeDuplicates()
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] text in
                self?.performSearch(query: text)
            }
            .store(in: &cancellables)

        // Source changes alter the enabled search targets; Home-only visibility
        // changes are harmless because Search does not filter by Home rows.
        for name in [
            TVHomeCatalogOrder.changedNotification,
            TVHomeCatalogOrder.snapshotChangedNotification,
            NuvioSyncManager.addonOrderChangedNotification,
            IPTVVODLibraryIndex.changedNotification
        ] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.searchSourcesDidChange() }
                .store(in: &cancellables)
        }

        NotificationCenter.default.publisher(for: ProfileSettings.activeProfileChangedNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.resetIfProfileChanged() }
            .store(in: &cancellables)
    }

    /// Runs the reset below once per profile change, whichever notices it
    /// first: the notification, or `reloadRecent()` when a search view appears
    /// before the queued notification is handled.
    func resetIfProfileChanged() {
        guard ProfileSettings.activeProfileScope != historyProfileScope else { return }
        activeProfileDidChange()
    }

    /// Another profile is active: drop everything from the previous one. A
    /// search still running can't commit (its generation is stale), cached
    /// results came from that profile's add-ons and state, and the visible
    /// history is re-read from the new profile instead of carried over.
    func activeProfileDidChange() {
        searchGeneration &+= 1
        peopleSearchGeneration &+= 1
        searchTimeoutTask?.cancel()
        searchTask?.cancel()
        peopleSearchTask?.cancel()
        enrichmentTask?.cancel()
        cachedResults = [:]
        cacheOrder = []
        cachedPeopleResults = [:]
        peopleCacheOrder = []
        cachedSourceSignature = CinemetaCatalogRepository.searchSourceSignature
        sessionCommittedQuery = nil
        desiredQueryKey = nil
        inFlightQueryKey = nil
        displayedResultsQueryKey = nil
        hasReceivedResultsForGeneration = false
        lastFocusedResultID = nil
        allResults = []
        clearPeopleState()
        refreshPeopleSearchAvailability()
        applyFilter()
        showSettled(reason: nil)
        searchText = ""
        loadHistoryFromActiveProfile()
    }

    var hasQuery: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func handleQueryChange(_ query: String) {
        order.release()
        invalidateSourceCacheIfNeeded()
        refreshPeopleSearchAvailability()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchGeneration &+= 1
            peopleSearchGeneration &+= 1
            sessionCommittedQuery = nil
            desiredQueryKey = nil
            inFlightQueryKey = nil
            displayedResultsQueryKey = nil
            hasReceivedResultsForGeneration = false
            searchTimeoutTask?.cancel()
            searchTask?.cancel()
            peopleSearchTask?.cancel()
            enrichmentTask?.cancel()
            allResults = []
            clearPeopleState()
            applyFilter()
            showSettled(reason: nil)
            return
        }

        let cacheKey = Self.normalizedQueryKey(trimmed)
        desiredQueryKey = cacheKey
        if peopleSearchAvailable, let cachedPeople = cachedPeopleResults[cacheKey] {
            peopleSearchGeneration &+= 1
            peopleSearchTask?.cancel()
            applyPeopleResults(cachedPeople, for: trimmed)
        } else if !peopleSearchAvailable {
            clearPeopleState()
        } else if let displayedKey = displayedResultsQueryKey, !Self.sharesQueryPrefix(cacheKey, displayedKey) {
            clearPeopleState()
        }
        if let cached = cachedResults[cacheKey] {
            searchGeneration &+= 1
            searchTimeoutTask?.cancel()
            searchTask?.cancel()
            enrichmentTask?.cancel()
            inFlightQueryKey = nil
            displayedResultsQueryKey = cacheKey
            hasReceivedResultsForGeneration = !cached.results.isEmpty
            allResults = cached.results
            applyFilter()
            showSettled(reason: cached.results.isEmpty ? cached.reason : nil)
            return
        }

        // Keep existing results on screen while the user types forward or backspaces
        // within the same query prefix, and clear immediately on an unrelated query.
        if let displayedKey = displayedResultsQueryKey, !Self.sharesQueryPrefix(cacheKey, displayedKey) {
            displayedResultsQueryKey = nil
            allResults = []
            applyFilter()
        }

        // Let an already-running prefix search finish streaming results while the
        // next debounced query waits, instead of cancelling on every keystroke.
        let keepInFlightPrefix = inFlightQueryKey.map { cacheKey.hasPrefix($0) } ?? false
        if !keepInFlightPrefix {
            searchGeneration &+= 1
            searchTimeoutTask?.cancel()
            searchTask?.cancel()
            inFlightQueryKey = nil
            hasReceivedResultsForGeneration = false
        }
        enrichmentTask?.cancel()
        showLoading()
    }

    /// Runs at every keystroke and again when its search starts. `@Published`
    /// redraws Search even for an equal value, so only a change is assigned.
    private func showLoading() {
        if !isLoading { isLoading = true }
        if error != nil { error = nil }
        if emptyStateReason != nil { emptyStateReason = nil }
    }

    /// The same for everything that ends or resets a search. A query answered
    /// from the cache or emptied runs it at the keystroke and again after its wait.
    private func showSettled(error newError: String? = nil, reason: CatalogSearchReason?) {
        if error != newError { error = newError }
        if emptyStateReason != reason { emptyStateReason = reason }
        if isLoading { isLoading = false }
    }

    func performSearch(query: String) {
        invalidateSourceCacheIfNeeded()
        refreshPeopleSearchAvailability()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // CloudStream searches for other words stop: nobody waits for them (CS3Bridge).
        CS3Runtime.shared.stop([.search], except: { $0 == .search(CS3Work.Purpose.words(trimmed)) })
        let cacheKey = Self.normalizedQueryKey(trimmed)
        desiredQueryKey = trimmed.isEmpty ? nil : cacheKey
        searchGeneration &+= 1
        let generation = searchGeneration
        // The profile this search belongs to, whatever the history shows when it ends.
        let originProfileScope = ProfileSettings.activeProfileScope
        searchTimeoutTask?.cancel()
        searchTask?.cancel()
        enrichmentTask?.cancel()
        hasReceivedResultsForGeneration = false

        guard !trimmed.isEmpty else {
            peopleSearchGeneration &+= 1
            peopleSearchTask?.cancel()
            inFlightQueryKey = nil
            displayedResultsQueryKey = nil
            allResults = []
            clearPeopleState()
            applyFilter()
            showSettled(reason: nil)
            return
        }

        performPeopleSearch(query: trimmed, cacheKey: cacheKey)

        if let cached = cachedResults[cacheKey] {
            searchViewLogger.notice(
                "search cache_hit=\(true, privacy: .public) results=\(cached.results.count, privacy: .public) complete=\(true, privacy: .public)"
            )
            inFlightQueryKey = nil
            displayedResultsQueryKey = cacheKey
            hasReceivedResultsForGeneration = !cached.results.isEmpty
            allResults = cached.results
            applyFilter()
            showSettled(reason: cached.results.isEmpty ? cached.reason : nil)
            if !cached.results.isEmpty { commitRecentSearch(trimmed, from: originProfileScope) }
            if SearchResultEnrichment.hasIncompleteLeadingResults(cached.results, and: order.closestShow(in: cached.results, for: cacheKey)) {
                enrich(cached.results, cacheKey: cacheKey, generation: generation, cacheable: true)
            }
            return
        }

        if let displayedKey = displayedResultsQueryKey, !Self.sharesQueryPrefix(cacheKey, displayedKey) {
            displayedResultsQueryKey = nil
            allResults = []
            applyFilter()
        }

        inFlightQueryKey = cacheKey
        showLoading()

        let timeoutSeconds = self.searchTimeout
        searchTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.handleSearchTimeout(generation: generation, queryKey: cacheKey)
        }

        searchTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await progress in self.repository.searchProgressively(query: trimmed) {
                    guard !Task.isCancelled, self.searchGeneration == generation else { return }
                    let isCurrentQuery = self.desiredQueryKey == cacheKey
                    let isRelevantPrefix = self.desiredQueryKey?.hasPrefix(cacheKey) == true

                    if !progress.isFinal {
                        if !progress.results.isEmpty && (isCurrentQuery || isRelevantPrefix) {
                            if isCurrentQuery {
                                self.hasReceivedResultsForGeneration = true
                            }
                            self.displayedResultsQueryKey = cacheKey
                            self.allResults = progress.results
                            self.applyFilter()
                            if self.error != nil { self.error = nil }
                        }
                    } else {
                        self.searchTimeoutTask?.cancel()
                        self.inFlightQueryKey = nil

                        if isCurrentQuery {
                            let found = progress.results
                            self.hasReceivedResultsForGeneration = !found.isEmpty
                            self.allResults = found
                            self.displayedResultsQueryKey = found.isEmpty ? nil : cacheKey
                            if progress.isComplete {
                                self.cache(
                                    CatalogSearchOutcome(results: found, isComplete: true, reason: progress.reason),
                                    for: cacheKey
                                )
                            }
                            self.applyFilter()
                            if !found.isEmpty { self.commitRecentSearch(trimmed, from: originProfileScope) }
                            let reason = progress.isComplete
                                ? (found.isEmpty ? progress.reason : nil)
                                : .requestFailed
                            self.showSettled(
                                error: reason == .requestFailed && found.isEmpty
                                    ? L10n.string(
                                        "search_error_network",
                                        fallback: "Couldn’t complete search. Check your connection and try again."
                                    )
                                    : nil,
                                reason: reason
                            )
                            if SearchResultEnrichment.hasIncompleteLeadingResults(found, and: self.order.closestShow(in: found, for: cacheKey)) {
                                self.enrich(
                                    found,
                                    cacheKey: cacheKey,
                                    generation: generation,
                                    cacheable: progress.isComplete
                                )
                            }
                        } else if isRelevantPrefix {
                            if !progress.results.isEmpty {
                                self.displayedResultsQueryKey = cacheKey
                                self.allResults = progress.results
                                self.applyFilter()
                            }
                            if progress.isComplete {
                                self.cache(
                                    CatalogSearchOutcome(
                                        results: progress.results,
                                        isComplete: true,
                                        reason: progress.reason
                                    ),
                                    for: cacheKey
                                )
                            }
                        }
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.searchGeneration == generation else { return }
                self.searchTimeoutTask?.cancel()
                self.inFlightQueryKey = nil
                if self.desiredQueryKey == cacheKey {
                    self.displayedResultsQueryKey = nil
                    self.allResults = []
                    self.applyFilter()
                    self.showSettled(error: CatalogSearchReason.requestFailed.title, reason: .requestFailed)
                }
            }
        }
    }

    private func handleSearchTimeout(generation: UInt64, queryKey: String) {
        guard self.searchGeneration == generation, self.isLoading else { return }
        self.searchTask?.cancel()
        self.inFlightQueryKey = nil
        guard self.desiredQueryKey == queryKey else { return }

        if self.hasReceivedResultsForGeneration && !self.allResults.isEmpty {
            self.showSettled(reason: nil)
            if SearchResultEnrichment.hasIncompleteLeadingResults(self.allResults, and: self.order.closestShow(in: self.allResults, for: queryKey)) {
                self.enrich(
                    self.allResults,
                    cacheKey: queryKey,
                    generation: generation,
                    cacheable: false
                )
            }
        } else {
            self.displayedResultsQueryKey = nil
            self.allResults = []
            self.applyFilter()
            self.showSettled(
                error: L10n.string(
                    "search_error_timeout",
                    fallback: "Search timed out. Check your connection and try again."
                ),
                reason: .requestFailed
            )
        }
    }

    /// Refreshes the top raw results with their full `/meta` records without
    /// blocking the grid already on screen, then swaps them into `allResults`
    /// and the filter. Complete outcomes may also update the query cache. Cancelled whenever the query
    /// changes; the query-key guard is a second line of defense against a
    /// stale enrichment landing on a newer result list.
    @MainActor
    private func enrich(_ found: [NuvioMeta], cacheKey: String, generation: UInt64, cacheable: Bool) {
        enrichmentTask?.cancel()
        enrichmentTask = Task { [weak self] in
            guard let self else { return }
            let enriched = await SearchResultEnrichment.enrich(
                found,
                and: self.order.closestShow(in: found, for: cacheKey),
                repository: self.repository
            )
            guard !Task.isCancelled,
                  self.searchGeneration == generation,
                  self.desiredQueryKey == cacheKey else { return }
            self.allResults = enriched
            if cacheable {
                self.cache(CatalogSearchOutcome(results: enriched, isComplete: true), for: cacheKey)
            }
            self.applyFilter()
        }
    }

    private static func normalizedQueryKey(_ trimmed: String) -> String {
        trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func sharesQueryPrefix(_ lhs: String, _ rhs: String) -> Bool {
        !lhs.isEmpty && !rhs.isEmpty && (lhs.hasPrefix(rhs) || rhs.hasPrefix(lhs))
    }

    func setType(_ type: SearchContentType) {
        selectedType = type
        order.release()
        applyFilter()
    }

    /// The results in the order the sources list them, which tells voice search the best known.
    var listedResults: [NuvioMeta] {
        switch selectedType {
        case .all: allResults
        case .movie: allResults.filter { $0.type == "movie" }
        case .series: allResults.filter { $0.type == "series" }
        case .people: []
        }
    }

    private func applyFilter() {
        let shown = selectedType == .all
            ? order.arrange(allResults, for: displayedResultsQueryKey ?? "")
            : listedResults
        // Every field is compared, so an enriched title with the same id still shows.
        if results != shown { results = shown }
    }

    private func refreshPeopleSearchAvailability() {
        let available = isPeopleSearchAvailableProvider()
        if peopleSearchAvailable != available {
            peopleSearchAvailable = available
        }
        if !available {
            peopleSearchGeneration &+= 1
            peopleSearchTask?.cancel()
            clearPeopleState()
            if selectedType == .people {
                selectedType = .all
            }
        }
    }

    private func clearPeopleState() {
        if !peopleResults.isEmpty { peopleResults = [] }
        if !strongPeopleResults.isEmpty { strongPeopleResults = [] }
        if isLoadingPeople { isLoadingPeople = false }
    }

    private func applyPeopleResults(_ people: [TmdbPersonMetadata], for query: String) {
        if peopleResults != people { peopleResults = people }
        let strong = TmdbDetailsService.strongPersonMatches(from: people, for: query)
        if strongPeopleResults != strong { strongPeopleResults = strong }
        if isLoadingPeople { isLoadingPeople = false }
    }

    private func performPeopleSearch(query: String, cacheKey: String) {
        peopleSearchGeneration &+= 1
        let generation = peopleSearchGeneration
        peopleSearchTask?.cancel()

        guard peopleSearchAvailable, query.count >= 2 else {
            clearPeopleState()
            return
        }

        if let cached = cachedPeopleResults[cacheKey] {
            applyPeopleResults(cached, for: query)
            return
        }

        if !isLoadingPeople { isLoadingPeople = true }
        peopleSearchTask = Task { [weak self] in
            guard let self else { return }
            let found = await self.peopleSearcher(query)
            guard !Task.isCancelled,
                  self.peopleSearchGeneration == generation,
                  self.desiredQueryKey == cacheKey else { return }
            self.cachePeople(found, for: cacheKey)
            self.applyPeopleResults(found, for: query)
        }
    }

    private func cachePeople(_ people: [TmdbPersonMetadata], for key: String) {
        peopleCacheOrder.removeAll { $0 == key }
        peopleCacheOrder.append(key)
        cachedPeopleResults[key] = people

        while peopleCacheOrder.count > 12 {
            cachedPeopleResults.removeValue(forKey: peopleCacheOrder.removeFirst())
        }
    }

    func applyRecent(_ term: String) {
        searchText = term
    }

    func clearRecent() {
        sessionCommittedQuery = nil
        recentSearches = []
        if remembersSearches { SearchHistoryStore.save([]) }
    }

    /// Re-reads the shared recent-search list. `NetflixSearchViewModel` writes
    /// the same key, so whichever search style isn't on screen goes stale until
    /// its view reappears.
    func reloadRecent() {
        // A search view can appear before the profile-change notification is
        // handled: reset here so no work from the previous profile survives.
        if ProfileSettings.activeProfileScope != historyProfileScope {
            activeProfileDidChange()
        } else {
            loadHistoryFromActiveProfile()
            refreshPeopleSearchAvailability()
        }
    }

    private func loadHistoryFromActiveProfile() {
        historyProfileScope = ProfileSettings.activeProfileScope
        recentSearches = remembersSearches ? SearchHistoryStore.load() : []
    }

    func clear() {
        sessionCommittedQuery = nil
        if emptyStateReason != nil { emptyStateReason = nil }
        searchText = ""
    }

    func commitCurrentSearch() {
        guard hasQuery else { return }
        commitRecentSearch(searchText, from: ProfileSettings.activeProfileScope)
    }

    /// Saves `term` only to the profile the search started on, and only while
    /// that profile is active and is the one the visible history came from.
    private func commitRecentSearch(_ term: String, from originProfileScope: String) {
        guard remembersSearches else { return }
        let active = ProfileSettings.activeProfileScope
        guard originProfileScope == active, historyProfileScope == active else {
            // A search from another profile, or a switch not handled yet: never
            // save it here, and never merge another profile's list into this one.
            resetIfProfileChanged()
            return
        }
        // Recent Searches may have been switched back on since this list was
        // loaded as empty. Start from the stored list, or saving would
        // replace it with this one term.
        if recentSearches.isEmpty, SearchHistoryStore.isEnabled() {
            let stored = SearchHistoryStore.load()
            if !stored.isEmpty { recentSearches = stored }
        }
        let (updated, newSession) = SearchHistoryStore.commit(
            term,
            current: recentSearches,
            sessionQuery: sessionCommittedQuery
        )
        guard updated != recentSearches else { return }
        sessionCommittedQuery = newSession
        recentSearches = updated
        SearchHistoryStore.save(updated)
    }

    private func searchSourcesDidChange() {
        guard invalidateSourceCacheIfNeeded() else { return }
        if hasQuery { performSearch(query: searchText) }
    }

    @discardableResult
    private func invalidateSourceCacheIfNeeded() -> Bool {
        let signature = CinemetaCatalogRepository.searchSourceSignature
        guard signature != cachedSourceSignature else { return false }
        cachedSourceSignature = signature
        searchGeneration &+= 1
        searchTimeoutTask?.cancel()
        searchTask?.cancel()
        enrichmentTask?.cancel()
        cachedResults.removeAll()
        cacheOrder.removeAll()
        desiredQueryKey = nil
        inFlightQueryKey = nil
        displayedResultsQueryKey = nil
        hasReceivedResultsForGeneration = false
        allResults = []
        applyFilter()
        showSettled(reason: nil)
        return true
    }

    private func cache(_ outcome: CatalogSearchOutcome, for key: String) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        cachedResults[key] = outcome

        while cacheOrder.count > 12 {
            cachedResults.removeValue(forKey: cacheOrder.removeFirst())
        }
    }
}
