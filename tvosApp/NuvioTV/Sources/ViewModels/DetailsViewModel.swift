//
//  DetailsViewModel.swift
//  NuvioTV
//
//  ViewModel for content details screen
//

import Foundation
import Combine
import AetherEngine

struct DetailsBackgroundResolutionIdentity: Equatable, Sendable {
    let streamID: String
    let episodeID: String?
    let candidate: NuvioStream

    static func == (lhs: DetailsBackgroundResolutionIdentity, rhs: DetailsBackgroundResolutionIdentity) -> Bool {
        let left = lhs.candidate
        let right = rhs.candidate
        guard lhs.streamID == rhs.streamID,
              lhs.episodeID == rhs.episodeID,
              left.id == right.id,
              left.directURL == right.directURL,
              (left.httpHeaders ?? [:]) == (right.httpHeaders ?? [:]) else {
            return false
        }
        guard left.directURL == nil else { return true }
        return left.effectiveInfoHash == right.effectiveInfoHash
            && left.effectiveFileIdx == right.effectiveFileIdx
            && left.sources == right.sources
            && left.filename == right.filename
    }
}

struct DetailsSavedPlaybackTarget: Equatable, Sendable {
    let url: URL
    let httpHeaders: [String: String]
}

enum DetailsSavedPlaybackTargetResolver {
    typealias Lookup = (String, Int?, Int?, String?) -> (url: String, httpHeaders: [String: String])?

    static func resolve(
        metaID: String,
        episode: NuvioVideo?,
        profileID: String?,
        reuseEnabled: Bool,
        manualPicker: Bool,
        allowsEpisodeMismatch: Bool = true,
        lookup: Lookup
    ) -> DetailsSavedPlaybackTarget? {
        guard reuseEnabled, !manualPicker,
              let saved = lookup(metaID, episode?.season, episode?.episode, profileID),
              let url = URL(string: saved.url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return nil }
        if scheme == "http" || scheme == "https" {
            guard url.host != nil else { return nil }
        }
        if let episode,
           StreamEpisodeTarget(
                season: episode.season,
                episode: episode.episode,
                allowsMismatch: allowsEpisodeMismatch
           ).match(url: url) == .mismatch {
            return nil
        }
        return DetailsSavedPlaybackTarget(url: url, httpHeaders: saved.httpHeaders)
    }
}

enum DetailsPlaybackPrewarmPolicy {
    static func shouldPrewarm(
        url: URL?,
        backend: PlayerBackendKind,
        backgroundStreamPreFetchEnabled: Bool,
        smartStreamSelectionEnabled: Bool,
        usesExternalPlayer: Bool,
        isPlayableMovieOrEpisode: Bool,
        isLiveOrSports: Bool,
        isSavedPlaybackTarget: Bool = false
    ) -> Bool {
        guard let url,
              backgroundStreamPreFetchEnabled,
              smartStreamSelectionEnabled || isSavedPlaybackTarget,
              !usesExternalPlayer,
              isPlayableMovieOrEpisode,
              !isLiveOrSports,
              backend == .aether,
              PlaybackBackendPolicy.isRemoteHTTP(url.absoluteString),
              !PlaybackBackendPolicy.isHLS(url.absoluteString),
              let host = url.host?.lowercased(),
              host != "::1",
              !host.hasPrefix("127."),
              host != "localhost",
              !host.hasSuffix(".localhost"),
              host != "googlevideo.com",
              !host.hasSuffix(".googlevideo.com") else {
            return false
        }
        return true
    }
}

private final class DetailsPlaybackWarmOperationState: @unchecked Sendable {
    enum Status { case running, prepared, claimed, cancelled }

    private let lock = NSLock()
    private var storedStatus = Status.running

    var status: Status {
        lock.lock(); defer { lock.unlock() }
        return storedStatus
    }

    var isClaimed: Bool { status == .claimed }

    func markPrepared() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard storedStatus == .running else { return false }
        storedStatus = .prepared
        return true
    }

    func claimPrepared() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard storedStatus == .prepared else { return false }
        storedStatus = .claimed
        return true
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        if storedStatus != .claimed { storedStatus = .cancelled }
    }
}

/// Owns the one Details prewarm and serializes replacement cleanup so a late
/// canceled fetch cannot discard a newer warm for the same URL.
@MainActor
final class DetailsPlaybackPrewarmer {
    typealias WarmSource = @Sendable (URL, [String: String]) async -> Void
    typealias WarmSourceWithStart = @Sendable (URL, [String: String], Double?) async -> Void
    typealias DiscardSource = @Sendable (URL) -> Void
    typealias WarmRangeProbe = @Sendable (URL, [String: String], String, UUID) async -> Void
    typealias DiscardRangeProbe = @Sendable (UUID) -> Void
    typealias PreparedWarmHook = @Sendable () async -> Void

    private struct Key: Equatable, Sendable {
        let url: URL
        let headers: [String: String]
        let hybridProfileID: String?
        let startPosition: Double?

        static func == (lhs: Key, rhs: Key) -> Bool {
            lhs.url.absoluteString == rhs.url.absoluteString
                && lhs.headers == rhs.headers
                && lhs.hybridProfileID == rhs.hybridProfileID
                && lhs.startPosition == rhs.startPosition
        }
    }

    private let warmSource: WarmSource
    private let warmSourceWithStart: WarmSourceWithStart?
    private let discardSource: DiscardSource
    private let warmRangeProbe: WarmRangeProbe?
    private let discardRangeProbe: DiscardRangeProbe?
    private let afterWarmPrepared: PreparedWarmHook
    private var requestedKey: Key?
    private var activeKey: Key?
    private var completedKey: Key?
    private var activeGeneration: UInt64?
    private var activeWarmID: UUID?
    private var completedWarmID: UUID?
    private var activeOperationState: DetailsPlaybackWarmOperationState?
    private var completedOperationState: DetailsPlaybackWarmOperationState?
    private var detachedWarmTask: Task<Void, Never>?
    private var settlementTask: Task<Void, Never>?
    private var nextGeneration: UInt64 = 0
    private var isContextActive = true
    private var didHandOff = false

    init(
        warm: @escaping WarmSource,
        warmWithStart: WarmSourceWithStart? = nil,
        discard: @escaping DiscardSource,
        warmRangeProbe: WarmRangeProbe? = nil,
        discardRangeProbe: DiscardRangeProbe? = nil,
        afterWarmPrepared: @escaping PreparedWarmHook = {}
    ) {
        warmSource = warm
        warmSourceWithStart = warmWithStart
        discardSource = discard
        self.warmRangeProbe = warmRangeProbe
        self.discardRangeProbe = discardRangeProbe
        self.afterWarmPrepared = afterWarmPrepared
    }

    static func engineBacked() -> DetailsPlaybackPrewarmer {
        DetailsPlaybackPrewarmer(
            warm: { url, headers in
                _ = await AetherEngine.prewarm(url: url, httpHeaders: headers)
            },
            warmWithStart: { url, headers, startPosition in
                _ = await AetherEngine.prewarm(
                    url: url,
                    httpHeaders: headers,
                    startPosition: startPosition
                )
            },
            discard: { url in
                AetherEngine.discardPrewarmedSource(url: url)
            },
            warmRangeProbe: { url, headers, profileID, token in
                _ = await PlaybackStreamCacheManager.shared.warmRangeProbeMemo(
                    url: url, headers: headers, profileID: profileID, token: token
                )
            },
            discardRangeProbe: { token in
                PlaybackStreamCacheManager.discardRangeProbeMemo(token: token)
            }
        )
    }

    static func resolvedPrewarmStartPosition(
        episode: NuvioVideo?,
        continueItem: ContinueWatchingItem?
    ) -> Double? {
        guard let item = continueItem, item.position.isFinite, item.position > 1.0 else {
            return nil
        }
        if item.duration.isFinite, item.duration > 0, item.position >= item.duration - 5.0 {
            return nil
        }
        if let episode {
            guard item.season == episode.season, item.episode == episode.episode else {
                return nil
            }
        }
        return item.position
    }

    func activateContext() {
        didHandOff = false
        isContextActive = true
    }

    func warm(
        url: URL,
        headers: [String: String],
        hybridProfileID: String? = nil,
        startPosition: Double? = nil
    ) {
        guard isContextActive, !didHandOff else { return }
        let normalizedStart = startPosition.flatMap { $0.isFinite && $0 > 1.0 ? $0 : nil }
        let key = Key(
            url: url,
            headers: headers,
            hybridProfileID: hybridProfileID,
            startPosition: normalizedStart
        )
        if requestedKey == key || completedKey == key { return }

        if let completedKey {
            if let completedWarmID, completedOperationState?.isClaimed != true {
                completedOperationState?.cancel()
                discardWarm(completedKey, token: completedWarmID)
            }
            self.completedKey = nil
            self.completedWarmID = nil
            self.completedOperationState = nil
        }
        requestedKey = key

        if let activeKey {
            if activeKey != key {
                activeOperationState?.cancel()
                detachedWarmTask?.cancel()
                if let activeWarmID { discardWarm(activeKey, token: activeWarmID) }
            }
            return
        }
        beginWarm(key)
    }

    /// Cancel the current warm while keeping this Details context available for
    /// another candidate, such as when selection changes to a non-HTTP source.
    func discardCurrent() {
        guard !didHandOff else { return }
        requestedKey = nil
        if let completedKey {
            if let completedWarmID, completedOperationState?.isClaimed != true {
                completedOperationState?.cancel()
                discardWarm(completedKey, token: completedWarmID)
            }
            self.completedKey = nil
            self.completedWarmID = nil
            self.completedOperationState = nil
        }
        activeOperationState?.cancel()
        detachedWarmTask?.cancel()
        if let activeKey, let activeWarmID { discardWarm(activeKey, token: activeWarmID) }
    }

    /// Ends Details work. A successfully matched handoff already transferred
    /// ownership to playback and is intentionally retained for engine adoption.
    func endContext() {
        guard !didHandOff else { return }
        isContextActive = false
        discardCurrent()
    }

    @discardableResult
    func handOff(urlString: String, headers: [String: String], retainOnlyIf allowed: Bool) -> Bool {
        guard !didHandOff else { return false }
        let actualURL = URL(string: urlString)
        let requestMatches = allowed
            && actualURL?.absoluteString == completedKey?.url.absoluteString
            && headers == completedKey?.headers

        let claimedCompletedWarm = requestMatches && completedOperationState?.claimPrepared() == true
        let claimedActiveWarm = !claimedCompletedWarm
            && allowed
            && actualURL?.absoluteString == activeKey?.url.absoluteString
            && headers == activeKey?.headers
            && activeOperationState?.claimPrepared() == true
        let matchedWarm = claimedCompletedWarm || claimedActiveWarm

        isContextActive = false
        didHandOff = true
        requestedKey = nil
        if matchedWarm {
            if claimedCompletedWarm {
                completedKey = nil
                completedWarmID = nil
                completedOperationState = nil
            } else {
                // Release actor-owned state so a returned Details context can
                // warm a new candidate before this operation's settlement runs.
                activeKey = nil
                activeWarmID = nil
                activeOperationState = nil
                activeGeneration = nil
            }
            // A claimed active operation may still be awaiting MainActor settlement.
            // Its operation state now owns the bytes through deinit and settlement.
            return true
        }

        activeOperationState?.cancel()
        detachedWarmTask?.cancel()
        if let activeKey, let activeWarmID {
            discardWarm(activeKey, token: activeWarmID)
        }
        if let completedKey, let completedWarmID {
            completedOperationState?.cancel()
            discardWarm(completedKey, token: completedWarmID)
            self.completedKey = nil
            self.completedWarmID = nil
            self.completedOperationState = nil
        }
        return false
    }

    deinit {
        if !didHandOff, activeOperationState?.isClaimed != true {
            activeOperationState?.cancel()
            detachedWarmTask?.cancel()
        }
        if !didHandOff, activeOperationState?.isClaimed != true, let activeKey, let activeWarmID {
            discardSource(activeKey.url)
            discardRangeProbe?(activeWarmID)
        }
        if !didHandOff, completedOperationState?.isClaimed != true, let completedKey, let completedWarmID {
            discardSource(completedKey.url)
            discardRangeProbe?(completedWarmID)
        }
    }

    /// Test seam that waits for the current bounded operation to settle.
    func waitForCurrentOperation() async {
        while true {
            let generation = nextGeneration
            let task = settlementTask
            await task?.value
            if nextGeneration == generation { return }
        }
    }

    func settlementTaskForTesting() -> Task<Void, Never>? { settlementTask }

    private func beginWarm(_ key: Key) {
        nextGeneration &+= 1
        let generation = nextGeneration
        activeGeneration = generation
        activeKey = key
        let warmID = UUID()
        activeWarmID = warmID
        let operationState = DetailsPlaybackWarmOperationState()
        activeOperationState = operationState

        let operation = Task.detached(priority: .utility) { [warmSource, warmSourceWithStart, discardSource, warmRangeProbe, discardRangeProbe, afterWarmPrepared] in
            guard !Task.isCancelled else {
                operationState.cancel()
                discardSource(key.url)
                discardRangeProbe?(warmID)
                return
            }
            async let sourceWarm: Void = {
                if let warmSourceWithStart {
                    await warmSourceWithStart(key.url, key.headers, key.startPosition)
                } else {
                    await warmSource(key.url, key.headers)
                }
            }()
            if let profileID = key.hybridProfileID, let warmRangeProbe {
                async let cacheProbe: Void = warmRangeProbe(key.url, key.headers, profileID, warmID)
                _ = await (sourceWarm, cacheProbe)
            } else {
                await sourceWarm
            }
            guard operationState.markPrepared() else {
                discardSource(key.url)
                discardRangeProbe?(warmID)
                return
            }
            await afterWarmPrepared()
            if operationState.status == .cancelled {
                discardSource(key.url)
                discardRangeProbe?(warmID)
            }
        }
        detachedWarmTask = operation
        settlementTask = Task { @MainActor [weak self] in
            await operation.value
            self?.finishWarm(
                key, token: warmID, generation: generation,
                wasCancelled: operation.isCancelled, operationState: operationState
            )
        }
    }

    private func finishWarm(
        _ key: Key,
        token: UUID,
        generation: UInt64,
        wasCancelled: Bool,
        operationState: DetailsPlaybackWarmOperationState
    ) {
        guard activeGeneration == generation else { return }

        if operationState.isClaimed {
            activeKey = nil
            activeWarmID = nil
            activeOperationState = nil
            activeGeneration = nil
            detachedWarmTask = nil
            return
        }

        let isStale = wasCancelled || operationState.status == .cancelled || !isContextActive || requestedKey != key
        if isStale {
            operationState.cancel()
            // This runs before any replacement starts, so an old same-URL fetch
            // cannot remove bytes written by the replacement. Duplicate per-URL
            // take after the operation's own late-cancel cleanup is harmless.
            discardWarm(key, token: token)
        } else {
            completedKey = key
            completedWarmID = token
            completedOperationState = operationState
        }

        activeKey = nil
        activeWarmID = nil
        activeOperationState = nil
        activeGeneration = nil
        detachedWarmTask = nil

        guard isContextActive, !didHandOff, let requestedKey else { return }
        if requestedKey != key || isStale {
            beginWarm(requestedKey)
        }
    }

    private func discardWarm(_ key: Key, token: UUID) {
        discardSource(key.url)
        discardRangeProbe?(token)
    }
}

/// Selects where Details gets its progressive stream results. Keeping this
/// decision at composition time makes the view model independent of concrete
/// repository types and lets tests use deterministic repository streams.
enum DetailsStreamDiscoveryMode: Equatable {
    case shared
    case repository
}

@MainActor
class DetailsViewModel: ObservableObject {
    typealias AsyncDelay = () async throws -> Void
    typealias EnrichmentStarter = @MainActor (NuvioMeta, UInt64) -> Void
    typealias ParentalGuideLoader = (NuvioMeta) async -> [PlayerContentWarning]

    @Published private(set) var uiState = DetailsUiState()
    private(set) var didLoadMetadataSuccessfully = false
    private(set) var metadataLoadError: String?
    private(set) var prefetchedStreamId: String?
    private(set) var prefetchedEpisode: NuvioVideo?
    private(set) var prefetchStartTime: Date?
    private(set) var requestedStreamId: String?
    /// The stream id of what the viewer chose to play on this title. Once set,
    /// pre-fetch may not load another episode's streams over it.
    private(set) var chosenStreamId: String?
    private(set) var requestedStreamEpisode: NuvioVideo?
    private var requestedStreamIsBackgroundPrefetch = false

    private let repository: CatalogRepository
    private let streamDiscoveryMode: DetailsStreamDiscoveryMode
    private var metadataTask: Task<Void, Never>?
    private var streamObserveTask: Task<Void, Never>?
    private var enrichmentTask: Task<Void, Never>?
    private var deferredLoadTask: Task<Void, Never>?
    /// The pictures a MyAnimeList title's Related row is waiting for (`fillMALRelatedPictures`).
    private var relatedPicturesTask: Task<Void, Never>?
    private var relatedPicturesRequest: String?
    /// The anime reviews asked for this title (`loadAnimeReviews`).
    private var animeReviewsRequest: String?
    /// IMDb parental guide advisories asked for this title (`loadParentalGuide`).
    private var parentalGuideTask: Task<Void, Never>?
    private var parentalGuideRequest: String?
    private(set) var watchlistMutationTask: Task<Void, Never>?
    /// Invalidates every asynchronous completion from an older details load.
    /// This is intentionally separate from the content id: the same title can
    /// be refreshed while its previous request is still in flight.
    private var detailsRequestGeneration: UInt64 = 0
    private var watchlistMutationGeneration: UInt64 = 0
    private var seriesGraphRatingsByGeneration: (generation: UInt64, ratings: [String: SeriesGraphEpisodeRating])?
    private var seriesGraphVideoBaselineByGeneration: (generation: UInt64, metaId: String, videos: [NuvioVideo])?
    private var observedRequestKey: String?
    private var lastAppliedStreamsRequestKey: String?
    private var lastAppliedStreamsRevision: UInt64?
    private let deferredPreparationDelay: AsyncDelay
    private let injectedEnrichmentStarter: EnrichmentStarter?
    private let isParentalGuideEnabled: @MainActor () -> Bool
    private let parentalGuideLoader: ParentalGuideLoader
    private let watchlistContext: @MainActor () -> SelectedLibraryMutationContext?
    private let remoteWatchlistMutation: @MainActor (NuvioMeta, Bool, SelectedLibraryMutationContext) async -> Bool

    init(
        repository: CatalogRepository,
        streamDiscoveryMode: DetailsStreamDiscoveryMode = .shared,
        deferredPreparationDelay: @escaping AsyncDelay = {
            try await Task.sleep(nanoseconds: 350_000_000)
        },
        enrichmentStarter: EnrichmentStarter? = nil,
        isParentalGuideEnabled: @escaping @MainActor () -> Bool = {
            DetailsParentalGuideSettings.isEnabled()
        },
        parentalGuideLoader: @escaping ParentalGuideLoader = { meta in
            await ContentWarningsRepository.shared.warnings(for: meta)
        },
        watchlistContext: @escaping @MainActor () -> SelectedLibraryMutationContext? = {
            SelectedLibraryMutationContext()
        },
        remoteWatchlistMutation: @escaping @MainActor (NuvioMeta, Bool, SelectedLibraryMutationContext) async -> Bool = { meta, membership, context in
            await SelectedLibraryService.setWatchlist(meta, isInWatchlist: membership, context: context)
        }
    ) {
        self.repository = repository
        self.streamDiscoveryMode = streamDiscoveryMode
        self.deferredPreparationDelay = deferredPreparationDelay
        self.injectedEnrichmentStarter = enrichmentStarter
        self.isParentalGuideEnabled = isParentalGuideEnabled
        self.parentalGuideLoader = parentalGuideLoader
        self.watchlistContext = watchlistContext
        self.remoteWatchlistMutation = remoteWatchlistMutation
    }

    @discardableResult
    func loadDetails(
        id: String,
        type: String,
        relatedItemsSnapshot: [RelatedTitle]? = nil,
        collectionSnapshot: TmdbMovieCollection? = nil,
        relatedPeopleSnapshot: [TmdbPersonMetadata]? = nil,
        relatedCompaniesSnapshot: [MetaCompany]? = nil,
        simklRatingsSnapshot: SimklTitleRatings? = nil
    ) -> Task<Void, Never> {
        TVHomeDebugTrace.log("details.load.begin id=\(id) type=\(type)")
        didLoadMetadataSuccessfully = false
        metadataLoadError = nil
        metadataTask?.cancel()
        deferredLoadTask?.cancel()
        streamObserveTask?.cancel()
        enrichmentTask?.cancel()
        parentalGuideTask?.cancel()
        parentalGuideTask = nil
        parentalGuideRequest = nil
        uiState.isLoadingEnrichment = false
        prefetchedStreamId = nil
        prefetchedEpisode = nil
        prefetchStartTime = nil
        chosenStreamId = nil
        if let requested = requestedStreamId {
            let isSameTarget: Bool
            if requestedStreamEpisode != nil {
                isSameTarget = requested == id
                    || requested.hasPrefix(id + ":")
                    || uiState.meta?.matches(id: id) == true
            } else {
                isSameTarget = requested == id
                    || (requested.hasPrefix("tmdb:") && id.hasPrefix("tmdb:"))
                    || (requested.hasPrefix("tt") && id.hasPrefix("tt"))
            }
            if !isSameTarget {
                requestedStreamId = nil
                requestedStreamEpisode = nil
                requestedStreamIsBackgroundPrefetch = false
            }
        } else if requestedStreamEpisode != nil {
            requestedStreamEpisode = nil
            requestedStreamIsBackgroundPrefetch = false
        }
        restoreSeriesGraphVideoBaselineIfCurrent()
        seriesGraphRatingsByGeneration = nil
        seriesGraphVideoBaselineByGeneration = nil
        detailsRequestGeneration &+= 1
        let requestGeneration = detailsRequestGeneration
        let hasRelatedItemsSnapshot = relatedItemsSnapshot != nil

        // Check if metadata is already in memory so we can render frame 0 instantly without showing a spinner.
        // Any cached catalog entry already has the title, artwork, rating, and description needed for frame 0,
        // allowing the details screen to appear immediately while full details and episode guides load in the background.
        var cachedHadImdbId = false
        var cachedSeedID: String?
        if let cached = repository.cachedMetadata(for: id),
           !cached.name.isEmpty {
            cachedSeedID = cached.id
            cachedHadImdbId = NuvioMeta.canonicalImdbID(from: cached.imdbId ?? "") != nil
                || NuvioMeta.canonicalImdbID(from: cached.id) != nil
            uiState = DetailsUiState(
                isLoading: false,
                meta: seedingCachedRatings(into: cached),
                error: nil,
                isInWatchlist: SelectedLibraryService.isInLibrary(meta: cached),
                isWatched: WatchedStore.contains(meta: cached),
                moreLikeThis: relatedItemsSnapshot ?? [],
                collection: collectionSnapshot,
                companies: relatedCompaniesSnapshot ?? [],
                people: relatedPeopleSnapshot ?? [],
                simklRatings: simklRatingsSnapshot
            )
            if let enrichmentStarter = injectedEnrichmentStarter {
                enrichmentStarter(cached, requestGeneration)
            } else {
                loadEnrichment(
                    for: cached,
                    generation: requestGeneration,
                    skipMoreLikeThisFetch: hasRelatedItemsSnapshot
                )
            }
        } else if uiState.meta?.id != id {
            uiState = DetailsUiState(
                isLoading: true,
                error: nil,
                moreLikeThis: relatedItemsSnapshot ?? [],
                collection: collectionSnapshot,
                companies: relatedCompaniesSnapshot ?? [],
                people: relatedPeopleSnapshot ?? [],
                simklRatings: simklRatingsSnapshot
            )
        } else {
            if let relatedItemsSnapshot { uiState.moreLikeThis = relatedItemsSnapshot }
            if let collectionSnapshot { uiState.collection = collectionSnapshot }
            if let relatedCompaniesSnapshot { uiState.companies = relatedCompaniesSnapshot }
            if let relatedPeopleSnapshot { uiState.people = relatedPeopleSnapshot }
            if let simklRatingsSnapshot { uiState.simklRatings = simklRatingsSnapshot }
        }

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                // The viewer waits on it: AniList asks go ahead of Home rows and lists.
                let meta = try await AniListClient.$isInteractive.withValue(true) {
                    try await self.repository.getMetadata(id: id, type: type)
                }
                guard !Task.isCancelled,
                      self.detailsRequestGeneration == requestGeneration else { return }
                self.didLoadMetadataSuccessfully = true
                self.metadataLoadError = nil
                
                let resolvedMeta = self.seedingCachedRatings(
                    into: meta.preservingEnrichment(from: self.uiState.meta)
                )
                var primaryState = self.uiState
                primaryState.meta = resolvedMeta
                primaryState.isInWatchlist = SelectedLibraryService.isInLibrary(meta: resolvedMeta)
                primaryState.isWatched = WatchedStore.contains(meta: resolvedMeta)
                primaryState.isLoading = false
                primaryState.error = nil
                self.uiState = primaryState
                // Built now, with its Related row: the pictures MAL's relations lack (the card it
                // opened from had no row to fill yet).
                self.fillMALRelatedPictures(for: resolvedMeta, generation: requestGeneration)
                // And an anime's reviews by the full title's ids (a Cinemeta card may lack them).
                self.loadAnimeReviews(for: resolvedMeta, generation: requestGeneration)
                self.loadParentalGuide(for: resolvedMeta, generation: requestGeneration)

                // If streams were previously requested or prefetched for a non-canonical id ("tmdb:..."),
                // reload them immediately with the resolved canonical stream id.
                if let episode = self.requestedStreamEpisode {
                    let episodeStreamId = resolvedMeta.canonicalEpisodeStreamId(for: episode)
                    if self.requestedStreamId != episodeStreamId {
                        if self.chosenStreamId == self.requestedStreamId { self.chosenStreamId = episodeStreamId }
                        self.prepareStreams(
                            forId: episodeStreamId,
                            type: "series",
                            forceRefresh: true,
                            episode: episode,
                            isBackgroundPrefetch: self.requestedStreamIsBackgroundPrefetch
                        )
                    }
                } else if let requested = self.requestedStreamId {
                    let canonical = Self.streamIdAfterMetadataLoad(requested: requested, metaStreamId: resolvedMeta.streamId)
                    if canonical != requested {
                        if self.chosenStreamId == requested { self.chosenStreamId = canonical }
                        self.prepareStreams(forId: canonical, type: resolvedMeta.type, forceRefresh: true)
                    }
                }

                // Present primary metadata immediately for instant smooth transition.
                // Defer streams & heavy secondary enrichment until the screen transition
                // has completed (350ms). If the user quickly backs out, zero heavy work
                // or image decompression is performed!
                deferredLoadTask?.cancel()
                deferredLoadTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        try await self.deferredPreparationDelay()
                    } catch {
                        return
                    }
                    guard !Task.isCancelled,
                          self.detailsRequestGeneration == requestGeneration,
                          self.uiState.meta?.id == meta.id else { return }

                    self.triggerStreamPreFetch(for: meta)
                    let metaHasImdbId = NuvioMeta.canonicalImdbID(from: meta.imdbId ?? "") != nil
                        || NuvioMeta.canonicalImdbID(from: meta.id) != nil
                    let needsEnrichmentRetry = !cachedHadImdbId && metaHasImdbId
                    // An AniList card of a later season loads as the whole series, under the
                    // first season's id: enrich that title, not the card.
                    let titleChanged = cachedSeedID.map { $0 != meta.id } ?? false
                    if self.enrichmentTask == nil || needsEnrichmentRetry || titleChanged {
                        if let enrichmentStarter = self.injectedEnrichmentStarter {
                            enrichmentStarter(meta, requestGeneration)
                        } else {
                            self.loadEnrichment(
                                for: meta,
                                generation: requestGeneration,
                                skipMoreLikeThisFetch: hasRelatedItemsSnapshot
                            )
                        }
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      self.detailsRequestGeneration == requestGeneration else { return }
                self.didLoadMetadataSuccessfully = false
                self.metadataLoadError = error.localizedDescription
                if let currentMeta = self.uiState.meta {
                    self.triggerStreamPreFetch(for: currentMeta)
                } else {
                    self.uiState.isLoading = false
                    self.uiState.error = error.localizedDescription
                }
            }
        }
        metadataTask = task
        return task
    }

    func cancelAllTasks() {
        TVHomeDebugTrace.log("details.cancelAllTasks")
        restoreSeriesGraphVideoBaselineIfCurrent()
        seriesGraphRatingsByGeneration = nil
        seriesGraphVideoBaselineByGeneration = nil
        detailsRequestGeneration &+= 1
        metadataTask?.cancel()
        metadataTask = nil
        deferredLoadTask?.cancel()
        deferredLoadTask = nil
        streamObserveTask?.cancel()
        streamObserveTask = nil
        enrichmentTask?.cancel()
        enrichmentTask = nil
        relatedPicturesTask?.cancel()
        relatedPicturesTask = nil
        relatedPicturesRequest = nil
        animeReviewsRequest = nil
        parentalGuideTask?.cancel()
        parentalGuideTask = nil
        parentalGuideRequest = nil
        uiState.isLoadingEnrichment = false
        prefetchedStreamId = nil
        prefetchedEpisode = nil
        prefetchStartTime = nil
        chosenStreamId = nil
        requestedStreamId = nil
        requestedStreamEpisode = nil
        requestedStreamIsBackgroundPrefetch = false
    }

    func resolveDefaultPlayTarget(for meta: NuvioMeta) -> (streamId: String, episode: NuvioVideo?)? {
        if meta.isSeries || NuvioMeta.isSeriesType(meta.type) {
            guard let videos = meta.videos, !videos.isEmpty else {
                return nil
            }
            let continueItem: ContinueWatchingItem? = {
                if RemoteTrackingState.isProgressSourceAuthenticated {
                    return TraktProgressService.currentContinueWatchingItem(for: meta)
                }
                return ContinueWatchingStore.item(for: meta) ?? ContinueWatchingStore.item(for: meta.id)
            }()
            let watchedKeys = WatchedStore.currentSnapshot().watchedEpisodeKeys(meta: meta)
            let playTarget = TvDetailsPlayTargetBuilder.makePlayTarget(
                episodes: videos,
                continueItem: continueItem,
                watchedKeys: watchedKeys
            )
            if let episode = playTarget.episode {
                let streamId = meta.canonicalEpisodeStreamId(for: episode)
                return (streamId, episode)
            }
            return nil
        } else {
            return (meta.streamId, nil)
        }
    }

    static func isNonCanonicalStreamId(_ id: String) -> Bool {
        id.hasPrefix("tmdb:") || id.hasPrefix("simkl:") || id.hasPrefix("trakt:") || id.hasPrefix("wetrakr:")
    }

    /// The id to ask add-ons by once the title's metadata has loaded, for
    /// streams requested earlier as `requested`. An episode keeps its season
    /// and episode: only the title part is replaced by the metadata's
    /// canonical id. Asking by the series id alone returns streams for any
    /// episode of the show.
    static func streamIdAfterMetadataLoad(requested: String, metaStreamId: String) -> String {
        let position = StreamsRepository.seasonEpisode(fromVideoId: requested)
        if let season = position.season, let episode = position.episode {
            guard !isNonCanonicalStreamId(metaStreamId) else { return requested }
            let title = StreamsRepository.baseContentId(from: requested)
            return title == metaStreamId ? requested : "\(metaStreamId):\(season):\(episode)"
        }
        if isNonCanonicalStreamId(requested) || (requested != metaStreamId && !isNonCanonicalStreamId(metaStreamId)) {
            return metaStreamId
        }
        return requested
    }

    /// The viewer picked a movie or an episode to play.
    func streamSelectionStarted(for streamId: String) {
        chosenStreamId = streamId
    }

    /// Whether the streams on hand were loaded for `streamId`, by pre-fetch or
    /// by an earlier pick.
    func hasLoadedStreams(for streamId: String) -> Bool {
        requestedStreamId == streamId && !uiState.streams.isEmpty
    }

    func triggerStreamPreFetch(for meta: NuvioMeta) {
        guard requestedStreamEpisode == nil || requestedStreamIsBackgroundPrefetch else { return }
        let prefetchEnabled = (ProfileSettings.current.object(forKey: SettingsKey.backgroundStreamPreFetch) as? Bool) ?? true
        guard prefetchEnabled else { return }

        guard let (targetStreamId, targetEpisode) = resolveDefaultPlayTarget(for: meta) else {
            return
        }
        guard !Self.isNonCanonicalStreamId(targetStreamId) else { return }
        guard prefetchedStreamId != targetStreamId else { return }
        // The default episode can change after the viewer has picked one, when
        // fuller metadata or progress arrives. Their streams stay.
        guard chosenStreamId == nil || chosenStreamId == targetStreamId else { return }

        prefetchedStreamId = targetStreamId
        prefetchedEpisode = targetEpisode
        prefetchStartTime = Date()
        let contentType = (meta.isSeries || NuvioMeta.isSeriesType(meta.type)) ? "series" : meta.type
        if let targetEpisode {
            print("[PreFetch] 🚀 Started background stream pre-fetch for series \"\(meta.name)\" S\(targetEpisode.season)E\(targetEpisode.episode) (streamId: \(targetStreamId))")
        } else {
            print("[PreFetch] 🚀 Started background stream pre-fetch for \"\(meta.name)\" (streamId: \(targetStreamId))")
        }
        prepareStreams(
            forId: targetStreamId,
            type: contentType,
            episode: targetEpisode,
            isBackgroundPrefetch: true
        )
    }

    /// AniList's score first (an AniList title's own, or a Cinemeta anime's), then MDBList and the
    /// rating add-ons, which ask about an AniList title by the IMDb id it maps to.
    nonisolated static func combinedRatings(for meta: NuvioMeta) async -> [NuvioExternalRating] {
        async let aniListTask = AniListService.ratings(for: meta)
        let asked = await AniListService.ratingsMeta(for: meta)
        async let mdbTask = MdbListDetailsService.fetchRatings(forOptional: asked)
        async let addonTask = AddonRatingsService.fetchRatings(forOptional: asked)
        let (aniListRatings, mdbRatings, addonRatings) = await (aniListTask, mdbTask, addonTask)
        var seen = Set<String>()
        return (aniListRatings + mdbRatings + addonRatings).filter { seen.insert($0.source.lowercased()).inserted }
    }

    /// `combinedRatings` as its parts arrive: MDBList's and the add-ons', and an anime's AniList
    /// score, each shown when it comes instead of all waiting for the slowest. The AniList score
    /// goes ahead of Home's AniList requests, which fill AniList's limit after a start. `update`
    /// gets the ratings so far, and `complete` with the last part.
    nonisolated static func progressiveRatings(
        for meta: NuvioMeta,
        update: @escaping @Sendable (_ ratings: [NuvioExternalRating], _ complete: Bool) async -> Void
    ) async {
        await withTaskGroup(of: (Int, [NuvioExternalRating]).self) { group in
            group.addTask {
                let scores = await AniListClient.$isInteractive.withValue(true) {
                    await AniListService.ratings(for: meta)
                }
                return (0, scores)
            }
            group.addTask {
                let asked = await AniListService.ratingsMeta(for: meta)
                async let mdbTask = MdbListDetailsService.fetchRatings(forOptional: asked)
                async let addonTask = AddonRatingsService.fetchRatings(forOptional: asked)
                let (mdbRatings, addonRatings) = await (mdbTask, addonTask)
                return (1, mdbRatings + addonRatings)
            }
            var parts: [Int: [NuvioExternalRating]] = [:]
            for await (index, ratings) in group {
                parts[index] = ratings
                var seen = Set<String>()
                let merged = ((parts[0] ?? []) + (parts[1] ?? [])).filter { seen.insert($0.source.lowercased()).inserted }
                await update(merged, parts.count == 2)
            }
        }
    }

    /// The ratings row: a part so far beside what is shown (the hero's seeded ones, the title's
    /// own), the whole when the last part arrives.
    private func applyRatings(_ ratings: [NuvioExternalRating], complete: Bool, for metaId: String, generation: UInt64) {
        guard !complete else {
            applyMdbRatings(ratings, for: metaId, generation: generation)
            return
        }
        guard isCurrentRequest(metaId: metaId, generation: generation), !ratings.isEmpty,
              let currentMeta = uiState.meta else { return }
        uiState.meta = currentMeta.withExternalRatings(ratings).addingRatings(currentMeta.externalRatings ?? [])
    }

    /// Whether an AniList title is in the selected library (Trakt, Simkl, MDBList, WeTrakr), which
    /// keeps it under the IMDb/TMDB ids it maps to. nil = not known (or the local library).
    nonisolated static func aniListLibraryMembership(for meta: NuvioMeta) async -> Bool? {
        let mode = await MainActor.run { TraktSettingsStore.librarySourceMode }
        guard mode != .local else { return nil }
        let libraryMeta = await AniListService.libraryMeta(for: meta)
        switch mode {
        case .mdblist:
            return await MdbListLibraryService.isInWatchlist(libraryMeta)
        case .wetrakr:
            return await WeTrakrLibraryService.isInWatchlist(libraryMeta)
        default:
            let inLib = await MainActor.run {
                SelectedLibraryService.isInLibrary(meta: meta) || SelectedLibraryService.isInLibrary(meta: libraryMeta)
            }
            return inLib ? true : nil
        }
    }

    /// Loads More Like This, Production companies, and top Trakt comments
    /// progressively and concurrently as soon as each returns.
    private func loadEnrichment(
        for meta: NuvioMeta,
        generation: UInt64,
        skipMoreLikeThisFetch: Bool = false
    ) {
        enrichmentTask?.cancel()
        enrichmentTask = Task { [weak self] in
            guard let self else { return }
            guard self.detailsRequestGeneration == generation,
                  self.uiState.meta?.id == meta.id else { return }
            TVHomeDebugTrace.log("details.enrich.begin id=\(meta.id)")
            // AniList's and MAL's reviews of an anime, whichever source the title is from.
            self.loadAnimeReviews(for: meta, generation: generation)
            self.loadParentalGuide(for: meta, generation: generation)
            self.uiState.isLoadingEnrichment = true
            defer {
                if self.detailsRequestGeneration == generation {
                    self.uiState.isLoadingEnrichment = false
                }
            }

            // Settings → Integrations → AniList: characters and recommendations from AniList;
            // TMDB, Trakt and Simkl know no AniList ids.
            if AniListService.isAniListTitle(meta.id) {
                // The ratings as for any title: AniList's own, then MDBList and the rating
                // add-ons by the IMDb id it maps to.
                if !skipMoreLikeThisFetch {
                    // Apart from the ratings: when AniList's rate limit holds the cast back, it
                    // waits for the limit without holding the ratings back.
                    Task { @MainActor [weak self] in
                        let extras = await AniListService.extras(metaID: meta.id)
                        guard let self, self.isCurrentRequest(metaId: meta.id, generation: generation) else { return }
                        if !extras.people.isEmpty {
                            self.uiState.people = extras.people
                        }
                        if !extras.recommendations.isEmpty {
                            self.uiState.moreLikeThis = extras.recommendations
                        }
                    }
                }
                // A MyAnimeList title's Related row: the pictures MAL's relations lack.
                self.fillMALRelatedPictures(for: meta, generation: generation)
                await Self.progressiveRatings(for: meta) { [weak self] ratings, complete in
                    guard let self else { return }
                    await MainActor.run {
                        self.applyRatings(ratings, complete: complete, for: meta.id, generation: generation)
                    }
                }
                // In the selected library under the IMDb/TMDB ids it maps to.
                if let member = await Self.aniListLibraryMembership(for: meta) {
                    self.applyMdbListWatchlistMembership(member, for: meta.id, generation: generation)
                }
                return
            }

            let isSeries = meta.isSeries || NuvioMeta.isSeriesType(meta.type)
            let preferredSource = TraktSettingsStore.moreLikeThisSource
            let isTraktAuth = TraktAuthStore.isAuthenticated
            let isSimklConfigured = SimklDetailsService.isConfigured
            let isMdbListMode = TraktSettingsStore.librarySourceMode == .mdblist && MdbListRuntimeSession.isAuthenticated()
            let isWeTrakrMode = TraktSettingsStore.librarySourceMode == .wetrakr && WeTrakrRuntimeSession.isAuthenticated()

            await withTaskGroup(of: Void.self) { group in
                // 1. TMDB Credits (Cast & Crew) - fast ~100ms
                group.addTask {
                    let credits = await TmdbDetailsService.fetchCredits(for: meta)
                    await MainActor.run { [weak self] in
                        self?.applyCredits(credits, for: meta.id, generation: generation)
                    }
                }

                // 2. TMDB Companies & Networks - fast ~100ms
                group.addTask {
                    let companies = await TmdbDetailsService.fetchCompanies(for: meta)
                    await MainActor.run { [weak self] in
                        self?.applyCompanies(companies, for: meta.id, generation: generation)
                    }
                }

                // 2b. TMDB Movie Collection (Chronological release order)
                if !isSeries && TmdbDetailsService.useCollections {
                    group.addTask {
                        let collection = await TmdbDetailsService.fetchCollection(for: meta)
                        await MainActor.run { [weak self] in
                            self?.applyCollection(collection, for: meta.id, generation: generation)
                        }
                    }
                }

                // 3. TMDB Episodes (TV series)
                if isSeries {
                    group.addTask {
                        let episodes = await TmdbDetailsService.fetchEpisodes(for: meta)
                        await MainActor.run { [weak self] in
                            self?.applyTmdbEpisodes(episodes, for: meta.id, generation: generation)
                        }
                    }

                    // 3c. SeriesGraph Episode Ratings (TV series)
                    group.addTask {
                        let seriesRatings = await SeriesGraphRatingsService.shared.fetchRatings(for: meta)
                        await MainActor.run { [weak self] in
                            self?.applySeriesGraphRatings(seriesRatings, for: meta.id, generation: generation)
                        }
                    }
                }

                // 3b. TMDB Certification (Content Rating)
                if meta.certification == nil || meta.certification?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                    group.addTask {
                        let cert = await TmdbDetailsService.fetchCertification(for: meta)
                        await MainActor.run { [weak self] in
                            self?.applyCertification(cert, for: meta.id, generation: generation)
                        }
                    }
                }

                // 4. External Ratings (MDBList & Add-ons, and an anime's AniList score)
                group.addTask { [weak self] in
                    await Self.progressiveRatings(for: meta) { [weak self] ratings, complete in
                        guard let self else { return }
                        await MainActor.run {
                            self.applyRatings(ratings, complete: complete, for: meta.id, generation: generation)
                        }
                    }
                }

                // 5. MDBList Watchlist
                if isMdbListMode {
                    group.addTask {
                        if let isInWatchlist = await MdbListLibraryService.isInWatchlist(meta) {
                            await MainActor.run { [weak self] in
                                self?.applyMdbListWatchlistMembership(isInWatchlist, for: meta.id, generation: generation)
                            }
                        }
                    }
                }

                // 5b. WeTrakr Watchlist
                if isWeTrakrMode {
                    group.addTask {
                        if let isInWatchlist = await WeTrakrLibraryService.isInWatchlist(meta) {
                            await MainActor.run { [weak self] in
                                self?.applyMdbListWatchlistMembership(isInWatchlist, for: meta.id, generation: generation)
                            }
                        }
                    }
                }

                // 6. Simkl Details & Ratings
                if isSimklConfigured && (!skipMoreLikeThisFetch || self.uiState.simklRatings == nil) {
                    group.addTask {
                        let simkl = await SimklDetailsService.fetchDetails(for: meta)
                        await MainActor.run { [weak self] in
                            self?.applySimklRatings(simkl?.ratings, for: meta.id, generation: generation)
                        }
                    }
                }

                // 7. Trakt Comments
                group.addTask {
                    let comments = await TraktDetailsService.fetchTopComments(for: meta)
                    await MainActor.run { [weak self] in
                        self?.applyComments(comments, for: meta.id, generation: generation)
                    }
                }

                // 8. More Like This. A valid navigation snapshot already has
                // the exact ordered row the user selected from, so reload only
                // the other enrichment while restoring this title.
                if !skipMoreLikeThisFetch {
                    group.addTask {
                        let moreLikeThis = await Self.fetchAndHydrateMoreLikeThis(
                            for: meta,
                            preferredSource: preferredSource,
                            isTraktAuth: isTraktAuth,
                            isSimklConfigured: isSimklConfigured
                        )
                        await MainActor.run { [weak self] in
                            self?.applyMoreLikeThis(moreLikeThis, for: meta.id, generation: generation)
                        }
                    }
                }
            }
        }
    }

    /// A MyAnimeList title's Related row: the pictures MAL's relations lack, drawn as they come
    /// in, apart from the cast. Asked once the row is known (the built title, not the card it was
    /// opened from), and again only for more of the title's entries (its seasons).
    private func fillMALRelatedPictures(for meta: NuvioMeta, generation: UInt64) {
        guard AnimeSource.isMALTitle(meta.id), !MALSource.missingPictures(metaID: meta.id).isEmpty else { return }
        let entryIDs = MALSource.entryIDs(of: meta)
        let request = meta.id.lowercased() + "|" + entryIDs.map(String.init).joined(separator: ",")
        if relatedPicturesTask != nil, relatedPicturesRequest == request { return }
        relatedPicturesTask?.cancel()
        relatedPicturesRequest = request
        relatedPicturesTask = Task { @MainActor [weak self] in
            await MALSource.fillRelatedPictures(metaID: meta.id, entryIDs: entryIDs) { [weak self] in
                guard let self, self.isCurrentRequest(metaId: meta.id, generation: generation) else { return }
                // A real change of the state: the row reads the pictures as it is drawn.
                self.uiState.relatedPicturesRevision &+= 1
            }
            guard let self, self.relatedPicturesRequest == request else { return }
            self.relatedPicturesTask = nil
        }
    }

    /// AniList's and MAL's reviews of an anime (AniList Reviews, MAL Reviews), apart from the
    /// rest: an AniList, MAL or Kitsu title, or a Cinemeta anime the offline tables map. Asked with
    /// the card the details opened from and again with the full title (its IMDb and TMDB ids), once
    /// each per load; a try that found nothing doesn't keep the next one out. Kept while the
    /// details stay on this load.
    private func loadAnimeReviews(for meta: NuvioMeta, generation: UInt64) {
        let wantsAniList = AnimeReviews.showsAniList
        let wantsMAL = AnimeReviews.showsMAL
        guard wantsAniList || wantsMAL else { return }
        let request = [
            String(generation), meta.id.lowercased(), meta.imdbId ?? "", meta.tmdbId.map(String.init) ?? "",
            String(wantsAniList), String(wantsMAL),
        ].joined(separator: "|")
        guard animeReviewsRequest != request else { return }
        animeReviewsRequest = request
        Task { @MainActor [weak self] in
            let found = await AnimeReviews.reviews(for: meta)
            if !found.aniList.isEmpty, AnimeFind.aniListIcon == nil {
                await AnimeFind.loadAniListIcon()
            }
            guard let self, self.detailsRequestGeneration == generation else { return }
            guard !found.aniList.isEmpty || !found.mal.isEmpty else {
                if self.animeReviewsRequest == request { self.animeReviewsRequest = nil }
                return
            }
            if !found.aniList.isEmpty { self.uiState.aniListReviews = found.aniList }
            if !found.mal.isEmpty { self.uiState.malReviews = found.mal }
        }
    }

    /// Reconciles parental guide state when the Details Page setting toggles while Details is open.
    func refreshParentalGuideVisibility() {
        guard isParentalGuideEnabled() else {
            parentalGuideTask?.cancel()
            parentalGuideTask = nil
            parentalGuideRequest = nil
            if !uiState.parentalGuide.isEmpty {
                uiState.parentalGuide = []
            }
            return
        }
        guard let meta = uiState.meta else { return }
        loadParentalGuide(for: meta, generation: detailsRequestGeneration)
    }

    private func loadParentalGuide(for meta: NuvioMeta, generation: UInt64) {
        guard isParentalGuideEnabled() else { return }
        let request = [
            String(generation),
            meta.id.lowercased(),
            meta.imdbId ?? "",
            meta.tmdbId.map(String.init) ?? "",
        ].joined(separator: "|")
        guard parentalGuideRequest != request else { return }
        parentalGuideTask?.cancel()
        parentalGuideRequest = request
        let loader = parentalGuideLoader
        parentalGuideTask = Task { @MainActor [weak self] in
            let warnings = await loader(meta)
            guard let self, self.isCurrentRequest(metaId: meta.id, generation: generation) else { return }
            guard self.parentalGuideRequest == request else { return }
            self.parentalGuideTask = nil
            guard self.isParentalGuideEnabled() else {
                self.uiState.parentalGuide = []
                return
            }
            if !warnings.isEmpty {
                self.uiState.parentalGuide = warnings
            }
        }
    }

    private func isCurrentRequest(metaId: String, generation: UInt64) -> Bool {
        !Task.isCancelled && detailsRequestGeneration == generation && uiState.meta?.id == metaId
    }



    private func applyCredits(_ credits: TmdbCreditMetadata?, for metaId: String, generation: UInt64) {
        guard isCurrentRequest(metaId: metaId, generation: generation) else { return }
        if let credits, !credits.isEmpty {
            if let currentMeta = uiState.meta {
                uiState.meta = credits.applying(to: currentMeta)
            }
            uiState.people = credits.people
        }
    }

    private func applyCompanies(_ companies: [MetaCompany], for metaId: String, generation: UInt64) {
        guard isCurrentRequest(metaId: metaId, generation: generation) else { return }
        if !companies.isEmpty {
            uiState.companies = companies
        }
    }

    private func applyCollection(_ collection: TmdbMovieCollection?, for metaId: String, generation: UInt64) {
        guard isCurrentRequest(metaId: metaId, generation: generation) else { return }
        uiState.collection = collection
    }

    private func applyComments(_ comments: [TraktCommentReview], for metaId: String, generation: UInt64) {
        guard isCurrentRequest(metaId: metaId, generation: generation) else { return }
        if !comments.isEmpty {
            uiState.comments = comments
        }
    }

    private func applySimklRatings(_ ratings: SimklTitleRatings?, for metaId: String, generation: UInt64) {
        guard isCurrentRequest(metaId: metaId, generation: generation) else { return }
        if let ratings {
            uiState.simklRatings = ratings
        }
    }

    private func applyMdbRatings(_ ratings: [NuvioExternalRating], for metaId: String, generation: UInt64) {
        guard isCurrentRequest(metaId: metaId, generation: generation) else { return }
        if !ratings.isEmpty, let currentMeta = uiState.meta {
            uiState.meta = currentMeta.withExternalRatings(ratings)
            // The Home hero shows the same row; reuse this answer there.
            AddonRatingsService.storeHomeHeroRatings(ratings, for: currentMeta)
        }
    }

    /// Ratings the Home hero already fetched for this title, so the Details
    /// ratings row is there on the first frame instead of popping in.
    /// An AniList title, which carries its own AniList score, gets the hero's others too.
    private func seedingCachedRatings(into meta: NuvioMeta) -> NuvioMeta {
        guard let cached = AddonRatingsService.cachedHomeHeroRatings(for: meta),
              !cached.isEmpty else { return meta }
        return meta.addingRatings(cached)
    }

    private func applyCertification(_ certification: String?, for metaId: String, generation: UInt64) {
        guard isCurrentRequest(metaId: metaId, generation: generation) else { return }
        guard let cert = certification?.trimmingCharacters(in: .whitespacesAndNewlines), !cert.isEmpty else { return }
        guard let currentMeta = uiState.meta else { return }
        if currentMeta.certification == nil || currentMeta.certification?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            uiState.meta = currentMeta.withCertification(cert)
        }
    }

    private func applyMdbListUserRating(_ rating: Int?, for metaId: String, generation: UInt64) {
        guard isCurrentRequest(metaId: metaId, generation: generation) else { return }
        uiState.mdbListUserRating = rating
    }

    private func applyMdbListWatchlistMembership(
        _ membership: Bool,
        for metaId: String,
        generation: UInt64
    ) {
        guard isCurrentRequest(metaId: metaId, generation: generation) else { return }
        uiState.isInWatchlist = membership
    }

    private func applyTmdbEpisodes(_ episodes: [NuvioVideo]?, for metaId: String, generation: UInt64) {
        guard isCurrentRequest(metaId: metaId, generation: generation) else { return }
        if let episodes, !episodes.isEmpty, let currentMeta = uiState.meta {
            let baselineVideos = seriesGraphVideoBaselineByGeneration.flatMap {
                $0.generation == generation && $0.metaId == metaId ? $0.videos : nil
            } ?? currentMeta.videos
            let mergedVideos = Self.mergeEpisodes(
                existing: baselineVideos,
                fromTmdb: episodes,
                parentId: currentMeta.id
            )
            if let mergedVideos {
                seriesGraphVideoBaselineByGeneration = (generation: generation, metaId: metaId, videos: mergedVideos)
            }
            let updatedMeta = currentMeta.withVideos(mergedVideos)
            uiState.meta = updatedMeta

            if let cached = seriesGraphRatingsByGeneration,
               cached.generation == generation,
               !cached.ratings.isEmpty {
                applySeriesGraphRatings(cached.ratings, for: metaId, generation: generation)
            }

            if let tmdbId = currentMeta.tmdbId {
                for ep in episodes {
                    if let r = ep.rating, let val = Double(r), val > 0 {
                        let epSeason = ep.season
                        let epNum = ep.episode
                        Task {
                            await TmdbEpisodeRatingsStore.shared.setRating(
                                tmdbId: tmdbId,
                                season: epSeason,
                                episode: epNum,
                                voteAverage: val
                            )
                        }
                    }
                }
            }

            if (updatedMeta.isSeries || NuvioMeta.isSeriesType(updatedMeta.type)) && prefetchedStreamId == nil {
                triggerStreamPreFetch(for: updatedMeta)
            }
        }
    }

    private func applySeriesGraphRatings(
        _ ratings: [String: SeriesGraphEpisodeRating],
        for metaId: String,
        generation: UInt64
    ) {
        guard isCurrentRequest(metaId: metaId, generation: generation) else { return }
        guard !ratings.isEmpty else { return }
        seriesGraphRatingsByGeneration = (generation: generation, ratings: ratings)
        guard let currentMeta = uiState.meta else { return }
        let videos: [NuvioVideo]
        if let baseline = seriesGraphVideoBaselineByGeneration,
           baseline.generation == generation,
           baseline.metaId == metaId {
            videos = baseline.videos
        } else if let currentVideos = currentMeta.videos, !currentVideos.isEmpty {
            videos = currentVideos
            seriesGraphVideoBaselineByGeneration = (generation: generation, metaId: metaId, videos: currentVideos)
        } else {
            return
        }
        guard !videos.isEmpty else { return }

        let alignedRatings = SeriesGraphEpisodeRatingsAlignment.align(videos: videos, ratings: ratings)
        let updatedVideos = videos.map { video -> NuvioVideo in
            let key = "\(video.season):\(video.episode)"
            guard let epRating = alignedRatings[key] else { return video }
            let formatted = String(format: "%.1f", epRating.rating)
            return NuvioVideo(
                id: video.id,
                title: video.title,
                season: video.season,
                episode: video.episode,
                thumbnail: video.thumbnail,
                overview: video.overview,
                released: video.released,
                rating: formatted
            )
        }

        if currentMeta.videos != updatedVideos {
            uiState.meta = currentMeta.withVideos(updatedVideos)
        }
    }

    private func restoreSeriesGraphVideoBaselineIfCurrent() {
        guard let baseline = seriesGraphVideoBaselineByGeneration,
              baseline.generation == detailsRequestGeneration,
              baseline.metaId == uiState.meta?.id,
              let currentMeta = uiState.meta else { return }
        if currentMeta.videos != baseline.videos {
            uiState.meta = currentMeta.withVideos(baseline.videos)
        }
    }

    private func applyMoreLikeThis(_ items: [RelatedTitle], for metaId: String, generation: UInt64) {
        guard isCurrentRequest(metaId: metaId, generation: generation) else { return }
        for item in items {
            repository.cacheCatalogMetadata(item.asMeta)
            CinemetaCatalogRepository.cacheCatalogMetadata(item.asMeta)
        }
        uiState.moreLikeThis = items
    }

    /// The row as this page would show it, for the phone remote, which offers it beside a playing video.
    static func moreLikeThis(for meta: NuvioMeta) async -> [RelatedTitle] {
        if AniListService.isAniListTitle(meta.id) { return await AniListService.extras(metaID: meta.id).recommendations }
        return await fetchAndHydrateMoreLikeThis(
            for: meta,
            preferredSource: TraktSettingsStore.moreLikeThisSource,
            isTraktAuth: TraktAuthStore.isAuthenticated,
            isSimklConfigured: SimklDetailsService.isConfigured
        )
    }

    private static func fetchAndHydrateMoreLikeThis(
        for meta: NuvioMeta,
        preferredSource: TraktMoreLikeThisSource,
        isTraktAuth: Bool,
        isSimklConfigured: Bool
    ) async -> [RelatedTitle] {
        async let tmdbTask = TmdbDetailsService.fetchMoreLikeThis(for: meta)
        async let traktTask: [RelatedTitle] = (preferredSource == .trakt || isTraktAuth)
            ? TraktDetailsService.fetchRelated(for: meta)
            : []
        async let simklTask: SimklTitleDetails? = (preferredSource == .simkl || isSimklConfigured)
            ? SimklDetailsService.fetchDetails(for: meta)
            : nil

        let tmdbRelated = await tmdbTask
        let traktRelated = await traktTask
        let simklRelated = (await simklTask)?.related ?? []

        let preferred: [RelatedTitle]
        switch preferredSource {
        case .trakt: preferred = traktRelated
        case .tmdb: preferred = tmdbRelated
        case .simkl: preferred = simklRelated
        }
        let resolved = [preferred, tmdbRelated, traktRelated, simklRelated].first { !$0.isEmpty } ?? []

        guard !resolved.isEmpty else { return [] }

        return await hydrateRelatedArtwork(in: resolved)
    }

    private static func hydrateRelatedArtwork(in items: [RelatedTitle]) async -> [RelatedTitle] {
        var hydrated = items
        await withTaskGroup(of: (Int, RelatedTitle).self) { group in
            for (index, item) in items.enumerated() {
                guard item.posterURL?.isEmpty != false else { continue }
                group.addTask {
                    let repository = CinemetaCatalogRepository()
                    guard let meta = try? await repository.getMetadata(id: item.id, type: item.type) else {
                        return (index, item)
                    }
                    return (
                        index,
                        RelatedTitle(
                            id: meta.id,
                            type: meta.type,
                            name: meta.name.isEmpty ? item.name : meta.name,
                            posterURL: meta.posterUrl ?? meta.backgroundUrl,
                            year: meta.releaseInfo ?? meta.year.map(String.init) ?? item.year,
                            rating: meta.rating ?? item.rating,
                            overview: meta.description ?? item.overview
                        )
                    )
                }
            }

            for await (index, item) in group {
                guard hydrated.indices.contains(index) else { continue }
                hydrated[index] = item
            }
        }
        return hydrated
    }

    /// Load the playable streams for a given title/episode id.
    ///
    /// Production uses `StreamsRepository.shared` so:
    /// - every compatible add-on appears immediately as a loading group
    /// - results update per add-on as they arrive
    /// - returning from playback reuses the same request key without re-fetching
    /// - cancelling observation (leaving Details / opening player) does **not**
    ///   cancel the shared search
    ///
    /// `forceRefresh` restarts discovery for the same key (explicit refresh);
    /// `ignoresStoredAnswers` also asks add-ons whose last answer could be reused.
    func prepareStreams(
        forId streamId: String,
        type: String,
        forceRefresh: Bool = false,
        ignoresStoredAnswers: Bool = false,
        episode: NuvioVideo? = nil,
        isBackgroundPrefetch: Bool = false
    ) {
        streamObserveTask?.cancel()

        let targetId: String = {
            if let episode {
                if let currentMeta = uiState.meta, currentMeta.matches(id: streamId) {
                    return currentMeta.canonicalEpisodeStreamId(for: episode)
                }
                return streamId
            }

            if !Self.isNonCanonicalStreamId(streamId) { return streamId }
            if let currentMeta = uiState.meta, currentMeta.matches(id: streamId), !Self.isNonCanonicalStreamId(currentMeta.streamId) {
                return currentMeta.streamId
            }
            if let cachedStreamId = repository.cachedMetadata(for: streamId)?.streamId, !Self.isNonCanonicalStreamId(cachedStreamId) {
                return cachedStreamId
            }
            if streamId.hasPrefix("tmdb:"),
               let tmdbNum = Int(streamId.dropFirst(5)),
               let cachedImdb = CinemetaCatalogRepository.cachedImdb(forTmdbId: tmdbNum, type: type) {
                return cachedImdb
            }
            return streamId
        }()
        requestedStreamId = targetId
        requestedStreamEpisode = episode
        requestedStreamIsBackgroundPrefetch = isBackgroundPrefetch

        if streamDiscoveryMode == .shared {
            prepareSharedStreams(
                forId: targetId, type: type, forceRefresh: forceRefresh,
                ignoresStoredAnswers: ignoresStoredAnswers, episode: episode)
        } else {
            prepareRepositoryStreams(forId: targetId, type: type)
        }
    }

    private func prepareSharedStreams(
        forId streamId: String, type: String, forceRefresh: Bool,
        ignoresStoredAnswers: Bool, episode: NuvioVideo?
    ) {
        let se: (season: Int?, episode: Int?) = episode.map { ($0.season, $0.episode) }
            ?? StreamsRepository.seasonEpisode(fromVideoId: streamId)
        let key = StreamsRepository.requestKey(
            type: type,
            videoId: streamId,
            season: se.season,
            episode: se.episode
        )
        observedRequestKey = key
        lastAppliedStreamsRequestKey = nil
        lastAppliedStreamsRevision = nil

        StreamsRepository.shared.load(
            type: type,
            videoId: streamId,
            season: se.season,
            episode: se.episode,
            forceRefresh: forceRefresh,
            ignoresStoredAnswers: ignoresStoredAnswers,
            titleHint: uiState.meta?.name,
            yearHint: uiState.meta?.year,
            tmdbIDHint: uiState.meta?.tmdbId
        )

        // Seed UI from cache immediately (return-from-playback reuse).
        let cached = StreamsRepository.shared.state
        if !forceRefresh, cached.requestKey == key {
            applyDiscoveryState(cached, expectedKey: key)
        } else {
            var nextState = uiState
            nextState.streamGroups = []
            nextState.streams = []
            nextState.streamsRevision &+= 1
            nextState.isLoadingStreams = true
            nextState.streamsEmptyReason = nil
            uiState = nextState
        }

        streamObserveTask = Task { [weak self] in
            guard let self else { return }
            // Poll shared state; Combine is heavier and this keeps observation
            // cancel independent of the discovery job.
            while !Task.isCancelled {
                let snapshot = StreamsRepository.shared.state
                if snapshot.requestKey == key || (snapshot.requestKey == nil && snapshot.groups.isEmpty) {
                    self.applyDiscoveryState(snapshot, expectedKey: key)
                }
                if snapshot.requestKey == key, snapshot.hasResolvedTargets, !snapshot.isAnyLoading {
                    break
                }
                // Another key replaced ours after we finished applying cache —
                // stop observing but leave shared job alone.
                if let active = snapshot.requestKey, active != key, snapshot.hasResolvedTargets {
                    break
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    /// A download came or went after the add-ons had answered.
    func showChangedDownloads() {
        let state = StreamsRepository.shared.state
        guard let observedRequestKey, state.requestKey == observedRequestKey else { return }
        applyDiscoveryState(state, expectedKey: observedRequestKey)
    }

    private func applyDiscoveryState(_ snapshot: StreamsDiscoveryState, expectedKey: String) {
        guard observedRequestKey == expectedKey else { return }
        // Accept cached/completed state for our key, or empty transitional state.
        if let key = snapshot.requestKey, key != expectedKey { return }
        guard snapshot.requestKey != lastAppliedStreamsRequestKey
                || snapshot.revision != lastAppliedStreamsRevision else { return }

        lastAppliedStreamsRequestKey = snapshot.requestKey
        lastAppliedStreamsRevision = snapshot.revision

        // Publish one coherent state change per repository revision. Mutating
        // five members of the @Published struct separately caused five complete
        // details-tree invalidations on every 80 ms observer poll.
        var nextState = uiState
        nextState.streamGroups = snapshot.groups
        nextState.streams = snapshot.allStreams
        nextState.streamsRevision = snapshot.revision
        nextState.isLoadingStreams = snapshot.isAnyLoading || !snapshot.hasResolvedTargets
        nextState.streamsEmptyReason = snapshot.emptyStateReason
        uiState = nextState
    }

    private func prepareRepositoryStreams(forId streamId: String, type: String) {
        uiState.streams = []
        uiState.streamGroups = []
        uiState.streamsRevision &+= 1
        uiState.streamsEmptyReason = nil
        uiState.isLoadingStreams = true
        streamObserveTask = Task {
            for await streams in repository.streamsProgressively(id: streamId, type: type) {
                if Task.isCancelled { return }
                uiState.streams = streams
                uiState.streamGroups = [
                    AddonStreamGroup(
                        addonId: "mock",
                        displayName: streams.first?.addonName ?? "Streams",
                        streams: streams,
                        isLoading: false
                    )
                ]
                uiState.streamsRevision &+= 1
            }
            if !Task.isCancelled {
                uiState.isLoadingStreams = false
                if uiState.streams.isEmpty {
                    uiState.streamsEmptyReason = .noStreamsFound
                }
            }
        }
    }

    /// Refreshes local watchlist and watched state without reloading metadata,
    /// stream groups, or enrichment from the network.
    func refreshWatchlistAndWatchedStatus() {
        guard let meta = uiState.meta else { return }
        var updatedState = uiState
        updatedState.isInWatchlist = SelectedLibraryService.isInLibrary(meta: meta)
        updatedState.isWatched = WatchedStore.contains(meta: meta)
        uiState = updatedState
    }

    func toggleWatchlist() {
        guard let meta = uiState.meta else { return }
        if TraktSettingsStore.librarySourceMode == .local {
            watchlistMutationGeneration &+= 1
            uiState.isInWatchlist = LibraryStore.toggle(meta: meta)
            TrackingAddonService.sendLibraryMembership(uiState.isInWatchlist, meta: meta)
            return
        }

        // Capture the selected account before waiting; a later login must never
        // inherit this intent. Token refresh keeps the same account binding.
        guard let context = watchlistContext() else { return }

        // Keep Details responsive, then let LibraryViewModel refresh the
        // Trakt-backed list from the notification posted after the mutation.
        let desiredMembership = !uiState.isInWatchlist
        watchlistMutationGeneration &+= 1
        let mutationGeneration = watchlistMutationGeneration
        let requestGeneration = detailsRequestGeneration
        uiState.isInWatchlist = desiredMembership
        // Runs after earlier changes to this title; tracking add-ons hear of it
        // only once the library service confirms it.
        let mutation = remoteWatchlistMutation
        let owner = TrackingAddonLibraryChanges.Owner(
            profileID: ProfileSettings.activeProfileID,
            isCurrent: { context.isCurrent }
        )
        watchlistMutationTask = TrackingAddonLibraryChanges.perform(
            desiredMembership,
            meta: meta,
            owner: owner,
            mutation: { await mutation(meta, desiredMembership, context) },
            completion: { [weak self] succeeded in
                guard let self, !Task.isCancelled, context.isCurrent,
                      self.watchlistMutationGeneration == mutationGeneration,
                      self.detailsRequestGeneration == requestGeneration,
                      self.uiState.meta?.id == meta.id,
                      self.uiState.meta?.type == meta.type else { return }
                if !succeeded, self.uiState.isInWatchlist == desiredMembership {
                    self.uiState.isInWatchlist = !desiredMembership
                }
            }
        )
    }

    func toggleWatched(libraryContext: LibraryWatchedContext? = nil) {
        guard let meta = uiState.meta else { return }
        if let libraryContext {
            guard libraryContext.isCurrent else { return }
            let desiredState = !WatchedStore.isWatchedForLibrary(
                meta: meta,
                source: libraryContext.source,
                profileId: libraryContext.profileId
            )
            _ = libraryContext.setWatched(meta, isWatched: desiredState)
            uiState.isWatched = WatchedStore.isWatchedForLibrary(
                meta: meta,
                source: libraryContext.source,
                profileId: libraryContext.profileId
            )
        } else {
            uiState.isWatched = WatchedStore.toggle(meta: meta)
        }
        TrackingAddonService.sendWatched(uiState.isWatched, meta: meta)
    }

    func setMdbListUserRating(_ rating: Int?) {
        uiState.mdbListUserRating = rating
    }

    func applyMdbRatingsForTesting(_ ratings: [NuvioExternalRating], for metaId: String) {
        applyMdbRatings(ratings, for: metaId, generation: detailsRequestGeneration)
    }

    func applySeriesGraphRatingsForTesting(_ ratings: [String: SeriesGraphEpisodeRating], to meta: NuvioMeta) {
        detailsRequestGeneration &+= 1
        seriesGraphRatingsByGeneration = nil
        seriesGraphVideoBaselineByGeneration = nil
        uiState.meta = meta
        prefetchedStreamId = meta.streamId
        applySeriesGraphRatings(ratings, for: meta.id, generation: detailsRequestGeneration)
    }

    func applyTmdbEpisodesForTesting(_ episodes: [NuvioVideo]?) {
        guard let meta = uiState.meta else { return }
        applyTmdbEpisodes(episodes, for: meta.id, generation: detailsRequestGeneration)
    }

    static func mergeEpisodes(
        existing: [NuvioVideo]?,
        fromTmdb tmdbVideos: [NuvioVideo]?,
        parentId: String
    ) -> [NuvioVideo]? {
        guard let tmdbVideos, !tmdbVideos.isEmpty else { return existing }

        // TMDB ratings are cached separately in TmdbEpisodeRatingsStore under the
        // "tmdb" source; leaving them in NuvioVideo.rating causes consumers that
        // treat video.rating as IMDb to display TMDB scores under the IMDb logo.
        func withoutRating(_ video: NuvioVideo) -> NuvioVideo {
            NuvioVideo(
                id: video.id,
                title: video.title,
                season: video.season,
                episode: video.episode,
                thumbnail: video.thumbnail,
                overview: video.overview,
                released: video.released,
                rating: nil
            )
        }

        guard let existing, !existing.isEmpty else { return tmdbVideos.map(withoutRating) }

        struct SeasonEpKey: Hashable {
            let season: Int
            let episode: Int
        }

        var bySeasonEp: [SeasonEpKey: NuvioVideo] = [:]
        bySeasonEp.reserveCapacity(existing.count)
        for video in existing {
            bySeasonEp[SeasonEpKey(season: video.season, episode: video.episode)] = video
        }

        var result: [NuvioVideo] = []
        result.reserveCapacity(max(existing.count, tmdbVideos.count))
        for tmdb in tmdbVideos {
            let key = SeasonEpKey(season: tmdb.season, episode: tmdb.episode)
            if let ex = bySeasonEp.removeValue(forKey: key) {
                let tmdbTitle = nonEmpty(tmdb.title)
                let titleToUse: String
                if let tmdbTitle, !tmdbTitle.hasPrefix("Episode ") {
                    titleToUse = tmdbTitle
                } else if !ex.title.isEmpty && !ex.title.hasPrefix("Episode ") {
                    titleToUse = ex.title
                } else {
                    titleToUse = tmdbTitle ?? ex.title
                }

                let overviewToUse = nonEmpty(tmdb.overview) ?? nonEmpty(ex.overview)

                result.append(NuvioVideo(
                    id: ex.id,
                    title: titleToUse,
                    season: ex.season,
                    episode: ex.episode,
                    thumbnail: tmdb.thumbnail ?? ex.thumbnail,
                    overview: overviewToUse,
                    released: tmdb.released ?? ex.released,
                    rating: nonEmpty(ex.rating)
                ))
            } else {
                result.append(withoutRating(tmdb))
            }
        }

        for remaining in bySeasonEp.values {
            result.append(remaining)
        }

        return result.sorted {
            (seasonSortKey($0.season), $0.episode) < (seasonSortKey($1.season), $1.episode)
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func seasonSortKey(_ season: Int) -> Int {
        season == 0 ? Int.max : season
    }
}
