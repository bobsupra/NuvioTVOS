//
//  DetailsScreen.swift
//  NuvioTV
//
//  Content details screen with adaptive layouts for iOS/iPad/tvOS
//

import Foundation
import SwiftUI
import UIKit
import Combine
import ImageIO
import CoreImage
import AVFoundation
import AVKit

struct DetailsScreen: View {
    let id: String
    let type: String
    let libraryWatchedContext: LibraryWatchedContext?
    let initialPlaybackRequestID: UInt?
    /// The requested playback starts the best source even when the viewer chooses sources by hand.
    let initialPlaybackPicksSource: Bool
    let onInitialPlaybackRequestConsumed: ((UInt) -> Void)?
    /// (streamURL, httpHeaders, meta, episodeSubtitleLine, streamSubtitles, currentEpisode, orderedEpisodes, actionSession).
    /// The last two carry series context for the player's next-episode auto-play;
    /// (streamURL, httpHeaders, meta, episodeSubtitleLine, streamSubtitles, currentEpisode, orderedEpisodes, player, cacheFileIdentity, filename, videoSize, videoHash, resumeFrom).
    /// The episode fields carry series context for the player's next-episode auto-play;
    /// both are empty/nil for movies and trailers.
    let onPlayClick: (
        _ streamUrl: String,
        _ httpHeaders: [String: String],
        _ meta: NuvioMeta,
        _ subtitle: String,
        _ externalSubtitles: [NuvioSubtitle],
        _ currentEpisode: NuvioVideo?,
        _ episodes: [NuvioVideo],
        _ player: ExternalPlayer?,
        _ cacheFileIdentity: PlaybackCacheFileIdentity?,
        _ filename: String?,
        _ videoSize: Int64?,
        _ videoHash: String?,
        _ resumeFrom: Double?,
        _ startupBenchmarkToken: UUID?,
        _ sourceID: String?,
        _ isActionPlaybackSession: Bool
    ) -> Void
    let onBack: () -> Void
    /// Host a room for the current title or a specific series episode.
    var onCreateWatchParty: ((NuvioMeta, NuvioVideo?) -> Void)? = nil
    /// Open another title (More Like This / collection / production catalog).
    var onOpenTitle: ((String, String, DetailsFocusTarget?, [RelatedTitle]?, [TmdbPersonMetadata], [MetaCompany], SimklTitleRatings?, TmdbMovieCollection?) -> Void)? = nil
    /// Open a production company / network catalog.
    var onOpenProduction: ((MetaCompany, DetailsFocusTarget?, [RelatedTitle]?, [TmdbPersonMetadata], [MetaCompany], SimklTitleRatings?) -> Void)? = nil
    /// Open the movies and series associated with a TMDB person.
    var onOpenPerson: ((TmdbPersonMetadata, DetailsFocusTarget?, [RelatedTitle]?, [TmdbPersonMetadata], [MetaCompany], SimklTitleRatings?, Bool) -> Void)? = nil
    /// Only its list of streams, for the phone, while a video plays over it.
    var isBehindVideo = false
    var onReplacesVideo: (() -> Void)?
    let initiallyPresentStreamPicker: Bool
    let initialStreamPickerEpisode: NuvioVideo?
    let initialStreamPickerResumePosition: Double?
    let initialStreamPickerForceRefresh: Bool
    /// Episode to select in the episode list on open (from the calendar).
    let initialFocusEpisode: DetailsEpisodeFocus?
    let initialRelatedItemsSnapshot: DetailsRelatedItemsSnapshot?
    let initialFocusTarget: DetailsFocusTarget?
    let onFocusRequestFinished: ((DetailsFocusTarget) -> Void)?
    let onInitialStreamPickerPresented: (() -> Void)?
    var onWatchPartyMovieReady: ((NuvioMeta) -> Void)? = nil
    var creatingWatchPartyRoom = false
    var onWatchPartyMediaSelected: ((NuvioMeta, NuvioVideo?) -> Void)? = nil

    @StateObject private var viewModel: DetailsViewModel
    @State private var isStreamPickerPresented = false
    @State private var pendingStreamPickerResumePosition: Double? = nil
    @State private var isSmartPlaybackPending = false
    /// When the add-ons began answering for the stream being auto-selected,
    /// and the timer of Settings → Stream Selection → Stream Selection Timeout.
    @State private var streamSelectionWaitStart: Date?
    @State private var streamSelectionTimeoutTask: Task<Void, Never>?
    @State private var isPreparingPlayback = false
    @State private var isPreparingInitialPlayback = false
    @State private var startupBenchmarkToken: UUID?
    @State private var pendingInitialPlaybackRequestID: UInt?
    @State private var readyInitialPlaybackRequestID: UInt?
    @State private var picksNextSource = false
    @State private var initialPlaybackPreparationTask: Task<Void, Never>?
    @State private var initialPlaybackPreparationError: String?
    @State private var streamPickerAvailabilityMessage: String?
    /// Episode line shown under the title in the player ("" for movies).
    @State private var pendingEpisodeSubtitle = ""
    /// The episode a stream is being picked for (nil for movies); drives the
    /// season/episode header in the stream picker.
    @State private var pendingEpisode: NuvioVideo?
    @State private var didHandleInitialStreamPicker = false
    @State private var expandedComment: TraktCommentReview?
    @State private var expandedSynopsis: ExpandedSynopsis?
    /// Set while an episode card's context menu is up. tvOS hands the Menu press
    /// that dismisses the menu to this screen as well, and without this the
    /// screen would treat it as Back and return to Home.
    @State private var isEpisodeMenuPresented = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(SettingsKey.smartStreamSelection) private var smartStreamSelection = false
    @AppStorage(SettingsKey.reuseLastLink) private var reuseLastLink = false
    @AppStorage(SettingsKey.smartStreamUseTopResult) private var smartStreamUseTopResult = false
    @AppStorage(SettingsKey.preserveAddonStreamOrder) private var preserveAddonOrder = false
    @AppStorage(SettingsKey.smartSubtitleMatching) private var smartSubtitleMatching = true
    @AppStorage(SettingsKey.subtitleLanguages) private var subtitleLanguages = ""
    @AppStorage(SettingsKey.subtitleLanguage) private var subtitleLanguage = "System"
    @AppStorage(SettingsKey.subtitleLanguageSecondary) private var subtitleLanguageSecondary = "None"
    @AppStorage(SettingsKey.subtitleLanguageTertiary) private var subtitleLanguageTertiary = "None"
    @AppStorage(SettingsKey.tmdbEnabled) private var tmdbEnabled = false
    @AppStorage(SettingsKey.debridProvider) private var debridProvider = "None"
    @AppStorage(SettingsKey.backgroundStreamPreFetch) private var backgroundStreamPreFetch = true
    @AppStorage(SettingsKey.detailsShowParentalGuide) private var detailsShowParentalGuide = false
    @State private var preResolvedStream: NuvioStream? = nil
    @State private var preResolvedURL: URL? = nil
    @State private var preResolvedAt: Date? = nil
    @State private var preResolvedFilename: String? = nil
    @State private var preResolvedVideoSize: Int64? = nil
    @State private var preResolvedStreamId: String? = nil
    @State private var preResolvedEpisode: NuvioVideo? = nil
    @State private var preResolvedEpisodeSubtitle: String = ""
    @State private var preFetchDebridTask: Task<Void, Never>? = nil
    @State private var backgroundPreResolutionTask: Task<Void, Never>? = nil
    /// Settings → Connected Services → Prepare links: links resolved ahead
    /// for the first debrid results of one movie or episode, by stream id,
    /// the results tried so far, and the movie or episode they belong to.
    @State private var preparedDebridLinks: [String: PreparedDebridLink] = [:]
    @State private var preparedDebridLinkAttempts: Set<String> = []
    @State private var preparedDebridLinksStreamID: String?
    @State private var prepareDebridLinksTask: Task<Void, Never>?
    @State private var preResolvedDuration: TimeInterval? = nil
    @State private var streamDiscoveryDuration: TimeInterval? = nil
    @State private var playbackPrewarmer: DetailsPlaybackPrewarmer
    @State private var isDetailsPlaybackContextActive = false
    @State private var didHandOffPlayback = false
    @State private var preResolutionIdentity: DetailsBackgroundResolutionIdentity?
    @State private var preResolutionGeneration: UInt64 = 0
    @State private var prewarmedSavedTarget: DetailsSavedPlaybackTarget?
    /// True while a torrent stream is being resolved through the debrid provider,
    /// so the picker can keep its spinner up instead of appearing to hang.
    @State private var isResolvingDebrid = false

    private var detailsLoadingMessage: String {
        if isSmartPlaybackPending {
            return L10n.string("player_searching_sources", fallback: "Searching sources…")
        } else if isResolvingDebrid {
            return L10n.string("player_loading_preparing", fallback: "Preparing stream…")
        } else {
            return L10n.string("player_loading_building", fallback: "Building player…")
        }
    }

    private var displayedDetailsUiState: DetailsUiState {
        var state = viewModel.uiState
        if let meta = state.meta, let libraryWatchedContext {
            state.isWatched = WatchedStore.isWatchedForLibrary(
                meta: meta,
                source: libraryWatchedContext.source,
                profileId: libraryWatchedContext.profileId
            )
        }
        return state
    }

    private var validInitialRelatedItemsSnapshot: [RelatedTitle]? {
        guard let snapshot = initialRelatedItemsSnapshot,
              snapshot.isValid(for: id, type: type),
              !snapshot.items.isEmpty else { return nil }
        return snapshot.items
    }

    private var validInitialRelatedPeopleSnapshot: [TmdbPersonMetadata]? {
        guard let snapshot = initialRelatedItemsSnapshot,
              snapshot.isValid(for: id, type: type),
              !snapshot.peopleAreFallback else { return nil }
        return snapshot.people
    }

    private var validInitialRelatedCompaniesSnapshot: [MetaCompany]? {
        guard let snapshot = initialRelatedItemsSnapshot,
              snapshot.isValid(for: id, type: type) else { return nil }
        return snapshot.companies
    }

    private var validInitialFocusTarget: DetailsFocusTarget? {
        guard let snapshot = initialRelatedItemsSnapshot,
              snapshot.isValid(for: id, type: type),
              let target = initialFocusTarget else { return nil }
        let isKnown: Bool
        switch target.kind {
        case .moreLikeThis, .collection:
            isKnown = snapshot.items.contains(where: { $0.id == target.itemID })
        case .cast:
            isKnown = snapshot.people.contains(where: { $0.id == target.itemID })
        case .network, .production:
            isKnown = snapshot.companies.contains(where: { $0.id == target.itemID })
        }
        return isKnown ? target : nil
    }

    private var validInitialCollectionSnapshot: TmdbMovieCollection? {
        guard let snapshot = initialRelatedItemsSnapshot,
              snapshot.isValid(for: id, type: type) else { return nil }
        return snapshot.collection
    }

    private var validInitialFocusPersonName: String? {
        guard let target = initialFocusTarget,
              target.kind == .cast,
              let snapshot = initialRelatedItemsSnapshot,
              snapshot.isValid(for: id, type: type) else { return nil }
        return snapshot.people.first(where: { $0.id == target.itemID })?.name
    }

    private var validInitialSimklRatingsSnapshot: SimklTitleRatings? {
        guard let snapshot = initialRelatedItemsSnapshot,
              snapshot.isValid(for: id, type: type) else { return nil }
        return snapshot.simklRatings
    }

    init(
        id: String,
        type: String,
        libraryWatchedContext: LibraryWatchedContext? = nil,
        repository: CatalogRepository,
        initialRelatedItemsSnapshot: DetailsRelatedItemsSnapshot? = nil,
        initialFocusTarget: DetailsFocusTarget? = nil,
        onFocusRequestFinished: ((DetailsFocusTarget) -> Void)? = nil,
        initialPlaybackRequestID: UInt? = nil,
        initialPlaybackPicksSource: Bool = false,
        onInitialPlaybackRequestConsumed: ((UInt) -> Void)? = nil,
        isBehindVideo: Bool = false,
        onReplacesVideo: (() -> Void)? = nil,
        initiallyPresentStreamPicker: Bool = false,
        initialStreamPickerEpisode: NuvioVideo? = nil,
        initialStreamPickerResumePosition: Double? = nil,
        initialStreamPickerForceRefresh: Bool = false,
        initialFocusEpisode: DetailsEpisodeFocus? = nil,
        onInitialStreamPickerPresented: (() -> Void)? = nil,
        onWatchPartyMovieReady: ((NuvioMeta) -> Void)? = nil,
        creatingWatchPartyRoom: Bool = false,
        onWatchPartyMediaSelected: ((NuvioMeta, NuvioVideo?) -> Void)? = nil,
        onPlayClick: @escaping (
            _ streamUrl: String,
            _ httpHeaders: [String: String],
            _ meta: NuvioMeta,
            _ subtitle: String,
            _ externalSubtitles: [NuvioSubtitle],
            _ currentEpisode: NuvioVideo?,
            _ episodes: [NuvioVideo],
            _ player: ExternalPlayer?,
            _ cacheFileIdentity: PlaybackCacheFileIdentity?,
            _ filename: String?,
            _ videoSize: Int64?,
            _ videoHash: String?,
            _ resumeFrom: Double?,
            _ startupBenchmarkToken: UUID?,
            _ sourceID: String?,
            _ isActionPlaybackSession: Bool
        ) -> Void,
        onBack: @escaping () -> Void,
        onCreateWatchParty: ((NuvioMeta, NuvioVideo?) -> Void)? = nil,
        onOpenTitle: ((String, String, DetailsFocusTarget?, [RelatedTitle]?, [TmdbPersonMetadata], [MetaCompany], SimklTitleRatings?, TmdbMovieCollection?) -> Void)? = nil,
        onOpenProduction: ((MetaCompany, DetailsFocusTarget?, [RelatedTitle]?, [TmdbPersonMetadata], [MetaCompany], SimklTitleRatings?) -> Void)? = nil,
        onOpenPerson: ((TmdbPersonMetadata, DetailsFocusTarget?, [RelatedTitle]?, [TmdbPersonMetadata], [MetaCompany], SimklTitleRatings?, Bool) -> Void)? = nil
    ) {
        self.id = id
        self.type = type
        self.libraryWatchedContext = libraryWatchedContext
        self.initialRelatedItemsSnapshot = initialRelatedItemsSnapshot
        self.initialFocusTarget = initialFocusTarget
        self.onFocusRequestFinished = onFocusRequestFinished
        self.initialPlaybackRequestID = initialPlaybackRequestID
        self.initialPlaybackPicksSource = initialPlaybackPicksSource
        self.onInitialPlaybackRequestConsumed = onInitialPlaybackRequestConsumed
        self.onPlayClick = onPlayClick
        self.onBack = onBack
        self.onCreateWatchParty = onCreateWatchParty
        self.onOpenTitle = onOpenTitle
        self.onOpenProduction = onOpenProduction
        self.onOpenPerson = onOpenPerson
        self.isBehindVideo = isBehindVideo
        self.onReplacesVideo = onReplacesVideo
        self.initiallyPresentStreamPicker = initiallyPresentStreamPicker
        self.initialStreamPickerEpisode = initialStreamPickerEpisode
        self.initialStreamPickerResumePosition = initialStreamPickerResumePosition
        self.initialStreamPickerForceRefresh = initialStreamPickerForceRefresh
        self.initialFocusEpisode = initialFocusEpisode
        self.onInitialStreamPickerPresented = onInitialStreamPickerPresented
        self.onWatchPartyMovieReady = onWatchPartyMovieReady
        self.creatingWatchPartyRoom = creatingWatchPartyRoom
        self.onWatchPartyMediaSelected = onWatchPartyMediaSelected
        _pendingStreamPickerResumePosition = State(initialValue: initialStreamPickerResumePosition)
        _isPreparingInitialPlayback = State(initialValue: initialPlaybackRequestID != nil)
        _playbackPrewarmer = State(initialValue: DetailsPlaybackPrewarmer.engineBacked())
        _viewModel = StateObject(wrappedValue: DetailsViewModel(repository: repository))
        TVHomeDebugTrace.log("details.init id=\(id) type=\(type)")
    }

    @FocusState private var isLoadingInitialFocusActive: Bool
    /// Details comes in without fading, so the spinner of its first frame (before the cached
    /// title is read, a moment later) would flash; it shows only if loading takes longer.
    @State private var showsLoadingSpinner = false

    var body: some View {
        ZStack {
            if isBehindVideo {
                #if os(tvOS)
                if isStreamPickerPresented, let meta = viewModel.uiState.meta { streamPicker(meta) }
                #endif
            } else if viewModel.uiState.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(showsLoadingSpinner ? 1 : 0)
                    .task {
                        guard !showsLoadingSpinner else { return }
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        guard !Task.isCancelled else { return }
                        showsLoadingSpinner = true
                    }
                #if os(tvOS)
                Color.clear
                    .frame(width: 1, height: 1)
                    .focusable(true)
                    .focused($isLoadingInitialFocusActive)
                #endif
            } else if let error = viewModel.uiState.error {
                ErrorView(
                    error: error,
                    onRetry: retryDetailsLoad,
                    onBack: handleBack
                )
            } else if let error = initialPlaybackPreparationError {
                ErrorView(
                    error: error,
                    onRetry: retryDetailsLoad,
                    onBack: handleBack
                )
            } else if viewModel.uiState.meta != nil {
                #if os(tvOS)
                TvDetailsContent(
                    uiState: viewModel.uiState,
                    libraryWatchedContext: libraryWatchedContext,
                    initialPlayRequestID: readyInitialPlaybackRequestID,
                    initialFocusEpisode: initialFocusEpisode,
                    initialFocusTarget: validInitialFocusTarget,
                    initialFocusPersonName: validInitialFocusPersonName,
                    onFocusRequestFinished: onFocusRequestFinished,
                    openedID: id,
                    onInitialPlayRequestConsumed: { requestID in
                        picksNextSource = initialPlaybackPicksSource
                        finishInitialPlaybackRequest(requestID)
                    },
                    onPlayClick: {
                        // Movie (or a series with no episode list): make sure streams
                        // are loaded for the canonical title id, then either auto-select
                        // or open the picker.
                        if creatingWatchPartyRoom, let meta = viewModel.uiState.meta, !meta.isSeries {
                            onWatchPartyMediaSelected?(meta, nil)
                            return
                        }
                        pendingEpisodeSubtitle = ""
                        pendingEpisode = nil
                        startStreamFlow(streamId: viewModel.uiState.meta?.streamId ?? id, type: viewModel.uiState.meta?.type ?? type, reload: viewModel.uiState.streams.isEmpty)
                    },
                    onPlayManually: {
                        // Hold-to-play-manually: always open the picker even when Auto Select is on.
                        if creatingWatchPartyRoom, let meta = viewModel.uiState.meta, !meta.isSeries {
                            onWatchPartyMediaSelected?(meta, nil)
                            return
                        }
                        pendingEpisodeSubtitle = ""
                        pendingEpisode = nil
                        startStreamFlow(
                            streamId: viewModel.uiState.meta?.streamId ?? id,
                            type: viewModel.uiState.meta?.type ?? type,
                            reload: viewModel.uiState.streams.isEmpty,
                            forceManualPicker: true
                        )
                    },
                    onHostWatchParty: onCreateWatchParty == nil ? nil : { episode in
                        guard let meta = viewModel.uiState.meta else { return }
                        onCreateWatchParty?(meta, episode)
                    },
                    onEpisodeSelected: { video in
                        if creatingWatchPartyRoom, let meta = viewModel.uiState.meta {
                            onWatchPartyMediaSelected?(meta, video)
                            return
                        }
                        pendingEpisodeSubtitle = "S\(video.season) · E\(video.episode) · \(video.title)"
                        pendingEpisode = video
                        let streamId = canonicalEpisodeStreamId(for: video, meta: viewModel.uiState.meta)
                        let isPreFetched = viewModel.hasLoadedStreams(for: streamId)
                        startStreamFlow(streamId: streamId, type: "series", reload: !isPreFetched)
                    },
                    onEpisodePlayManually: { video in
                        if creatingWatchPartyRoom, let meta = viewModel.uiState.meta {
                            onWatchPartyMediaSelected?(meta, video)
                            return
                        }
                        pendingEpisodeSubtitle = "S\(video.season) · E\(video.episode) · \(video.title)"
                        pendingEpisode = video
                        let streamId = canonicalEpisodeStreamId(for: video, meta: viewModel.uiState.meta)
                        let isPreFetched = viewModel.hasLoadedStreams(for: streamId)
                        startStreamFlow(streamId: streamId, type: "series", reload: !isPreFetched, forceManualPicker: true)
                    },
                    onEpisodeMenuPresented: { isPresented in
                        isEpisodeMenuPresented = isPresented
                    },
                    onWatchlistClick: { viewModel.toggleWatchlist() },
                    onWatchedClick: { viewModel.toggleWatched(libraryContext: libraryWatchedContext) },
                    onShareClick: { shareContent(viewModel.uiState.meta!) },
                    onTrailerClick: { resumeFrom in openTrailer(for: viewModel.uiState.meta!, resumeFrom: resumeFrom) },
                    onOpenTitle: { contentId, contentType, relatedFocusID, relatedItems, relatedPeople, relatedCompanies, relatedSimklRatings, collection in
                        onOpenTitle?(contentId, contentType, relatedFocusID, relatedItems, relatedPeople, relatedCompanies, relatedSimklRatings, collection)
                    },
                    onOpenProduction: { company, relatedFocusID, relatedItems, relatedPeople, relatedCompanies, relatedSimklRatings in
                        onOpenProduction?(company, relatedFocusID, relatedItems, relatedPeople, relatedCompanies, relatedSimklRatings)
                    },
                    onOpenPerson: { person, focusTarget, relatedItems, relatedPeople, relatedCompanies, relatedSimklRatings, peopleAreFallback in
                        let clean = person.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        guard !clean.isEmpty && clean != "cast" else { return }
                        onOpenPerson?(person, focusTarget, relatedItems, relatedPeople, relatedCompanies, relatedSimklRatings, peopleAreFallback)
                    },
                    onCommentSelect: { comment in
                        expandedComment = comment
                    },
                    onSynopsisSelect: { title, text in
                        expandedSynopsis = ExpandedSynopsis(id: id, title: title, text: text)
                    },
                    onBack: handleBack
                )
                // While the stream picker is open it sits on top as a full-screen
                // overlay; disable the details content so the focus engine can't
                // route focus to the (hidden) buttons behind it.
                .disabled(isStreamPickerPresented || isSmartPlaybackPending || isResolvingDebrid || isPreparingPlayback || isPreparingInitialPlayback)
                #else
                MobileDetailsContent(
                    uiState: displayedDetailsUiState,
                    onPlayClick: {
                        if let url = viewModel.uiState.streams.first?.url,
                           let meta = viewModel.uiState.meta {
                            dispatchPlayback(url, [:], meta, "", [], nil, [], nil, nil, nil, nil, nil, nil, nil, nil, false)
                        }
                    },
                    onWatchlistClick: { viewModel.toggleWatchlist() },
                    onWatchedClick: { viewModel.toggleWatched(libraryContext: libraryWatchedContext) },
                    onShareClick: { shareContent(viewModel.uiState.meta!) },
                    onBack: handleBack
                )
                #endif
            }

            #if os(tvOS)
            playerLoadingOverlayView
            #endif
        }
        .animation(.easeInOut(duration: 0.18), value: isStreamPickerPresented)
        #if os(tvOS)
        // Present sources in an isolated full-screen focus hierarchy. Keeping
        // this overlay inside the details screen's vertical ScrollView ancestry
        // lets tvOS apply focus-visibility corrections to the shared host,
        // occasionally translating the filters and stream panel below screen.
        .fullScreenCover(isPresented: Binding(get: { isStreamPickerPresented && !isBehindVideo }, set: { isStreamPickerPresented = $0 })) {
            if let meta = viewModel.uiState.meta {
                streamPicker(meta)
                .ignoresSafeArea()
                // A CloudStream extension updated since it was converted is converted again
                // as it searches: its progress over the picker, not behind it.
                .cs3BusyGate()
                .modifier(VoiceNote(top: -34))  // Above the filters.
                .overlay { DownloadCorner() }
                .onReceive(NotificationCenter.default.publisher(for: StreamsRepository.downloadsChanged)) { _ in
                    viewModel.showChangedDownloads()
                }
            } else {
                Color.black.ignoresSafeArea()
            }
        }
        // A review opens in its own focus hierarchy, over Details (clear background): on
        // closing, tvOS gives the focus back to the review card it came from. As an overlay it
        // needed the details content disabled, which lost the card's focus, and the focus
        // landed elsewhere (often More Like This).
        .fullScreenCover(item: $expandedComment) { comment in
            CommentDetailOverlay(
                comment: comment,
                onDismiss: { expandedComment = nil }
            )
            .presentationBackground(.clear)
        }
        .fullScreenCover(item: $expandedSynopsis) { synopsis in
            SynopsisDetailOverlay(
                title: synopsis.title,
                text: synopsis.text,
                onDismiss: { expandedSynopsis = nil }
            )
            .presentationBackground(.clear)
        }
        // Menu-press safety net. While the stream picker is up, focus can be
        // in limbo for a few frames (details content is disabled, the picker
        // hasn't committed focus yet); a Menu press then skips the picker's
        // own onExitCommand and bubbles to the app shell, which backs out to
        // Home or suspends the app. Catching it here closes just the picker,
        // and otherwise behaves like the regular back action.
        .onExitCommand {
            if isEpisodeMenuPresented {
                // The context menu consumed this press to close itself; it
                // reaches here anyway. Swallow it so Details stays put.
                isEpisodeMenuPresented = false
            } else if expandedComment != nil {
                expandedComment = nil
            } else if expandedSynopsis != nil {
                expandedSynopsis = nil
            } else if isPreparingInitialPlayback {
                if let requestID = pendingInitialPlaybackRequestID {
                    finishInitialPlaybackRequest(requestID)
                }
            } else if isSmartPlaybackPending || isResolvingDebrid || isPreparingPlayback {
                cancelStartupRequest()
                isSmartPlaybackPending = false
                isResolvingDebrid = false
                isPreparingPlayback = false
            } else if isStreamPickerPresented {
                pendingStreamPickerResumePosition = nil
                isStreamPickerPresented = false
            } else {
                handleBack()
            }
        }
        #endif
        .onChange(of: viewModel.uiState.isLoadingStreams) { _, isLoading in
            if !isLoading {
                finishSmartPlaybackIfPossible()
            }
            performBackgroundAutoSelectionAndPreResolution()
            prepareDebridLinksIfNeeded()
        }
        .onChange(of: viewModel.uiState.streamsRevision) { _, _ in
            finishSmartPlaybackIfPossible()
            performBackgroundAutoSelectionAndPreResolution()
            prepareDebridLinksIfNeeded()
        }
        .onChange(of: backgroundStreamPreFetch) { _, isEnabled in
            if isEnabled {
                if let meta = viewModel.uiState.meta, meta.matches(id: id) {
                    viewModel.triggerStreamPreFetch(for: meta)
                }
                performBackgroundAutoSelectionAndPreResolution()
            } else {
                resetPreResolutionCandidate()
                streamDiscoveryDuration = nil
            }
        }
        .onChange(of: detailsShowParentalGuide) { _, _ in
            viewModel.refreshParentalGuideVisibility()
        }
        .onChange(of: viewModel.uiState.isLoading) { _, isLoading in
            if !isLoading {
                if let meta = viewModel.uiState.meta, meta.matches(id: id), !meta.isSeries {
                    onWatchPartyMovieReady?(meta)
                }
                presentInitialStreamPickerIfNeeded()
            }
        }
        .onChange(of: viewModel.uiState.meta?.id) { _, newID in
            guard newID != nil, let meta = viewModel.uiState.meta, meta.matches(id: id), !meta.isSeries else { return }
            onWatchPartyMovieReady?(meta)
        }
        .onChange(of: initialPlaybackRequestID) { oldRequestID, newRequestID in
            if let newRequestID {
                beginInitialPlaybackPreparation(requestID: newRequestID)
            } else if let oldRequestID,
                      pendingInitialPlaybackRequestID == oldRequestID {
                finishInitialPlaybackRequest(oldRequestID)
            }
        }
        .onAppear {
            if let initialFocusTarget, validInitialFocusTarget == nil {
                onFocusRequestFinished?(initialFocusTarget)
            }
            isDetailsPlaybackContextActive = true
            didHandOffPlayback = false
            playbackPrewarmer.activateContext()
            cancelStartupRequest()
            isSmartPlaybackPending = false
            isResolvingDebrid = false
            isPreparingPlayback = false
            #if os(tvOS)
            if viewModel.uiState.isLoading {
                DispatchQueue.main.async {
                    isLoadingInitialFocusActive = true
                }
            }
            #endif
            TVHomeDebugTrace.log("details.appear id=\(id) type=\(type)")
            if let initialPlaybackRequestID {
                beginInitialPlaybackPreparation(requestID: initialPlaybackRequestID)
            } else if viewModel.uiState.meta == nil || !(viewModel.uiState.meta?.matches(id: id) ?? false) {
                viewModel.loadDetails(
                    id: id,
                    type: type,
                    relatedItemsSnapshot: validInitialRelatedItemsSnapshot,
                    collectionSnapshot: validInitialCollectionSnapshot,
                    relatedPeopleSnapshot: validInitialRelatedPeopleSnapshot,
                    relatedCompaniesSnapshot: validInitialRelatedCompaniesSnapshot,
                    simklRatingsSnapshot: validInitialSimklRatingsSnapshot
                )
            } else {
                if let meta = viewModel.uiState.meta {
                    if !meta.isSeries {
                        onWatchPartyMovieReady?(meta)
                    }
                    if viewModel.prefetchedStreamId == nil, pendingEpisode == nil {
                        viewModel.triggerStreamPreFetch(for: meta)
                    }
                }
                viewModel.refreshWatchlistAndWatchedStatus()
            }
            presentInitialStreamPickerIfNeeded()
            performBackgroundAutoSelectionAndPreResolution()
        }
        .onDisappear {
            TVHomeDebugTrace.log("details.disappear id=\(id) type=\(type)")
            isDetailsPlaybackContextActive = false
            cancelStartupRequest()
            cleanupPreFetchedResources()
            if let requestID = pendingInitialPlaybackRequestID {
                finishInitialPlaybackRequest(requestID)
            } else {
                initialPlaybackPreparationTask?.cancel()
                initialPlaybackPreparationTask = nil
            }
            viewModel.cancelAllTasks()
            isPreparingPlayback = false
        }
        .onReceive(NotificationCenter.default.publisher(for: TraktSettingsStore.libraryChangedNotification).receive(on: RunLoop.main)) { _ in
            viewModel.refreshWatchlistAndWatchedStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: LibraryStore.changedNotification).receive(on: RunLoop.main)) { _ in
            viewModel.refreshWatchlistAndWatchedStatus()
        }
    }

    #if os(tvOS)
    private func streamPicker(_ meta: NuvioMeta) -> some View {
        TvStreamPickerOverlay(
            meta: meta,
            episode: pendingEpisode,
            streams: viewModel.uiState.streams,
            groups: viewModel.uiState.streamGroups,
            streamsRevision: viewModel.uiState.streamsRevision,
            isLoading: viewModel.uiState.isLoadingStreams,
            emptyReason: viewModel.uiState.streamsEmptyReason,
            includeDebrid: true,
            isBehindVideo: isBehindVideo,
            isResolvingDebrid: isResolvingDebrid,
            availabilityMessage: $streamPickerAvailabilityMessage,
            onSelect: { stream, player in
                if isBehindVideo {
                    playInPlaceOfVideo(stream, meta: meta, player: player)
                    return
                }
                let startupToken = ensureStartupRequest(title: meta.name)
                streamPickerAvailabilityMessage = nil
                isStreamPickerPresented = false
                isPreparingPlayback = true
                playStream(stream, meta: meta, player: player, startupToken: startupToken)
            },
            onRefresh: {
                refreshSources()
            },
            onDismiss: {
                streamPickerAvailabilityMessage = nil
                pendingStreamPickerResumePosition = nil
                isStreamPickerPresented = false
            }
        )
    }

    /// Picked on the phone while another video plays: that one ends as with Back, and this page takes its place.
    private func playInPlaceOfVideo(_ stream: NuvioStream, meta: NuvioMeta, player: ExternalPlayer?) {
        streamPickerAvailabilityMessage = nil
        isStreamPickerPresented = false
        isPreparingPlayback = true
        onReplacesVideo?()
        Task { @MainActor in
            await PhoneRemote.shared.video.leavesScreen()
            guard isDetailsPlaybackContextActive else { return }
            playStream(stream, meta: meta, player: player, startupToken: ensureStartupRequest(title: meta.name))
        }
    }
    #endif

    /// Stop Details work before asking the parent to remove this screen.
    /// Waiting for onDisappear is too late: enrichment can still publish
    /// updates while the opacity transition is trying to tear Details down.
    private func handleBack() {
        isDetailsPlaybackContextActive = false
        cancelStartupRequest()
        cleanupPreFetchedResources()
        // CloudStream work for this title stops (CS3Bridge); stopped stream searches run again
        // when it opens the next time, rather than their part being taken as all there is.
        if CS3Runtime.shared.stop([.details, .streams]) > 0 {
            StreamsRepository.shared.forgetUnfinishedRequest()
        }
        TVHomeDebugTrace.log("details.back.cancelTasks id=\(id)")
        if let requestID = pendingInitialPlaybackRequestID {
            finishInitialPlaybackRequest(requestID)
        }
        viewModel.cancelAllTasks()
        isSmartPlaybackPending = false
        isResolvingDebrid = false
        isPreparingPlayback = false
        onBack()
    }

    private func retryDetailsLoad() {
        initialPlaybackPreparationError = nil
        let detailsTask = viewModel.loadDetails(
            id: id,
            type: type,
            relatedItemsSnapshot: validInitialRelatedItemsSnapshot,
            collectionSnapshot: validInitialCollectionSnapshot,
            relatedPeopleSnapshot: validInitialRelatedPeopleSnapshot,
            relatedCompaniesSnapshot: validInitialRelatedCompaniesSnapshot,
            simklRatingsSnapshot: validInitialSimklRatingsSnapshot
        )
        if let requestID = pendingInitialPlaybackRequestID {
            waitForInitialPlaybackMetadata(detailsTask, requestID: requestID)
        }
    }

    private func beginInitialPlaybackPreparation(requestID: UInt) {
        guard pendingInitialPlaybackRequestID != requestID ||
                (!isPreparingInitialPlayback && readyInitialPlaybackRequestID != requestID) else {
            return
        }
        let detailsTask = viewModel.loadDetails(
            id: id,
            type: type,
            relatedItemsSnapshot: validInitialRelatedItemsSnapshot,
            collectionSnapshot: validInitialCollectionSnapshot,
            relatedPeopleSnapshot: validInitialRelatedPeopleSnapshot,
            relatedCompaniesSnapshot: validInitialRelatedCompaniesSnapshot,
            simklRatingsSnapshot: validInitialSimklRatingsSnapshot
        )
        pendingInitialPlaybackRequestID = requestID
        readyInitialPlaybackRequestID = nil
        initialPlaybackPreparationError = nil
        waitForInitialPlaybackMetadata(detailsTask, requestID: requestID)
    }

    private func waitForInitialPlaybackMetadata(_ detailsTask: Task<Void, Never>, requestID: UInt) {
        initialPlaybackPreparationTask?.cancel()
        isPreparingInitialPlayback = true
        initialPlaybackPreparationTask = Task { @MainActor in
            await detailsTask.value
            guard !Task.isCancelled,
                  pendingInitialPlaybackRequestID == requestID else { return }
            initialPlaybackPreparationTask = nil
            isPreparingInitialPlayback = false
            if let error = viewModel.metadataLoadError {
                initialPlaybackPreparationError = error
                return
            }
            guard viewModel.didLoadMetadataSuccessfully else { return }
            guard viewModel.uiState.error == nil,
                  !viewModel.uiState.isLoading,
                  viewModel.uiState.meta?.matches(id: id) == true else { return }
            readyInitialPlaybackRequestID = requestID
        }
    }

    private func finishInitialPlaybackRequest(_ requestID: UInt) {
        guard pendingInitialPlaybackRequestID == requestID else { return }
        initialPlaybackPreparationTask?.cancel()
        initialPlaybackPreparationTask = nil
        pendingInitialPlaybackRequestID = nil
        readyInitialPlaybackRequestID = nil
        isPreparingInitialPlayback = false
        initialPlaybackPreparationError = nil
        onInitialPlaybackRequestConsumed?(requestID)
    }

    private func presentInitialStreamPickerIfNeeded() {
        guard initiallyPresentStreamPicker,
              !didHandleInitialStreamPicker,
              !viewModel.uiState.isLoading,
              let meta = viewModel.uiState.meta else { return }

        didHandleInitialStreamPicker = true
        pendingStreamPickerResumePosition = initialStreamPickerResumePosition
        let forceRefresh = initialStreamPickerForceRefresh
        onInitialStreamPickerPresented?()
        isSmartPlaybackPending = false
        if forceRefresh {
            resetPreResolutionCandidate()
            resetPreparedDebridLinks()
        }
        // Prefer the entry from the guide this screen just loaded. A Continue
        // Watching card carries no episode guide, so it can only name the season
        // and episode — and the player queues the next episode by matching ids,
        // which a stand-in entry would not satisfy.
        let requestedEpisode = initialStreamPickerEpisode.map { requested in
            (meta.videos ?? []).first {
                $0.season == requested.season && $0.episode == requested.episode
            } ?? requested
        }
        pendingEpisode = requestedEpisode
        if let episode = requestedEpisode {
            pendingEpisodeSubtitle = "S\(episode.season) · E\(episode.episode) · \(episode.title)"
            let streamId = canonicalEpisodeStreamId(for: episode, meta: meta)
            viewModel.streamSelectionStarted(for: streamId)
            viewModel.prepareStreams(
                forId: streamId,
                type: "series",
                forceRefresh: forceRefresh,
                ignoresStoredAnswers: forceRefresh,
                episode: episode
            )
        } else {
            pendingEpisodeSubtitle = ""
            viewModel.streamSelectionStarted(for: meta.streamId)
            viewModel.prepareStreams(
                forId: meta.streamId,
                type: meta.type,
                forceRefresh: forceRefresh,
                ignoresStoredAnswers: forceRefresh
            )
        }
        isStreamPickerPresented = true
    }

    private func canonicalEpisodeStreamId(for video: NuvioVideo, meta: NuvioMeta?) -> String {
        meta?.canonicalEpisodeStreamId(for: video) ?? video.id
    }

    private func streamEpisodeTarget(for episode: NuvioVideo?, meta: NuvioMeta) -> StreamEpisodeTarget? {
        episode.map {
            StreamEpisodeTarget(season: $0.season, episode: $0.episode, allowsMismatch: !meta.isAnime)
        }
    }

    private var activeRequestedEpisode: NuvioVideo? {
        if let pendingEpisode { return pendingEpisode }
        guard let requestedStreamId = viewModel.requestedStreamId,
              requestedStreamId == viewModel.prefetchedStreamId else { return nil }
        return viewModel.prefetchedEpisode
    }

    private func refreshSources() {
        guard let meta = viewModel.uiState.meta else { return }
        streamPickerAvailabilityMessage = nil
        if let episode = pendingEpisode {
            let streamId = canonicalEpisodeStreamId(for: episode, meta: meta)
            viewModel.prepareStreams(forId: streamId, type: "series", forceRefresh: true, ignoresStoredAnswers: true, episode: episode)
        } else {
            viewModel.prepareStreams(forId: meta.streamId, type: meta.type, forceRefresh: true, ignoresStoredAnswers: true)
        }
    }

    private func ensureStartupRequest(title: String) -> UUID {
        if let token = startupBenchmarkToken,
           PlaybackStartupTiming.isActive(token: token) {
            return token
        }
        let token = PlaybackStartupTiming.start(title: title)
        startupBenchmarkToken = token
        return token
    }

    private func cancelStartupRequest(token explicitToken: UUID? = nil) {
        guard let token = explicitToken ?? startupBenchmarkToken else { return }
        PlaybackStartupTiming.cancel(token: token)
        if startupBenchmarkToken == token {
            startupBenchmarkToken = nil
        }
    }

    private func savedPlaybackTarget(
        for meta: NuvioMeta,
        episode: NuvioVideo?,
        profileID: String?,
        manualPicker: Bool
    ) -> DetailsSavedPlaybackTarget? {
        DetailsSavedPlaybackTargetResolver.resolve(
            metaID: meta.id,
            episode: episode,
            profileID: profileID,
            reuseEnabled: reuseLastLink,
            manualPicker: manualPicker,
            allowsEpisodeMismatch: !meta.isAnime,
            lookup: { metaID, season, episodeNumber, profileID in
                LastPlaybackStreamStore.load(
                    metaId: metaID,
                    season: season,
                    episode: episodeNumber,
                    meta: meta,
                    profileId: profileID
                )
            }
        )
    }

    private func dispatchPlayback(
        _ streamUrl: String,
        _ httpHeaders: [String: String],
        _ meta: NuvioMeta,
        _ subtitle: String,
        _ externalSubtitles: [NuvioSubtitle],
        _ currentEpisode: NuvioVideo?,
        _ episodes: [NuvioVideo],
        _ player: ExternalPlayer?,
        _ cacheFileIdentity: PlaybackCacheFileIdentity?,
        _ filename: String?,
        _ videoSize: Int64?,
        _ videoHash: String?,
        _ resumeFrom: Double?,
        _ startupBenchmarkToken: UUID?,
        _ sourceID: String?,
        _ isActionPlaybackSession: Bool
    ) {
        isDetailsPlaybackContextActive = false
        didHandOffPlayback = true
        // Playback is starting: no more links are prepared for this page.
        prepareDebridLinksTask?.cancel()
        prepareDebridLinksTask = nil
        _ = playbackPrewarmer.handOff(
            urlString: streamUrl,
            headers: httpHeaders,
            retainOnlyIf: effectivePlayer(for: player, meta: meta, url: URL(string: streamUrl)) == .builtIn
        )
        resetPreResolutionCandidate()
        onPlayClick(
            streamUrl,
            httpHeaders,
            meta,
            subtitle,
            externalSubtitles,
            currentEpisode,
            episodes,
            player,
            cacheFileIdentity,
            filename,
            videoSize,
            videoHash,
            resumeFrom,
            startupBenchmarkToken,
            sourceID,
            isActionPlaybackSession
        )
    }

    private func startStreamFlow(streamId: String, type: String, reload: Bool, forceManualPicker: Bool = false) {
        let picksSource = smartStreamSelection || picksNextSource
        picksNextSource = false
        guard let meta = viewModel.uiState.meta else { return }
        streamPickerAvailabilityMessage = nil
        let targetStreamId = pendingEpisode.map { canonicalEpisodeStreamId(for: $0, meta: meta) }
            ?? ((DetailsViewModel.isNonCanonicalStreamId(streamId) && !DetailsViewModel.isNonCanonicalStreamId(meta.streamId)) ? meta.streamId : streamId)
        viewModel.streamSelectionStarted(for: targetStreamId)
        let targetType = pendingEpisode == nil ? type : "series"

        let activeProfileId = ProfileSettings.activeProfileID

        if let storedTarget = savedPlaybackTarget(
            for: meta,
            episode: pendingEpisode,
            profileID: activeProfileId,
            manualPicker: forceManualPicker
        ) {
            let startupToken = ensureStartupRequest(title: meta.name)
            isStreamPickerPresented = false
            isPreparingPlayback = true
            isSmartPlaybackPending = false

            dispatchPlayback(
                storedTarget.url.absoluteString,
                storedTarget.httpHeaders,
                meta,
                pendingEpisodeSubtitle.isEmpty ? (pendingEpisode.map { "S\($0.season) · E\($0.episode) · \($0.title)" } ?? "") : pendingEpisodeSubtitle,
                [],
                pendingEpisode,
                orderedEpisodes(for: meta),
                nil,
                nil,
                nil,
                nil,
                nil,
                nil,
                startupToken,
                // The saved link is the resolved one, which matches no source in the player's list.
                LastPlaybackStreamStore.sourceID(
                    metaId: meta.id,
                    season: pendingEpisode?.season,
                    episode: pendingEpisode?.episode,
                    meta: meta,
                    profileId: activeProfileId
                ),
                false
            )
            return
        }

        if forceManualPicker || !picksSource {
            if forceManualPicker {
                resetPreResolutionCandidate()
            }
            cancelStartupRequest()
            isSmartPlaybackPending = false
            isResolvingDebrid = false
            isPreparingPlayback = false
            if reload || viewModel.requestedStreamId != targetStreamId {
                viewModel.prepareStreams(
                    forId: targetStreamId,
                    type: targetType,
                    episode: pendingEpisode
                )
            } else if let episode = pendingEpisode {
                // Pin a reused in-flight/result set to the explicitly chosen episode
                // before DetailsViewModel processes any metadata completion.
                viewModel.prepareStreams(forId: targetStreamId, type: targetType, episode: episode)
            }
            if !viewModel.uiState.streams.isEmpty {
                let saved = streamDiscoveryDuration ?? (viewModel.prefetchStartTime.map { Date().timeIntervalSince($0) } ?? 0)
                print("[PreFetch] ⏱ Stream picker opened instantly with \(viewModel.uiState.streams.count) pre-fetched sources! Saved \(String(format: "%.3fs", saved)) of add-on search wait time.")
            }
            isStreamPickerPresented = true
            return
        }

        if preResolvedURL != nil && !isPreResolvedURLFresh {
            resetPreResolutionCandidate()
        }

        // Instant launch if pre-resolved in background!
        if !forceManualPicker,
           let preStream = preResolvedStream,
           let preURL = preResolvedURL,
           !viewModel.uiState.isLoadingStreams,
           viewModel.requestedStreamId == targetStreamId,
           preResolvedStreamId == targetStreamId,
           preResolvedMatchesPlaybackSelection(preStream, meta: meta),
           automaticStreamIsCurrentTopResult(preStream, meta: meta) {
            let discoverySaved = streamDiscoveryDuration ?? 0
            let debridSaved = preResolvedDuration ?? 0
            let totalSaved = discoverySaved + debridSaved

            #if DEBUG
            print("\n============================================================")
            print("[PreFetch] 🚀 INSTANT PLAYBACK TRIGGERED (ZERO-WAIT LAUNCH):")
            print("  • Title:              \(meta.name)")
            let cleanStreamName = (preStream.name ?? preStream.description ?? "").replacingOccurrences(of: "\n", with: " ")
            print("  • Source:             \(preStream.addonName ?? "Unknown") · \(cleanStreamName)")
            print("  • Stream Discovery:   Saved \(String(format: "%.3fs", discoverySaved)) (bypassed)")
            print("  • Debrid Resolution:  Saved \(String(format: "%.3fs", debridSaved)) (bypassed)")
            print("  ⏱ TOTAL TIME SAVED:   \(String(format: "%.3fs", totalSaved))")
            print("============================================================\n")
            #endif

            let startupToken = ensureStartupRequest(title: meta.name)
            PlaybackStartupTiming.markSourcePicked(stream: preStream, token: startupToken)
            if debridSaved > 0 {
                PlaybackStartupTiming.markDebridResolved(token: startupToken)
            }

            isStreamPickerPresented = false
            isPreparingPlayback = true
            isSmartPlaybackPending = false

            let activeProfileId = ProfileSettings.activeProfileID
            if !preStream.isNotPlayable {
                LastStreamQualityStore.save(metaId: meta.id, stream: preStream, profileId: activeProfileId)
                BingeGroupStore.save(seriesId: meta.id, stream: preStream, profileId: activeProfileId)
            }

            dispatchPlayback(
                preURL.absoluteString,
                preStream.httpHeaders ?? [:],
                meta,
                pendingEpisodeSubtitle.isEmpty ? preResolvedEpisodeSubtitle : pendingEpisodeSubtitle,
                preStream.subtitles,
                pendingEpisode ?? preResolvedEpisode,
                orderedEpisodes(for: meta),
                nil,
                PlaybackCacheFileIdentity(infoHash: preStream.effectiveInfoHash, fileIndex: preStream.effectiveFileIdx),
                preResolvedFilename ?? preStream.filename,
                preResolvedVideoSize ?? preStream.videoSize,
                preStream.videoHash,
                nil,
                startupToken,
                preStream.id,
                preStream.isNotPlayable
            )
            return
        }

        startupBenchmarkToken = PlaybackStartupTiming.start(title: meta.name)
        isSmartPlaybackPending = true
        isResolvingDebrid = false
        isPreparingPlayback = false
        isStreamPickerPresented = false

        if reload || viewModel.requestedStreamId != targetStreamId {
            viewModel.prepareStreams(
                forId: targetStreamId,
                type: targetType,
                forceRefresh: reload,
                episode: pendingEpisode
            )
        } else if let episode = pendingEpisode {
            viewModel.prepareStreams(forId: targetStreamId, type: targetType, episode: episode)
        }
        startStreamSelectionWait(reloaded: reload)
        finishSmartPlaybackIfPossible(meta: meta)
    }

    /// Settings → Stream Selection → Stream Selection Timeout. Notes when the
    /// add-ons began answering and, for a wait in seconds, picks from what
    /// has arrived once it is over. Automatic and Unlimited need no timer.
    private func startStreamSelectionWait(reloaded: Bool) {
        streamSelectionTimeoutTask?.cancel()
        streamSelectionTimeoutTask = nil
        let now = Date()
        // Streams fetched ahead by the details page have been arriving
        // since then, not since Play was pressed.
        if !reloaded,
           let fetchStart = viewModel.prefetchStartTime,
           viewModel.prefetchedStreamId != nil,
           viewModel.prefetchedStreamId == viewModel.requestedStreamId {
            streamSelectionWaitStart = min(fetchStart, now)
        } else {
            streamSelectionWaitStart = now
        }
        guard case .seconds(let seconds) = StreamSelectionTimeout.rule(in: ProfileSettings.current) else { return }
        let remaining = Double(seconds) - now.timeIntervalSince(streamSelectionWaitStart ?? now)
        guard remaining > 0 else { return }
        streamSelectionTimeoutTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self.finishSmartPlaybackIfPossible()
        }
    }

    private func finishSmartPlaybackIfPossible(meta explicitMeta: NuvioMeta? = nil) {
        guard isSmartPlaybackPending else { return }
        let meta = explicitMeta ?? viewModel.uiState.meta
        guard let meta else { return }
        // Wait for the configured sort to see the complete discovery result, unless the
        // wait chosen in Settings → Stream Selection has run out.
        let earlyPickAllowed = StreamSelectionTimeout.rule(in: ProfileSettings.current)
            .allowsEarlyPick(elapsed: Date().timeIntervalSince(streamSelectionWaitStart ?? Date()))
        guard !viewModel.uiState.isLoadingStreams || earlyPickAllowed == true else { return }

        let unavailableReason: String? = {
            let streams = viewModel.uiState.streams
            guard !streams.isEmpty, streams.allSatisfy({ $0.unavailabilityReason != nil }) else { return nil }
            return streams.compactMap(\.unavailabilityReason).first
        }()

        let episode = activeRequestedEpisode
        let candidateStream = automaticStreamCandidates(meta: meta, episode: episode).first

        if let stream = candidateStream {
            isSmartPlaybackPending = false
            isPreparingPlayback = true
            guard let startupToken = startupBenchmarkToken,
                  PlaybackStartupTiming.isActive(token: startupToken) else { return }
            playStream(stream, meta: meta, startupToken: startupToken, automated: true)
        } else if viewModel.uiState.streamsEmptyReason != nil
                    || !viewModel.uiState.streamGroups.isEmpty
                    || !viewModel.uiState.streams.isEmpty
                    || unavailableReason != nil {
            cancelStartupRequest()
            isSmartPlaybackPending = false
            isPreparingPlayback = false
            if let unavailableReason {
                streamPickerAvailabilityMessage = L10n.format(
                    "details_no_sources_available_yet",
                    fallback: "No sources available yet. %@",
                    unavailableReason
                )
            }
            isStreamPickerPresented = true
        }
    }

    private func cleanupPreFetchedResources() {
        playbackPrewarmer.endContext()
        if preFetchDebridTask != nil || preResolvedURL != nil || backgroundPreResolutionTask != nil {
            print("[PreFetch] 🛑 Details view dismissed — cancelled pending background pre-resolution tasks and cleaned up pre-loaded resources.")
        }
        backgroundPreResolutionTask?.cancel()
        backgroundPreResolutionTask = nil
        resetPreResolutionCandidate()
        resetPreparedDebridLinks()
        streamDiscoveryDuration = nil
    }

    /// Stops preparing links and forgets the prepared ones.
    private func resetPreparedDebridLinks() {
        prepareDebridLinksTask?.cancel()
        prepareDebridLinksTask = nil
        preparedDebridLinks = [:]
        preparedDebridLinkAttempts = []
        preparedDebridLinksStreamID = nil
    }

    /// Settings → Connected Services → Prepare links. Once the sources of the
    /// movie or episode on screen have all arrived, resolves the first cached
    /// debrid results of the list, up to "Links to prepare", so picking one
    /// of them starts at once. Off by default. It runs only while "Resolve
    /// playable links" is on, counts the link Background Pre-fetch resolves,
    /// stops when the viewer leaves the page or playback starts, and keeps
    /// within `DebridLinkPreparation`'s budget.
    private func prepareDebridLinksIfNeeded() {
        guard !isBehindVideo else { return }
        let settings = ProfileSettings.current
        let limit = DebridLinkPreparation.limit(in: settings)
        guard limit > 0 else {
            if preparedDebridLinksStreamID != nil { resetPreparedDebridLinks() }
            return
        }
        guard isDetailsPlaybackContextActive, !didHandOffPlayback,
              let meta = viewModel.uiState.meta,
              let streamID = viewModel.requestedStreamId else { return }
        if preparedDebridLinksStreamID != streamID {
            resetPreparedDebridLinks()
            preparedDebridLinksStreamID = streamID
        }
        // A complete list, so the first results are the ones the viewer sees.
        guard !viewModel.uiState.isLoadingStreams,
              viewModel.hasLoadedStreams(for: streamID),
              prepareDebridLinksTask == nil else { return }
        let resolver = DebridResolver(store: settings)
        guard resolver.isEnabled else { return }

        let episode: NuvioVideo?
        if streamID == viewModel.prefetchedStreamId {
            episode = viewModel.prefetchedEpisode
        } else if let pending = pendingEpisode, canonicalEpisodeStreamId(for: pending, meta: meta) == streamID {
            episode = pending
        } else if streamID == meta.streamId {
            episode = nil
        } else {
            return
        }

        let cachedOnlyPreference = (settings.object(forKey: SettingsKey.cachedOnlyStreams) as? Bool) ?? false
        let sortRaw = settings.string(forKey: SettingsKey.streamSortOption)
        let displayed = StreamPickerListBuilder.displayedStreams(
            streams: viewModel.uiState.streams,
            groups: viewModel.uiState.streamGroups,
            selectedAddonId: nil,
            sortOption: sortRaw.flatMap(StreamSortOption.init(rawValueOrSync:)) ?? .quality,
            includeDebrid: true,
            cachedOnly: SmartPlaybackSelector.effectiveCachedOnly(cachedOnlyPreference, contentType: meta.type),
            preserveAddonStreams: preserveAddonOrder,
            includeUnknownCacheStatus: true,
            // Auto Select Stream ranks every source, and the count below
            // leaves its top pick alone, so this list is ranked the same way.
            applyingResultRules: false
        )
        // The link Background Pre-fetch resolves for Auto Select Stream is
        // one of the count. Until its pick is known, one place is kept for it.
        var alreadyCounted = preparedDebridLinkAttempts
        var keptForAutoSelect = 0
        if let autoSelected = preResolutionIdentity?.candidate {
            if autoSelected.isDebridResolvable { alreadyCounted.insert(autoSelected.id) }
        } else if backgroundStreamPreFetch, smartStreamSelection {
            keptForAutoSelect = 1
        }
        let remaining = limit - alreadyCounted.count - keptForAutoSelect
        guard remaining > 0 else { return }
        // While Auto Select Stream's pick is not known, the top candidate is
        // left for it: it is the likeliest pick, and preparing it here would
        // resolve the same link twice.
        let eligible = DebridLinkPreparation.candidates(
            from: displayed.filter { !alreadyCounted.contains($0.id) },
            limit: remaining + keptForAutoSelect
        )
        let targets = Array(eligible.dropFirst(keptForAutoSelect))
        guard !targets.isEmpty else { return }
        // Counted before the first request, so a later pass cannot start more.
        preparedDebridLinkAttempts.formUnion(targets.map(\.id))

        prepareDebridLinksTask = Task { @MainActor in
            for stream in targets {
                guard !Task.isCancelled,
                      self.isDetailsPlaybackContextActive,
                      !self.didHandOffPlayback,
                      self.preparedDebridLinksStreamID == streamID,
                      DebridLinkPreparation.consumeBudget() else { break }
                let result = await resolver.resolvedURL(for: stream, season: episode?.season, episode: episode?.episode)
                guard !Task.isCancelled, self.preparedDebridLinksStreamID == streamID else { return }
                if case let .success(url, filename, videoSize)? = result {
                    self.preparedDebridLinks[stream.id] = PreparedDebridLink(
                        url: url,
                        filename: filename,
                        videoSize: videoSize,
                        preparedAt: Date()
                    )
                } else if case .rateLimited? = result {
                    DebridLinkPreparation.noteRateLimited()
                    break
                } else if case .unauthorized? = result {
                    break
                }
            }
            if !Task.isCancelled, self.preparedDebridLinksStreamID == streamID {
                self.prepareDebridLinksTask = nil
            }
        }
    }

    /// The link prepared ahead for `stream`, when it belongs to the movie or
    /// episode being played and is recent enough to still work.
    private func preparedDebridLink(for stream: NuvioStream, meta: NuvioMeta) -> PreparedDebridLink? {
        let selectedEpisode = pendingEpisode ?? viewModel.prefetchedEpisode
        let selectedStreamID = selectedEpisode.map { canonicalEpisodeStreamId(for: $0, meta: meta) } ?? meta.streamId
        guard preparedDebridLinksStreamID == selectedStreamID,
              let link = preparedDebridLinks[stream.id],
              Date().timeIntervalSince(link.preparedAt) < DebridLinkPreparation.linkLifetime else { return nil }
        return link
    }

    private func resetPreResolutionCandidate() {
        preResolutionGeneration &+= 1
        backgroundPreResolutionTask?.cancel()
        backgroundPreResolutionTask = nil
        preFetchDebridTask?.cancel()
        preFetchDebridTask = nil
        preResolutionIdentity = nil
        preResolvedStream = nil
        preResolvedURL = nil
        preResolvedAt = nil
        preResolvedFilename = nil
        preResolvedVideoSize = nil
        preResolvedStreamId = nil
        preResolvedEpisode = nil
        preResolvedEpisodeSubtitle = ""
        preResolvedDuration = nil
        prewarmedSavedTarget = nil
        playbackPrewarmer.discardCurrent()
    }

    @ViewBuilder
    private var playerLoadingOverlayView: some View {
        if let meta = viewModel.uiState.meta,
           (isSmartPlaybackPending || isResolvingDebrid || isPreparingPlayback || isPreparingInitialPlayback) && !isStreamPickerPresented {
            PlayerLoadingOverlay(
                backdropUrl: meta.backgroundUrl ?? meta.landscapePosterUrl ?? meta.posterUrl,
                logoUrl: meta.logoUrl,
                title: meta.name,
                message: detailsLoadingMessage,
                onDismiss: {
                    cancelStartupRequest()
                    isSmartPlaybackPending = false
                    isResolvingDebrid = false
                    isPreparingPlayback = false
                    if let requestID = pendingInitialPlaybackRequestID {
                        finishInitialPlaybackRequest(requestID)
                    }
                },
                // Settings → Player Interface → Loading Overlay.
                spinnerOnly: ProfileSettings.current.object(forKey: SettingsKey.showLoadingOverlay) as? Bool == false
            )
            .transition(.opacity)
            .zIndex(25)
        }
    }

    private func performBackgroundAutoSelectionAndPreResolution() {
        guard isDetailsPlaybackContextActive, !didHandOffPlayback, !isBehindVideo else { return }
        guard backgroundStreamPreFetch else {
            resetPreResolutionCandidate()
            return
        }
        guard let meta = viewModel.uiState.meta else {
            resetPreResolutionCandidate()
            return
        }
        let savedEpisode = activeRequestedEpisode
        if let savedTarget = savedPlaybackTarget(
            for: meta,
            episode: savedEpisode,
            profileID: ProfileSettings.activeProfileID,
            manualPicker: isStreamPickerPresented
        ) {
            let savedStreamID = savedEpisode.map { canonicalEpisodeStreamId(for: $0, meta: meta) } ?? meta.streamId
            if viewModel.requestedStreamId == nil || viewModel.requestedStreamId == savedStreamID {
                if prewarmedSavedTarget != savedTarget {
                    resetPreResolutionCandidate()
                    prewarmedSavedTarget = savedTarget
                    print("[PreFetch] 🔗 Preparing saved playback target for \(savedEpisode == nil ? "movie" : "episode").")
                }
                maybeWarmSavedPlaybackTarget(savedTarget, meta: meta, episode: savedEpisode)
                return
            }
        }
        if prewarmedSavedTarget != nil {
            resetPreResolutionCandidate()
        }
        let streams = viewModel.uiState.streams
        guard !streams.isEmpty else {
            resetPreResolutionCandidate()
            return
        }

        guard let currentStreamId = viewModel.prefetchedStreamId,
              viewModel.requestedStreamId == currentStreamId else {
            resetPreResolutionCandidate()
            return
        }
        let currentEpisode = viewModel.prefetchedEpisode

        if streamDiscoveryDuration == nil, let start = viewModel.prefetchStartTime {
            streamDiscoveryDuration = Date().timeIntervalSince(start)
        }

        // If a debrid link is already actively resolving in the background for this target,
        // do not run redundant auto-selection passes that would compete or churn.
        guard preFetchDebridTask == nil else { return }

        let debrid = DebridResolver(store: ProfileSettings.current)
        let debridIsEnabled = debrid.isEnabled
        let torrentIsEnabled = TorrentSettings.isEnabled()
        let cachedOnlyPreference = (ProfileSettings.current.object(forKey: SettingsKey.cachedOnlyStreams) as? Bool) ?? false
        let activeProfileId = ProfileSettings.activeProfileID
        let preferredTags = LastStreamQualityStore.load(metaId: meta.id, profileId: activeProfileId)
        let store = ProfileSettings.current
        let preserveAddonOrder = store.object(forKey: SettingsKey.preserveAddonStreamOrder) as? Bool ?? false
        let preferAV1Sources = store.object(forKey: SettingsKey.preferAV1Sources) as? Bool ?? false
        let sortOption = StreamSortOption.configured(in: store)
        let reuseBingeGroup = (ProfileSettings.current.object(forKey: SettingsKey.streamAutoPlayReuseBingeGroup) as? Bool) ?? true
        let subtitleLanguagePreferences = self.subtitleLanguagePreferences
        let smartSubtitleMatching = self.smartSubtitleMatching
        let smartStreamUseTopResult = self.smartStreamUseTopResult
        let smartStreamSelection = self.smartStreamSelection
        let streamGroups = viewModel.uiState.streamGroups
        let isLoadingStreams = viewModel.uiState.isLoadingStreams
        let episodeTarget = streamEpisodeTarget(for: currentEpisode, meta: meta)
        let automaticPreferredTags = reuseBingeGroup ? preferredTags : nil
        let automaticSubtitleLanguages = smartSubtitleMatching && !smartStreamUseTopResult && !preserveAddonOrder
            ? subtitleLanguagePreferences : []
        let resolutionGeneration = self.preResolutionGeneration
        // Settings → Stream Selection, as in `finishSmartPlaybackIfPossible`.
        // The wait counts from when these streams began to be fetched.
        let sourceFilter = StreamAutoPlaySources.Filter(settings: ProfileSettings.current)
        let regexMatcher = StreamAutoPlayRegex.Matcher(settings: ProfileSettings.current)

        backgroundPreResolutionTask?.cancel()
        backgroundPreResolutionTask = Task { @MainActor in
            let candidate: NuvioStream? = await Task.detached(priority: .utility) {
                guard !Task.isCancelled else { return nil }
                let cachedOnly = SmartPlaybackSelector.effectiveCachedOnly(
                    cachedOnlyPreference,
                    contentType: meta.type
                )
                let allowedStreams = sourceFilter.candidates(from: streams, groups: streamGroups)
                let allowedGroups = sourceFilter.candidateGroups(from: streamGroups)
                let candidate = StreamPickerListBuilder.automaticStreams(
                    streams: regexMatcher.map { $0.candidates(from: allowedStreams) } ?? allowedStreams,
                    groups: regexMatcher.map { $0.candidateGroups(from: allowedGroups) } ?? allowedGroups,
                    sortOption: sortOption,
                    includeDebrid: debridIsEnabled || torrentIsEnabled,
                    cachedOnly: cachedOnly,
                    preserveAddonStreams: preserveAddonOrder,
                    includeUnknownCacheStatus: true,
                    episodeTarget: episodeTarget,
                    preferredTags: automaticPreferredTags,
                    subtitleLanguages: automaticSubtitleLanguages,
                    preferAV1Sources: preferAV1Sources
                ).first
                guard !Task.isCancelled, let candidate else { return nil }
                if isLoadingStreams,
                   let episodeTarget,
                   episodeTarget.match(for: candidate) != .confirmed {
                    return nil
                }
                return candidate
            }.value

            guard !Task.isCancelled,
                  self.isDetailsPlaybackContextActive,
                  !self.didHandOffPlayback,
                  self.backgroundStreamPreFetch,
                  self.preResolutionGeneration == resolutionGeneration else { return }

            guard let candidate else {
                self.resetPreResolutionCandidate()
                return
            }

            self.applyPreResolvedCandidate(
                candidate,
                currentStreamId: currentStreamId,
                currentEpisode: currentEpisode,
                meta: meta,
                smartStreamSelection: smartStreamSelection
            )
        }
    }

    private func applyPreResolvedCandidate(
        _ candidate: NuvioStream,
        currentStreamId: String,
        currentEpisode: NuvioVideo?,
        meta: NuvioMeta,
        smartStreamSelection: Bool
    ) {
        guard backgroundStreamPreFetch else {
            resetPreResolutionCandidate()
            return
        }

        let identity = DetailsBackgroundResolutionIdentity(
            streamID: currentStreamId,
            episodeID: currentEpisode?.id,
            candidate: candidate
        )
        if preResolutionIdentity != identity {
            resetPreResolutionCandidate()
        }
        // Keep the latest stream payload even when its transport identity did
        // not change (for example, when subtitle results arrive later).
        preResolutionIdentity = identity

        if let resolvedURL = preResolvedURL,
           let resolvedStream = preResolvedStream,
           let resolvedStreamId = preResolvedStreamId {
            let resolvedIdentity = DetailsBackgroundResolutionIdentity(
                streamID: resolvedStreamId,
                episodeID: preResolvedEpisode?.id,
                candidate: resolvedStream
            )
            if resolvedIdentity == identity {
                if resolvedStream != candidate {
                    print("[PreFetch] ♻️ Retained prepared source after stream metadata update (subtitles=\(candidate.subtitles.count)).")
                }
                preResolvedStream = candidate
                preResolvedEpisode = currentEpisode
                preResolvedEpisodeSubtitle = currentEpisode.map { "S\($0.season) · E\($0.episode) · \($0.title)" } ?? ""
                maybeWarmPreResolvedURL(resolvedURL, candidate: candidate, meta: meta, episode: currentEpisode)
                return
            }
        }
        // A stream revision for the same candidate must not restart an active
        // debrid resolution.
        if preFetchDebridTask != nil { return }

        let discDuration = streamDiscoveryDuration ?? (viewModel.prefetchStartTime.map { Date().timeIntervalSince($0) } ?? 0)
        streamDiscoveryDuration = discDuration
        let cleanName = (candidate.name ?? candidate.description ?? "Direct Source").replacingOccurrences(of: "\n", with: " ")
        print("[PreFetch] 🔍 Auto-selected candidate source in \(String(format: "%.3fs", discDuration)): \(candidate.addonName ?? "Unknown") · \(cleanName)")

        if let direct = candidate.directURL, !direct.isEmpty, let url = URL(string: direct) {
            preResolvedURL = url
            preResolvedAt = Date()
            preResolvedStream = candidate
            preResolvedStreamId = currentStreamId
            preResolvedEpisode = currentEpisode
            preResolvedEpisodeSubtitle = currentEpisode.map { "S\($0.season) · E\($0.episode) · \($0.title)" } ?? ""
            preResolvedFilename = candidate.filename
            preResolvedVideoSize = candidate.videoSize
            preResolvedDuration = 0.0
            maybeWarmPreResolvedURL(url, candidate: candidate, meta: meta, episode: currentEpisode)
            print("[PreFetch] ⚡️ Direct source URL ready; playback prepares on Play.")
            return
        }

        guard candidate.isDebridResolvable && smartStreamSelection else { return }

        let resolutionGeneration = preResolutionGeneration
        preFetchDebridTask = Task { @MainActor in
            let t0_debrid = Date()
            let season = currentEpisode?.season
            let episode = currentEpisode?.episode
            let resolver = DebridResolver(store: ProfileSettings.current)
            var resolvedURL: URL? = nil
            var debridFilename: String? = nil
            var debridVideoSize: Int64? = nil
            var episodeMismatch = false
            if resolver.isEnabled,
               !Task.isCancelled,
               self.backgroundStreamPreFetch,
               self.preResolutionGeneration == resolutionGeneration {
                let result = await resolver.resolvedURL(for: candidate, season: season, episode: episode)
                if case let .success(url, filename, videoSize)? = result {
                    if let target = self.streamEpisodeTarget(for: currentEpisode, meta: meta),
                       target.match(filename: filename ?? "") == .mismatch
                            || target.match(url: url) == .mismatch {
                        episodeMismatch = true
                    } else {
                        resolvedURL = url
                        debridFilename = filename
                        debridVideoSize = videoSize
                    }
                }
            }
            guard !Task.isCancelled,
                  self.isDetailsPlaybackContextActive,
                  !self.didHandOffPlayback,
                  self.preResolutionGeneration == resolutionGeneration,
                  let latestIdentity = self.preResolutionIdentity,
                  latestIdentity == identity else { return }
            self.preFetchDebridTask = nil
            if episodeMismatch {
                self.resetPreResolutionCandidate()
                return
            }
            guard let url = resolvedURL else { return }
            let resolvedCandidate = latestIdentity.candidate
            let debridElapsed = Date().timeIntervalSince(t0_debrid)
            self.preResolvedURL = url
            self.preResolvedAt = Date()
            self.preResolvedFilename = debridFilename
            self.preResolvedVideoSize = debridVideoSize
            self.preResolvedStream = resolvedCandidate
            self.preResolvedStreamId = latestIdentity.streamID
            self.preResolvedEpisode = currentEpisode
            self.preResolvedEpisodeSubtitle = currentEpisode.map { "S\($0.season) · E\($0.episode) · \($0.title)" } ?? ""
            self.preResolvedDuration = debridElapsed
            self.maybeWarmPreResolvedURL(url, candidate: resolvedCandidate, meta: meta, episode: currentEpisode)
            print("[PreFetch] ⚡️ Pre-resolved Debrid link in background in \(String(format: "%.3fs", debridElapsed))!")
            print("[PreFetch] ✅ Stream URL ready; startup prewarm requested when supported.")
        }
    }

    private func maybeWarmPreResolvedURL(
        _ url: URL,
        candidate: NuvioStream,
        meta: NuvioMeta,
        episode: NuvioVideo?
    ) {
        guard isDetailsPlaybackContextActive, !didHandOffPlayback else { return }
        if let target = streamEpisodeTarget(for: episode, meta: meta),
           target.match(filename: preResolvedFilename ?? candidate.filename ?? "") == .mismatch
                || target.match(url: url) == .mismatch {
            playbackPrewarmer.discardCurrent()
            return
        }
        let isSeries = meta.isSeries || NuvioMeta.isSeriesType(meta.type)
        let type = meta.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isPlayableMovieOrEpisode = isSeries ? episode != nil : (type == "movie" || type == "film")
        let isLiveOrSports = PlayerViewModel.isLiveStream(meta: meta, url: url)
        let headers = candidate.httpHeaders ?? [:]
        let backend = PlaybackBackendPolicy.resolveFromCurrentSettings(
            url: url,
            streamName: candidate.name,
            streamDescription: candidate.description,
            filename: candidate.filename,
            isLiveStream: isLiveOrSports,
            isSports: isLiveOrSports && meta.isSports,
            httpHeaders: headers
        ).backend
        let hybridDiskCacheEnabled = (ProfileSettings.current.object(forKey: SettingsKey.hybridDiskCacheEnabled) as? Bool) ?? false
        let eligible = DetailsPlaybackPrewarmPolicy.shouldPrewarm(
            url: url,
            backend: backend,
            backgroundStreamPreFetchEnabled: backgroundStreamPreFetch,
            smartStreamSelectionEnabled: smartStreamSelection,
            usesExternalPlayer: effectivePlayer(for: nil, meta: meta, url: url) != .builtIn,
            isPlayableMovieOrEpisode: isPlayableMovieOrEpisode,
            isLiveOrSports: isLiveOrSports
        )
        if eligible {
            let continueItem = RemoteTrackingState.isProgressSourceAuthenticated
                ? TraktProgressService.currentContinueWatchingItem(for: meta)
                : (ContinueWatchingStore.item(for: meta) ?? ContinueWatchingStore.item(for: meta.id))
            let startPosition = DetailsPlaybackPrewarmer.resolvedPrewarmStartPosition(
                episode: episode,
                continueItem: continueItem
            )
            playbackPrewarmer.warm(
                url: url,
                headers: headers,
                hybridProfileID: hybridDiskCacheEnabled ? (ProfileSettings.activeProfileID ?? "") : nil,
                startPosition: startPosition
            )
        } else {
            playbackPrewarmer.discardCurrent()
        }
    }

    private func effectivePlayer(for selectedPlayer: ExternalPlayer?, meta: NuvioMeta, url: URL?) -> ExternalPlayer {
        ExternalPlayer.resolved(picked: selectedPlayer, meta: meta, url: url, settings: ProfileSettings.current)
    }

    private func maybeWarmSavedPlaybackTarget(
        _ target: DetailsSavedPlaybackTarget,
        meta: NuvioMeta,
        episode: NuvioVideo?
    ) {
        guard isDetailsPlaybackContextActive, !didHandOffPlayback else { return }
        let isSeries = meta.isSeries || NuvioMeta.isSeriesType(meta.type)
        let type = meta.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isPlayableMovieOrEpisode = isSeries ? episode != nil : (type == "movie" || type == "film")
        let isLiveOrSports = PlayerViewModel.isLiveStream(meta: meta, url: target.url)
        let backend = PlaybackBackendPolicy.resolveFromCurrentSettings(
            url: target.url,
            isLiveStream: isLiveOrSports,
            isSports: isLiveOrSports && meta.isSports,
            httpHeaders: target.httpHeaders
        ).backend
        let hybridDiskCacheEnabled = (ProfileSettings.current.object(forKey: SettingsKey.hybridDiskCacheEnabled) as? Bool) ?? false
        let eligible = DetailsPlaybackPrewarmPolicy.shouldPrewarm(
            url: target.url,
            backend: backend,
            backgroundStreamPreFetchEnabled: backgroundStreamPreFetch,
            smartStreamSelectionEnabled: smartStreamSelection,
            usesExternalPlayer: effectivePlayer(for: nil, meta: meta, url: target.url) != .builtIn,
            isPlayableMovieOrEpisode: isPlayableMovieOrEpisode,
            isLiveOrSports: isLiveOrSports,
            isSavedPlaybackTarget: true
        )
        if eligible {
            let continueItem = RemoteTrackingState.isProgressSourceAuthenticated
                ? TraktProgressService.currentContinueWatchingItem(for: meta)
                : (ContinueWatchingStore.item(for: meta) ?? ContinueWatchingStore.item(for: meta.id))
            let startPosition = DetailsPlaybackPrewarmer.resolvedPrewarmStartPosition(
                episode: episode,
                continueItem: continueItem
            )
            playbackPrewarmer.warm(
                url: target.url,
                headers: target.httpHeaders,
                hybridProfileID: hybridDiskCacheEnabled ? (ProfileSettings.activeProfileID ?? "") : nil,
                startPosition: startPosition
            )
        } else {
            playbackPrewarmer.discardCurrent()
        }
    }

    /// Up to two more Usenet streams (other NZBs) listed after `stream`.
    private func usenetAlternates(after stream: NuvioStream, in all: [NuvioStream]) -> [NuvioStream] {
        let chosenNZB = stream.directURL.flatMap(URL.init(string:)).flatMap(UsenetStreamSpec.init(url:))?.nzbURL
        let start = all.firstIndex { $0.id == stream.id }.map { $0 + 1 } ?? 0
        var seen = Set(chosenNZB.map { [$0] } ?? [])
        var result: [NuvioStream] = []
        for candidate in all[start...] where result.count < 2 {
            // A stream a check found incomplete would fail too (UsenetAvailabilityChecker).
            guard candidate.unavailabilityReason == nil,
                  !UsenetAvailabilityChecker.shared.isIncomplete(candidate),
                  let raw = candidate.directURL, let url = URL(string: raw),
                  let spec = UsenetStreamSpec(url: url),
                  seen.insert(spec.nzbURL).inserted else { continue }
            result.append(candidate)
        }
        return result
    }

    private var isPreResolvedURLFresh: Bool {
        preResolvedAt.map { Date().timeIntervalSince($0) < DebridLinkPreparation.linkLifetime } ?? false
    }

    private func preResolvedMatchesPlaybackSelection(_ stream: NuvioStream, meta: NuvioMeta) -> Bool {
        guard isPreResolvedURLFresh,
              let resolvedStream = preResolvedStream,
              let resolvedStreamID = preResolvedStreamId else { return false }
        let selectedEpisode = activeRequestedEpisode
        let selectedStreamID = selectedEpisode.map { canonicalEpisodeStreamId(for: $0, meta: meta) } ?? meta.streamId
        guard viewModel.requestedStreamId == selectedStreamID,
              resolvedStreamID == selectedStreamID,
              preResolvedEpisode?.id == selectedEpisode?.id else { return false }

        let resolvedIdentity = DetailsBackgroundResolutionIdentity(
            streamID: resolvedStreamID,
            episodeID: preResolvedEpisode?.id,
            candidate: resolvedStream
        )
        let selectedIdentity = DetailsBackgroundResolutionIdentity(
            streamID: selectedStreamID,
            episodeID: selectedEpisode?.id,
            candidate: stream
        )
        guard resolvedIdentity == selectedIdentity else { return false }
        if let selectedEpisode, let target = streamEpisodeTarget(for: selectedEpisode, meta: meta) {
            if target.match(filename: preResolvedFilename ?? resolvedStream.filename ?? "") == .mismatch {
                return false
            }
            if let preResolvedURL, target.match(url: preResolvedURL) == .mismatch {
                return false
            }
        }
        return true
    }

    private func automaticStreamIsCurrentTopResult(_ stream: NuvioStream, meta: NuvioMeta) -> Bool {
        guard !viewModel.uiState.isLoadingStreams else { return false }
        let episode = activeRequestedEpisode
        let ranked = automaticStreamCandidates(meta: meta, episode: episode)
        guard let first = ranked.first,
              first.id == stream.id,
              first.addonName == stream.addonName else { return false }
        if let episode, let target = streamEpisodeTarget(for: episode, meta: meta) {
            if target.match(filename: preResolvedFilename ?? stream.filename ?? "") == .mismatch {
                return false
            }
            if let preResolvedURL, target.match(url: preResolvedURL) == .mismatch {
                return false
            }
        }
        return true
    }

    private func automaticStreamCandidates(meta: NuvioMeta, episode: NuvioVideo?) -> [NuvioStream] {
        let store = ProfileSettings.current
        let debrid = DebridResolver(store: store)
        let cachedOnlyPreference = store.object(forKey: SettingsKey.cachedOnlyStreams) as? Bool ?? false
        let cachedOnly = SmartPlaybackSelector.effectiveCachedOnly(cachedOnlyPreference, contentType: meta.type)
        let preserveAddonOrder = store.object(forKey: SettingsKey.preserveAddonStreamOrder) as? Bool ?? false
        let preferAV1Sources = store.object(forKey: SettingsKey.preferAV1Sources) as? Bool ?? false
        // Settings → Up Next → Reuse Binge Group: a title started from here
        // tries the last source profile first.
        let reuseBingeGroup = store.object(forKey: SettingsKey.streamAutoPlayReuseBingeGroup) as? Bool ?? true
        let preferredTags = LastStreamQualityStore.load(metaId: meta.id, profileId: ProfileSettings.activeProfileID)
        let subtitleLanguages = smartSubtitleMatching && !smartStreamUseTopResult && !preserveAddonOrder
            ? subtitleLanguagePreferences : []
        // Settings → Stream Selection: the sources auto-select may pick from
        // (every stream with the defaults).
        let sourceFilter = StreamAutoPlaySources.Filter(settings: store)
        let allowedStreams = sourceFilter.candidates(from: viewModel.uiState.streams, groups: viewModel.uiState.streamGroups)
        let allowedGroups = sourceFilter.candidateGroups(from: viewModel.uiState.streamGroups)
        // Settings → Stream Selection → Auto-play regex match: only sources
        // matching the pattern. Nil when the mode is off or the pattern cannot
        // be used. With no match nothing is picked and the stream picker opens.
        let regexMatcher = StreamAutoPlayRegex.Matcher(settings: store)
        return StreamPickerListBuilder.automaticStreams(
            streams: regexMatcher.map { $0.candidates(from: allowedStreams) } ?? allowedStreams,
            groups: regexMatcher.map { $0.candidateGroups(from: allowedGroups) } ?? allowedGroups,
            sortOption: StreamSortOption.configured(in: store),
            includeDebrid: debrid.isEnabled || TorrentSettings.isEnabled(),
            cachedOnly: cachedOnly,
            preserveAddonStreams: preserveAddonOrder,
            includeUnknownCacheStatus: true,
            episodeTarget: streamEpisodeTarget(for: episode, meta: meta),
            preferredTags: reuseBingeGroup ? preferredTags : nil,
            subtitleLanguages: subtitleLanguages,
            preferAV1Sources: preferAV1Sources
        )
    }

    /// Plays a chosen stream. Direct URLs go straight to the player; torrent-only
    /// streams are resolved through the configured debrid provider first, keeping
    /// the picker's spinner up until a link comes back (or the attempt fails).
    private func playStream(
        _ stream: NuvioStream,
        meta: NuvioMeta,
        player: ExternalPlayer? = nil,
        startupToken: UUID,
        automated: Bool = false
    ) {
        guard PlaybackStartupTiming.isActive(token: startupToken) else {
            cancelStartupRequest(token: startupToken)
            return
        }
        if let unavailableReason = stream.unavailabilityReason {
            cancelStartupRequest(token: startupToken)
            isResolvingDebrid = false
            isPreparingPlayback = false
            isSmartPlaybackPending = false
            streamPickerAvailabilityMessage = unavailableReason
            isStreamPickerPresented = true
            return
        }
        let activeProfileId = ProfileSettings.activeProfileID
        if !stream.isNotPlayable {
            LastStreamQualityStore.save(metaId: meta.id, stream: stream, profileId: activeProfileId)
            BingeGroupStore.save(seriesId: meta.id, stream: stream, profileId: activeProfileId)
        }
        PlaybackStartupTiming.markSourcePicked(stream: stream, token: startupToken)
        // Usenet: start the on-device engine here so a failure (no server,
        // incomplete release) lands back in the source picker with a reason.
        if let raw = stream.directURL, let usenetURL = URL(string: raw), UsenetStreamSpec(url: usenetURL) != nil {
            isResolvingDebrid = true
            isPreparingPlayback = true
            isSmartPlaybackPending = false
            // A broken release falls through to the next Usenet streams of the
            // same title, so one bad upload doesn't end in an error.
            let alternatePool = automated
                ? automaticStreamCandidates(meta: meta, episode: activeRequestedEpisode)
                : viewModel.uiState.streams
            let autoFallbackEnabled = UsenetSettings.autoFallback()
            let fallbackSession = UsenetFallbackSession(
                selected: stream,
                orderedStreams: alternatePool,
                maxAttempts: autoFallbackEnabled ? UsenetFallbackSession.defaultMaxAttempts : 2,
                isEnabled: { autoFallbackEnabled ? UsenetSettings.autoFallback() : true },
                isUnplayable: { $0.unavailabilityReason != nil || UsenetAvailabilityChecker.shared.isIncomplete($0) }
            )
            Task { @MainActor in
                var lastError: Error = UsenetError.noPlayableFile
                var candidate: NuvioStream? = stream
                var position = 0
                while let activeCandidate = candidate {
                    defer { position += 1 }
                    guard let raw = activeCandidate.directURL, let url = URL(string: raw),
                          let spec = UsenetStreamSpec(url: url) else {
                        candidate = fallbackSession.next()
                        continue
                    }
                    let attemptStart = ProcessInfo.processInfo.systemUptime
                    do {
                        // The pick itself is always tried; the alternates pass by another
                        // indexer's copy of an upload that failed already.
                        let localURL = try await UsenetEngineManager.shared.startStream(
                            spec, skippingFailedUploads: position > 0
                        )
                        fallbackSession.recordPreparationDuration(start: attemptStart)
                        guard PlaybackStartupTiming.isActive(token: startupToken) else {
                            await UsenetEngineManager.shared.stopActiveStream(for: localURL)
                            return
                        }
                        fallbackSession.markResolved(stream: activeCandidate, playbackURL: localURL.absoluteString)
                        isResolvingDebrid = false
                        isStreamPickerPresented = false
                        if !activeCandidate.isNotPlayable { armExternalPlayerTimeoutIfNeeded(player: player, meta: meta, url: localURL) }
                        if self.startupBenchmarkToken == startupToken {
                            self.startupBenchmarkToken = nil
                        }
                        let resumePos = pendingStreamPickerResumePosition
                        pendingStreamPickerResumePosition = nil
                        dispatchPlayback(
                            localURL.absoluteString,
                            activeCandidate.httpHeaders ?? [:],
                            meta,
                            pendingEpisodeSubtitle,
                            activeCandidate.subtitles,
                            pendingEpisode,
                            orderedEpisodes(for: meta),
                            player,
                            nil,
                            activeCandidate.filename,
                            activeCandidate.videoSize,
                            activeCandidate.videoHash,
                            resumePos,
                            startupToken,
                            activeCandidate.id,
                            activeCandidate.isNotPlayable
                        )
                        return
                    } catch {
                        fallbackSession.recordPreparationDuration(start: attemptStart)
                        lastError = error
                        let scope: UsenetFallbackSession.FailureScope = UsenetEngineManager.isReleaseProblem(error)
                            ? .release
                            : .engine
                        fallbackSession.recordFailure(
                            stream: activeCandidate,
                            message: error.localizedDescription,
                            scope: scope
                        )
                        guard UsenetEngineManager.isReleaseProblem(error),
                              PlaybackStartupTiming.isActive(token: startupToken),
                              let nextCandidate = fallbackSession.next() else { break }
                        usenetLog.notice("usenet: trying the next source (attempt \(fallbackSession.attempts)) after: \(error.localizedDescription, privacy: .public)")
                        candidate = nextCandidate
                    }
                }
                isResolvingDebrid = false
                cancelStartupRequest(token: startupToken)
                isPreparingPlayback = false
                isSmartPlaybackPending = false
                if !(lastError is CancellationError) {
                    streamPickerAvailabilityMessage = lastError.localizedDescription
                    isStreamPickerPresented = true
                }
            }
            return
        }
        // Stalker portal VOD / Series streams defer `create_link` until playback so listing
        // sources in the picker does not consume single-use portal tokens.
        if let raw = stream.directURL,
           let deferredURL = URL(string: raw),
           IPTVVODLibraryIndex.parseStalkerDeferredURL(deferredURL) != nil {
            isResolvingDebrid = true
            isPreparingPlayback = true
            isSmartPlaybackPending = false
            Task { @MainActor in
                do {
                    let playback = try await IPTVVODLibraryIndex.shared.resolveStalkerPlayback(from: deferredURL)
                    guard PlaybackStartupTiming.isActive(token: startupToken) else {
                        isResolvingDebrid = false
                        isPreparingPlayback = false
                        return
                    }
                    isResolvingDebrid = false
                    isStreamPickerPresented = false
                    if !stream.isNotPlayable { armExternalPlayerTimeoutIfNeeded(player: player, meta: meta, url: playback.url) }
                    if self.startupBenchmarkToken == startupToken {
                        self.startupBenchmarkToken = nil
                    }
                    let resumePos = pendingStreamPickerResumePosition
                    pendingStreamPickerResumePosition = nil
                    var headers = stream.httpHeaders ?? [:]
                    for (k, v) in playback.headers { headers[k] = v }
                    dispatchPlayback(
                        playback.url.absoluteString,
                        headers,
                        meta,
                        pendingEpisodeSubtitle,
                        stream.subtitles,
                        pendingEpisode,
                        orderedEpisodes(for: meta),
                        player,
                        nil,
                        stream.filename,
                        stream.videoSize,
                        stream.videoHash,
                        resumePos,
                        startupToken,
                        stream.id,
                        stream.isNotPlayable
                    )
                } catch {
                    isResolvingDebrid = false
                    cancelStartupRequest(token: startupToken)
                    isPreparingPlayback = false
                    isSmartPlaybackPending = false
                    if !(error is CancellationError) {
                        streamPickerAvailabilityMessage = L10n.string(
                            "iptv_play_error",
                            fallback: "Could not open this stream from the IPTV portal."
                        )
                        isStreamPickerPresented = true
                    }
                }
            }
            return
        }
        if let url = stream.directURL, !url.isEmpty {
            isStreamPickerPresented = false
            isPreparingPlayback = true
            isSmartPlaybackPending = false
            if !stream.isNotPlayable { armExternalPlayerTimeoutIfNeeded(player: player, meta: meta, url: URL(string: url)) }
            if self.startupBenchmarkToken == startupToken {
                self.startupBenchmarkToken = nil
            }
            let resumePos = pendingStreamPickerResumePosition
            pendingStreamPickerResumePosition = nil
            dispatchPlayback(
                url,
                stream.httpHeaders ?? [:],
                meta,
                pendingEpisodeSubtitle,
                stream.subtitles,
                pendingEpisode,
                orderedEpisodes(for: meta),
                player,
                PlaybackCacheFileIdentity(infoHash: stream.effectiveInfoHash, fileIndex: stream.effectiveFileIdx),
                stream.filename,
                stream.videoSize,
                stream.videoHash,
                resumePos,
                startupToken,
                stream.id,
                stream.isNotPlayable
            )
            return
        }

        if preResolvedURL != nil && !isPreResolvedURLFresh {
            resetPreResolutionCandidate()
        }
        if let preURL = preResolvedURL, preResolvedMatchesPlaybackSelection(stream, meta: meta) {
            preResolvedStream = stream
            preResolvedEpisode = activeRequestedEpisode
            preResolvedEpisodeSubtitle = preResolvedEpisode.map {
                "S\($0.season) · E\($0.episode) · \($0.title)"
            } ?? ""
            let debridSaved = preResolvedDuration ?? 0
            if debridSaved > 0 {
                PlaybackStartupTiming.markDebridResolved(token: startupToken)
            }
            isStreamPickerPresented = false
            isPreparingPlayback = true
            isSmartPlaybackPending = false
            if !stream.isNotPlayable { armExternalPlayerTimeoutIfNeeded(player: player, meta: meta, url: preURL) }
            if self.startupBenchmarkToken == startupToken {
                self.startupBenchmarkToken = nil
            }
            let resumePos = pendingStreamPickerResumePosition
            pendingStreamPickerResumePosition = nil
            dispatchPlayback(
                preURL.absoluteString,
                stream.httpHeaders ?? [:],
                meta,
                pendingEpisodeSubtitle.isEmpty ? preResolvedEpisodeSubtitle : pendingEpisodeSubtitle,
                stream.subtitles,
                pendingEpisode ?? preResolvedEpisode,
                orderedEpisodes(for: meta),
                player,
                PlaybackCacheFileIdentity(infoHash: stream.effectiveInfoHash, fileIndex: stream.effectiveFileIdx),
                preResolvedFilename ?? stream.filename,
                preResolvedVideoSize ?? stream.videoSize,
                stream.videoHash,
                resumePos,
                startupToken,
                stream.id,
                stream.isNotPlayable
            )
            return
        }

        // A link resolved ahead by Settings → Connected Services → Prepare links.
        if stream.isDebridResolvable, !isResolvingDebrid,
           let prepared = preparedDebridLink(for: stream, meta: meta) {
            PlaybackStartupTiming.markDebridResolved(token: startupToken)
            isStreamPickerPresented = false
            isPreparingPlayback = true
            isSmartPlaybackPending = false
            if !stream.isNotPlayable { armExternalPlayerTimeoutIfNeeded(player: player, meta: meta, url: prepared.url) }
            if self.startupBenchmarkToken == startupToken {
                self.startupBenchmarkToken = nil
            }
            let resumePos = pendingStreamPickerResumePosition
            pendingStreamPickerResumePosition = nil
            dispatchPlayback(
                prepared.url.absoluteString,
                stream.httpHeaders ?? [:],
                meta,
                pendingEpisodeSubtitle,
                stream.subtitles,
                pendingEpisode,
                orderedEpisodes(for: meta),
                player,
                nil,
                prepared.filename ?? stream.filename,
                prepared.videoSize ?? stream.videoSize,
                stream.videoHash,
                resumePos,
                startupToken,
                stream.id,
                stream.isNotPlayable
            )
            return
        }

        guard stream.isDebridResolvable, !isResolvingDebrid else {
            isPreparingPlayback = false
            isSmartPlaybackPending = false
            return
        }
        let selectedEpisode = activeRequestedEpisode
        let season = selectedEpisode?.season
        let episode = selectedEpisode?.episode
        isResolvingDebrid = true
        isPreparingPlayback = true
        Task {
            let debridResolver = DebridResolver(store: ProfileSettings.current)
            var resolvedURL: URL? = nil
            var debridFilename: String? = nil
            var debridVideoSize: Int64? = nil
            var failureMessage: String? = nil
            var episodeMismatch = false
            if debridResolver.isChosen {
                let result = await debridResolver
                    .resolvedURL(for: stream, season: season, episode: episode)
                if case let .success(url, filename, videoSize)? = result {
                    if automated,
                       let selectedEpisode,
                       let target = streamEpisodeTarget(for: selectedEpisode, meta: meta),
                       target.match(filename: filename ?? "") == .mismatch
                            || target.match(url: url) == .mismatch {
                        episodeMismatch = true
                    } else {
                        resolvedURL = url
                        debridFilename = filename
                        debridVideoSize = videoSize
                    }
                } else {
                    failureMessage = result?.failureMessage
                }
            }

            if !episodeMismatch, resolvedURL == nil, TorrentSettings.isEnabled(), let infoHash = stream.effectiveInfoHash, !infoHash.isEmpty {
                do {
                    resolvedURL = try await TorrentEngineManager.shared.startStream(
                        infoHash: infoHash,
                        fileIdx: stream.effectiveFileIdx,
                        trackers: stream.sources,
                        filename: stream.filename
                    )
                } catch is CancellationError {
                    // Cancelled; don't overwrite any failure message or surface a false error.
                } catch {
                    print("[DetailsScreen] Torrent stream start failed: \(error)")
                    if failureMessage == nil {
                        failureMessage = error.localizedDescription
                    }
                }
            }

            await MainActor.run {
                guard PlaybackStartupTiming.isActive(token: startupToken) else { return }
                if episodeMismatch, let selectedEpisode {
                    showEpisodeMismatchAndReturnToPicker(selectedEpisode, startupToken: startupToken)
                    return
                }
                isResolvingDebrid = false
                if let url = resolvedURL {
                    PlaybackStartupTiming.markDebridResolved(token: startupToken)
                    isStreamPickerPresented = false
                    isPreparingPlayback = true
                    isSmartPlaybackPending = false
                    if !stream.isNotPlayable { armExternalPlayerTimeoutIfNeeded(player: player, meta: meta, url: url) }
                    if self.startupBenchmarkToken == startupToken {
                        self.startupBenchmarkToken = nil
                    }
                    let resumePos = pendingStreamPickerResumePosition
                    pendingStreamPickerResumePosition = nil
                    dispatchPlayback(
                        url.absoluteString,
                        stream.httpHeaders ?? [:],
                        meta,
                        pendingEpisodeSubtitle,
                        stream.subtitles,
                        pendingEpisode,
                        orderedEpisodes(for: meta),
                        player,
                        nil,
                        debridFilename ?? stream.filename,
                        debridVideoSize ?? stream.videoSize,
                        stream.videoHash,
                        resumePos,
                        startupToken,
                        stream.id,
                        stream.isNotPlayable
                    )
                } else {
                    cancelStartupRequest(token: startupToken)
                    isPreparingPlayback = false
                    isSmartPlaybackPending = false
                    streamPickerAvailabilityMessage = failureMessage
                    isStreamPickerPresented = true
                }
            }
        }
    }

    private func showEpisodeMismatchAndReturnToPicker(_ episode: NuvioVideo, startupToken: UUID) {
        cancelStartupRequest(token: startupToken)
        isResolvingDebrid = false
        isPreparingPlayback = false
        isSmartPlaybackPending = false
        streamPickerAvailabilityMessage =
            "Resolved file does not match S\(episode.season)E\(episode.episode). Choose another source."
        isStreamPickerPresented = true
    }

    private func armExternalPlayerTimeoutIfNeeded(player: ExternalPlayer?, meta: NuvioMeta, url: URL?) {
        if effectivePlayer(for: player, meta: meta, url: url) != .builtIn {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                isPreparingPlayback = false
            }
        }
    }

    private var subtitleLanguagePreferences: [String] {
        SubtitleLanguagePreferences.ordered(
            encoded: subtitleLanguages,
            primary: subtitleLanguage,
            secondary: subtitleLanguageSecondary,
            tertiary: subtitleLanguageTertiary
        )
    }

    /// The series' episodes in playback order (specials last), handed to the
    /// player so it can offer the next one. Empty for movies.
    private func orderedEpisodes(for meta: NuvioMeta) -> [NuvioVideo] {
        guard meta.isSeries else { return [] }
        return (meta.videos ?? []).sorted {
            (Self.episodeSeasonSortKey($0.season), $0.episode) < (Self.episodeSeasonSortKey($1.season), $1.episode)
        }
    }

    private static func episodeSeasonSortKey(_ season: Int) -> Int {
        season <= 0 ? Int.max : season
    }

    private func shareContent(_ meta: NuvioMeta) {
        var shareText = "Check out \(meta.name)"
        if let year = meta.year {
            shareText += " (\(year))"
        }
        shareText += "\n\n"
        if let description = meta.description {
            shareText += description
        }
        if let imdbId = meta.imdbId {
            shareText += "\n\nhttps://www.imdb.com/title/\(imdbId)"
        }

        #if !os(tvOS)
        let activityVC = UIActivityViewController(
            activityItems: [shareText],
            applicationActivities: nil
        )

        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let rootVC = windowScene.windows.first?.rootViewController {
            rootVC.present(activityVC, animated: true)
        }
        #endif
    }

    private func openTrailer(for meta: NuvioMeta, resumeFrom: Double? = nil) {
        Task {
            let sourceMode = TrailerSettings.sourceMode()
            if let source = await YouTubeTrailerResolver.shared.resolve(for: meta) {
                _ = TrailerPlaybackDiagnostics.shared.recordResolution(
                    meta: meta,
                    context: "Fullscreen Player",
                    source: source
                )
                await MainActor.run {
                    dispatchPlayback(source.videoUrl, source.requestHeaders, meta, PlaybackMarkers.trailerSubtitle, [], nil, [], nil, nil, nil, nil, nil, resumeFrom, nil, nil, false)
                }
            } else if sourceMode.allowsYouTubeFallback,
                      let ytId = await preferredTrailerYouTubeId(for: meta) {
                let youtubeUrl = "https://www.youtube.com/watch?v=\(ytId)"
                let fallbackSource = TrailerPlaybackSource(
                    videoUrl: youtubeUrl,
                    qualityLabel: "YouTube",
                    providerKind: .youtube,
                    providerName: "YouTube (Watch URL)",
                    youtubeVideoId: ytId
                )
                _ = TrailerPlaybackDiagnostics.shared.recordResolution(
                    meta: meta,
                    context: "Fullscreen Player",
                    source: fallbackSource
                )
                await MainActor.run {
                    dispatchPlayback(youtubeUrl, [:], meta, PlaybackMarkers.trailerSubtitle, [], nil, [], nil, nil, nil, nil, nil, resumeFrom, nil, nil, false)
                }
            } else {
                _ = TrailerPlaybackDiagnostics.shared.recordResolution(
                    meta: meta,
                    context: "Fullscreen Player",
                    source: nil
                )
            }
        }
    }

    private func preferredTrailerYouTubeId(for meta: NuvioMeta) async -> String? {
        await YouTubeTrailerResolver.preferredTrailerYouTubeId(for: meta)
    }
}

actor YouTubeTrailerResolver {
    static let shared = YouTubeTrailerResolver()
    private var trailerIdCache: [String: String] = [:]
    private var trailerIdFailureDates: [String: Date] = [:]
    private var trailerioCache: [String: TrailerPlaybackSource] = [:]
    private var imdbTrailerCache: [String: TrailerPlaybackSource] = [:]
    private var imdbTrailerFailureDates: [String: Date] = [:]

    private let sourceModeProvider: () -> TrailerSourceMode
    private let preferredLanguageProvider: () -> String
    private let configurationIdentityProvider: () -> String
    private let trailerYouTubeIdProvider: ((NuvioMeta, String) async -> String?)?
    private let refreshedTrailerIdsProvider: ((NuvioMeta) async -> [String]?)?
    private let trailerioProvider: ((String, Bool) async -> TrailerPlaybackSource?)?
    private let imdbTrailerProvider: ((String) async -> TrailerPlaybackSource?)?
    private let youtubeSourceProvider: ((String, String?, String?, Bool) async -> TrailerPlaybackSource?)?
    private let aniListIMDbIDProvider: ((NuvioMeta) async -> String?)?

    init(
        sourceModeProvider: @escaping () -> TrailerSourceMode = { TrailerSettings.sourceMode() },
        preferredLanguageProvider: @escaping () -> String = { TrailerSettings.resolvedLanguage() },
        configurationIdentityProvider: @escaping () -> String = { TmdbDetailsService.trailerResolutionConfigurationIdentity },
        trailerYouTubeIdProvider: ((NuvioMeta, String) async -> String?)? = nil,
        refreshedTrailerIdsProvider: ((NuvioMeta) async -> [String]?)? = nil,
        trailerioProvider: ((String, Bool) async -> TrailerPlaybackSource?)? = nil,
        imdbTrailerProvider: ((String) async -> TrailerPlaybackSource?)? = nil,
        youtubeSourceProvider: ((String, String?, String?, Bool) async -> TrailerPlaybackSource?)? = nil,
        aniListIMDbIDProvider: ((NuvioMeta) async -> String?)? = nil,
        session: URLSession? = nil
    ) {
        self.sourceModeProvider = sourceModeProvider
        self.preferredLanguageProvider = preferredLanguageProvider
        self.configurationIdentityProvider = configurationIdentityProvider
        self.trailerYouTubeIdProvider = trailerYouTubeIdProvider
        self.refreshedTrailerIdsProvider = refreshedTrailerIdsProvider
        self.trailerioProvider = trailerioProvider
        self.imdbTrailerProvider = imdbTrailerProvider
        self.youtubeSourceProvider = youtubeSourceProvider
        self.aniListIMDbIDProvider = aniListIMDbIDProvider
        self.session = session ?? Self.defaultSession
    }

    private struct TrailerioResponse: Decodable {
        struct Meta: Decodable {
            struct Link: Decodable {
                let trailers: String?
                let provider: String?
            }
            let id: String?
            let links: [Link]?
        }
        let meta: Meta?
    }

    private func scoreTrailerioLink(_ provider: String, url: String) -> Int {
        let p = provider.lowercased()
        let words = Set(p.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        var score = 0
        if p.contains("rotten tomatoes") || p.contains("fandango") {
            score += 1200
        } else if p.contains("plex") {
            score += 1100
        } else if p.contains("apple tv") {
            score += 900
        } else if p.contains("mubi") {
            score += 700
        } else if p.contains("imdb") {
            score += 500
        }

        if words.contains("4k") || words.contains("uhd") || p.contains("2160") {
            score += 800
        } else if p.contains("1440") || words.contains("2k") {
            score += 600
        } else if p.contains("1080") || words.contains("fhd") {
            score += 400
        } else if p.contains("720") {
            score += 200
        }

        if words.contains("dv") || p.contains("dolby vision") {
            score += 80
        } else if words.contains(where: { $0.hasPrefix("hdr") }) {
            score += 40
        }

        if words.contains("atmos") || p.contains("5.1") || p.contains("7.1") {
            score += 50
        }

        let u = (URL(string: url)?.path ?? url).lowercased()
        if u.contains(".mp4") || u.contains(".m4v") {
            score += 200
        } else if u.contains(".m3u8") {
            score += 100
        }

        return score
    }

    func resolveAddonTrailerStreams(for meta: NuvioMeta) -> TrailerPlaybackSource? {
        guard let streams = meta.trailerStreams, !streams.isEmpty else { return nil }
        let valid = streams.enumerated().compactMap { index, stream -> (index: Int, stream: NuvioTrailerStream, score: Int)? in
            let rawUrl = stream.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = URL(string: rawUrl),
                  let scheme = parsed.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  !Self.isYouTubePageURL(parsed) else {
                return nil
            }
            return (index: index, stream: stream, score: scoreTrailerioLink(stream.scoreLabel, url: rawUrl))
        }
        guard let best = valid.sorted(by: { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }).first else {
            return nil
        }

        let label = best.stream.displayLabel
        return TrailerPlaybackSource(
            videoUrl: best.stream.url.trimmingCharacters(in: .whitespacesAndNewlines),
            audioUrl: nil,
            requestHeaders: best.stream.requestHeaders ?? [:],
            qualityLabel: label,
            diagnostics: "TRAILER: \(label) [Addon trailerStreams]",
            providerKind: .addonTrailerStreams,
            providerName: label
        )
    }

    func resolveTrailerio(imdbId: String, isSeries: Bool) async -> TrailerPlaybackSource? {
        let cleanImdb = NuvioMeta.canonicalImdbID(from: imdbId) ?? imdbId
        guard cleanImdb.hasPrefix("tt") else { return nil }

        if let cached = trailerioCache[cleanImdb] {
            return cached
        }

        let mediaType = isSeries ? "series" : "movie"
        guard let url = URL(string: "https://trailerio.cc/meta/\(mediaType)/\(cleanImdb).json") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue("NuvioTV/1.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TrailerioResponse.self, from: data),
              let links = decoded.meta?.links, !links.isEmpty else {
            return nil
        }

        let validLinks = links.enumerated().compactMap { index, link -> (index: Int, url: String, provider: String)? in
            guard let rawUrl = link.trailers?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawUrl.isEmpty,
                  rawUrl.hasPrefix("http://") || rawUrl.hasPrefix("https://") else {
                return nil
            }
            return (index: index, url: rawUrl, provider: link.provider ?? "1080p")
        }

        guard !validLinks.isEmpty else { return nil }

        let sorted = validLinks.sorted {
            let lhsScore = scoreTrailerioLink($0.provider, url: $0.url)
            let rhsScore = scoreTrailerioLink($1.provider, url: $1.url)
            if lhsScore != rhsScore { return lhsScore > rhsScore }
            return $0.index < $1.index
        }
        guard let best = sorted.first else { return nil }

        let source = TrailerPlaybackSource(
            videoUrl: best.url,
            audioUrl: nil,
            requestHeaders: [:],
            qualityLabel: best.provider,
            diagnostics: "TRAILER: \(best.provider) [Trailerio 1080p]",
            providerKind: .trailerio,
            providerName: best.provider
        )
        trailerioCache[cleanImdb] = source
        return source
    }

    private struct ImdbGraphQLResponse: Decodable {
        struct DataNode: Decodable {
            struct TitleNode: Decodable {
                struct VideoNode: Decodable {
                    struct NameNode: Decodable {
                        let value: String?
                    }
                    struct PlaybackURL: Decodable {
                        let url: String?
                        let videoMimeType: String?
                        let videoDefinition: String?
                    }
                    let id: String?
                    let name: NameNode?
                    let playbackURLs: [PlaybackURL]?
                }
                struct PrimaryVideosNode: Decodable {
                    struct Edge: Decodable {
                        let node: VideoNode?
                    }
                    let edges: [Edge]?
                }
                let id: String?
                let latestTrailer: VideoNode?
                let primaryVideos: PrimaryVideosNode?
            }
            let title: TitleNode?
        }
        let data: DataNode?
    }

    private func scoreImdbDefinition(_ def: String, mime: String) -> Int {
        switch def {
        case "DEF_1080p": return 1000
        case "DEF_720p": return 800
        case "DEF_AUTO": return 700
        case "DEF_480p": return 400
        case "DEF_SD": return 300
        default:
            if mime.lowercased().contains("mp4") { return 250 }
            return 200
        }
    }

    static func scoreImdbVideoName(_ name: String, preferredLanguage: String) -> Int {
        let lower = name.lowercased()

        // Filter out vertical / social aspect ratio promos completely
        if lower.contains("vertical") || lower.contains("tiktok") || lower.contains("reels") || lower.contains("short") {
            return -10000
        }

        var score = 0

        // Deprioritize non-trailer material (interviews, clips, featurettes)
        if lower.contains("interview") || lower.contains("behind the scenes") || lower.contains("featurette") || lower.contains("b-roll") {
            score -= 3000
        }

        let langPrefix = TmdbMetadataLanguage.normalized(preferredLanguage)
            .split(separator: "-").first.map(String.init)?.lowercased() ?? "en"

        let languageKeywords: [String: [String]] = [
            "en": ["english", "en trailer", "us trailer", "uk trailer"],
            "fr": ["french", "français", "francais"],
            "de": ["german", "deutsch"],
            "es": ["spanish", "español", "espanol", "castellano", "latin america"],
            "it": ["italian", "italiano"],
            "pt": ["portuguese", "português", "brasil"],
            "ja": ["japanese", "nihongo"],
            "nl": ["dutch", "nederlands"],
            "ru": ["russian"],
            "zh": ["chinese", "mandarin"]
        ]

        var matchesPreferred = false
        var matchesOther = false

        if let preferredList = languageKeywords[langPrefix] {
            for kw in preferredList {
                if lower.contains(kw) {
                    matchesPreferred = true
                    break
                }
            }
        }

        for (code, list) in languageKeywords where code != langPrefix {
            for kw in list {
                if lower.contains(kw) {
                    matchesOther = true
                    break
                }
            }
            if matchesOther { break }
        }

        if matchesPreferred {
            score += 1000
        } else if matchesOther {
            // Strongly penalize other languages (e.g. French/German for English user)
            score -= 2000
        }

        // Subtitled penalty for foreign titles if not preferred language
        if (lower.contains("subtitled") || lower.contains("subbed")) && !matchesPreferred {
            score -= 500
        }

        // Prefer full official trailers
        if lower.contains("official trailer") || lower.contains("main trailer") {
            score += 600
        } else if lower.contains("official") && lower.contains("trailer") {
            score += 500
        } else if lower.contains("trailer") {
            score += 300
        } else if lower.contains("teaser") {
            score += 100
        }

        return score
    }

    func resolveImdbTrailer(imdbId: String, preferredLanguage: String? = nil) async -> TrailerPlaybackSource? {
        let cleanImdb = NuvioMeta.canonicalImdbID(from: imdbId) ?? imdbId
        guard cleanImdb.hasPrefix("tt") else { return nil }

        let language = preferredLanguage ?? preferredLanguageProvider()
        let cacheKey = "\(cleanImdb)|\(language)"

        if let cached = imdbTrailerCache[cacheKey] {
            return cached
        }
        if let failedAt = imdbTrailerFailureDates[cacheKey],
           Date().timeIntervalSince(failedAt) < 300 {
            return nil
        }

        guard let url = URL(string: "https://graphql.prod.api.imdb.a2z.com/") else {
            return nil
        }

        let query = """
        query TitleTrailer($const: ID!) {
          title(id: $const) {
            id
            latestTrailer {
              id
              name { value }
              playbackURLs {
                url
                videoMimeType
                videoDefinition
              }
            }
            primaryVideos(first: 10) {
              edges {
                node {
                  id
                  name { value }
                  playbackURLs {
                    url
                    videoMimeType
                    videoDefinition
                  }
                }
              }
            }
          }
        }
        """

        let payload: [String: Any] = [
            "query": query,
            "variables": ["const": cleanImdb]
        ]

        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.imdb.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.imdb.com/", forHTTPHeaderField: "Referer")
        request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(ImdbGraphQLResponse.self, from: data) else {
            guard !Task.isCancelled else { return nil }
            imdbTrailerFailureDates[cacheKey] = Date()
            return nil
        }

        let titleNode = decoded.data?.title
        var candidateVideos: [ImdbGraphQLResponse.DataNode.TitleNode.VideoNode] = []
        if let latest = titleNode?.latestTrailer {
            candidateVideos.append(latest)
        }
        if let edges = titleNode?.primaryVideos?.edges {
            for edge in edges {
                if let node = edge.node, !candidateVideos.contains(where: { $0.id == node.id }) {
                    candidateVideos.append(node)
                }
            }
        }

        let scoredCandidates = candidateVideos
            .filter { !($0.playbackURLs?.isEmpty ?? true) }
            .map { (video: $0, score: Self.scoreImdbVideoName($0.name?.value ?? "", preferredLanguage: language)) }
            .filter { $0.score > -5000 }
            .sorted { $0.score > $1.score }

        let video = scoredCandidates.first?.video
            ?? candidateVideos.first(where: { !($0.playbackURLs?.isEmpty ?? true) && !($0.name?.value?.lowercased().contains("vertical") ?? false) })
            ?? candidateVideos.first(where: { !($0.playbackURLs?.isEmpty ?? true) })

        guard let videoNode = video,
              let playbackURLs = videoNode.playbackURLs,
              !playbackURLs.isEmpty else {
            imdbTrailerFailureDates[cacheKey] = Date()
            return nil
        }

        let validURLs = playbackURLs.compactMap { p -> (url: String, def: String, mime: String)? in
            guard let rawUrl = p.url?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawUrl.isEmpty,
                  rawUrl.hasPrefix("http://") || rawUrl.hasPrefix("https://") else {
                return nil
            }
            return (url: rawUrl, def: p.videoDefinition ?? "", mime: p.videoMimeType ?? "")
        }

        guard !validURLs.isEmpty else {
            imdbTrailerFailureDates[cacheKey] = Date()
            return nil
        }

        let sorted = validURLs.sorted { a, b in
            scoreImdbDefinition(a.def, mime: a.mime) > scoreImdbDefinition(b.def, mime: b.mime)
        }

        guard let best = sorted.first else {
            imdbTrailerFailureDates[cacheKey] = Date()
            return nil
        }

        let label: String
        if best.def == "DEF_1080p" {
            label = "1080p (IMDb)"
        } else if best.def == "DEF_720p" {
            label = "720p (IMDb)"
        } else if best.def == "DEF_AUTO" {
            label = "1080p (IMDb HLS)"
        } else if best.def == "DEF_480p" {
            label = "480p (IMDb)"
        } else {
            label = "IMDb"
        }

        let trailerName = videoNode.name?.value ?? "Trailer"
        let diag = "TRAILER: \(label) [IMDb] \"\(trailerName)\""

        let source = TrailerPlaybackSource(
            videoUrl: best.url,
            audioUrl: nil,
            requestHeaders: ["User-Agent": Self.defaultUserAgent],
            qualityLabel: label,
            diagnostics: diag,
            providerKind: .imdb,
            providerName: "\(label) · \(trailerName)"
        )

        imdbTrailerCache[cacheKey] = source
        imdbTrailerFailureDates.removeValue(forKey: cacheKey)
        return source
    }

    private func resolveImdbTrailer(for meta: NuvioMeta) async -> TrailerPlaybackSource? {
        guard let imdbId = meta.imdbId ?? NuvioMeta.canonicalImdbID(from: meta.id) else {
            return nil
        }
        if let imdbTrailerProvider {
            return await imdbTrailerProvider(imdbId)
        }
        return await resolveImdbTrailer(imdbId: imdbId)
    }

    func resolve(for meta: NuvioMeta) async -> TrailerPlaybackSource? {
        await TmdbDetailsService.withRequestContext {
            await self.resolveForCurrentContext(meta, preview: false)
        }
    }

    func resolvePreview(for meta: NuvioMeta) async -> TrailerPlaybackSource? {
        await TmdbDetailsService.withRequestContext {
            await self.resolveForCurrentContext(meta, preview: true)
        }
    }

    static func preferredTrailerYouTubeId(for meta: NuvioMeta) async -> String? {
        await shared.preferredTrailerYouTubeId(for: meta)
    }

    func preferredTrailerYouTubeId(for meta: NuvioMeta) async -> String? {
        await TmdbDetailsService.withRequestContext {
            await self.preferredTrailerYouTubeIdInCurrentContext(for: meta)
        }
    }

    /// `language` overrides the trailer language setting, for the English fallback.
    private func preferredTrailerYouTubeIdInCurrentContext(
        for meta: NuvioMeta,
        language languageOverride: String? = nil
    ) async -> String? {
        guard meta.supportsTrailerLookup else { return nil }
        let mediaType = meta.isSeries ? "tv" : "movie"
        let language = TmdbMetadataLanguage.normalized(languageOverride ?? preferredLanguageProvider())
        let cacheKey = [
            meta.id,
            String(meta.tmdbId ?? 0),
            mediaType,
            language,
            configurationIdentityProvider()
        ].joined(separator: "|")
        if let cached = trailerIdCache[cacheKey] {
            if !cached.isEmpty { return cached }
            if let failedAt = trailerIdFailureDates[cacheKey],
               Date().timeIntervalSince(failedAt) < 300 {
                return nil
            }
            trailerIdCache.removeValue(forKey: cacheKey)
            trailerIdFailureDates.removeValue(forKey: cacheKey)
        }

        var resolvedId: String? = nil

        // TMDB applies the selected metadata language and its own English
        // fallback, so prefer it to untagged catalog trailer IDs.
        let tmdbTrailerId: String?
        if let trailerYouTubeIdProvider {
            tmdbTrailerId = await trailerYouTubeIdProvider(meta, language)
        } else {
            tmdbTrailerId = await TmdbDetailsService.fetchTrailerYouTubeId(for: meta, language: language)
        }
        if let ytId = tmdbTrailerId,
           Self.isYouTubeVideoId(ytId.trimmingCharacters(in: .whitespacesAndNewlines)) {
            resolvedId = ytId.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let ytId = meta.trailerYtIds?
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { Self.isYouTubeVideoId($0) }) {
            resolvedId = ytId
        } else {
            let refreshedTrailerIds: [String]?
            if let refreshedTrailerIdsProvider {
                refreshedTrailerIds = await refreshedTrailerIdsProvider(meta)
            } else if let refreshed = try? await CinemetaCatalogRepository().getMetadata(
                id: meta.id,
                type: meta.type
            ) {
                refreshedTrailerIds = refreshed.trailerYtIds
            } else {
                refreshedTrailerIds = nil
            }
            resolvedId = refreshedTrailerIds?
                .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { Self.isYouTubeVideoId($0) })
        }

        guard !Task.isCancelled else { return nil }
        // An older failed lookup must not replace a concurrent success.
        if resolvedId == nil, let cached = trailerIdCache[cacheKey], !cached.isEmpty {
            return cached
        }
        trailerIdCache[cacheKey] = resolvedId ?? ""
        if resolvedId == nil {
            trailerIdFailureDates[cacheKey] = Date()
        } else {
            trailerIdFailureDates.removeValue(forKey: cacheKey)
        }
        return resolvedId
    }

    private func resolveForCurrentContext(
        _ meta: NuvioMeta,
        preview: Bool
    ) async -> TrailerPlaybackSource? {
        guard meta.supportsTrailerLookup else { return nil }
        let mode = sourceModeProvider()

        switch mode {
        case .trailerioOnly:
            if AnimeSource.isAnimeTitleID(meta.id) {
                return await resolveAniListDirectTrailer(meta, includeIMDb: false)
            }
            return await resolveTrailerio(for: meta)

        case .directOnly:
            if let source = resolveAddonTrailerStreams(for: meta) {
                return source
            }
            if AnimeSource.isAnimeTitleID(meta.id) {
                return await resolveAniListDirectTrailer(meta, includeIMDb: true)
            }
            if let source = await resolveTrailerio(for: meta) {
                return source
            }
            return await resolveImdbTrailer(for: meta)

        case .youtubeOnly:
            if AnimeSource.isAnimeTitleID(meta.id) {
                if let ytId = meta.trailerYtIds?
                    .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                    .first(where: { Self.isYouTubeVideoId($0) }),
                   let source = await youtubeSource(ytId, meta: meta, preview: preview) {
                    return source
                }
                return nil
            }
            if let ytId = await preferredTrailerYouTubeIdInCurrentContext(for: meta),
               let source = await youtubeSource(ytId, meta: meta, preview: preview) {
                guard source.isBelowHD, !isEnglishTrailerLanguage else { return source }
                return await englishHDTrailer(for: meta, besides: ytId, preview: preview, includeDirect: false)
                    ?? source
            }
            return nil

        case .auto:
            // Prefer explicit direct trailerStreams supplied by the configured metadata addon
            // (e.g. AIOMetadata + Trailerio) over untagged or localized YouTube fallbacks.
            if let source = resolveAddonTrailerStreams(for: meta) {
                return source
            }

            if AnimeSource.isAnimeTitleID(meta.id) {
                return await resolveAniListTrailer(meta, preview: preview)
            }

            let isEnglish = isEnglishTrailerLanguage

            // 1. Try Trailerio if English (direct 1080p CDN streams from Apple TV, Rotten Tomatoes, Plex)
            if isEnglish, let source = await resolveTrailerio(for: meta) {
                return source
            }

            // 2. Keep the English IMDb fast path; non-English previews should try localized TMDB / YouTube first.
            if isEnglish, let source = await resolveImdbTrailer(for: meta) {
                return source
            }

            // 3. Fall back to TMDB / YouTube (allows localized trailers for non-English fullscreen playback)
            if let ytId = await preferredTrailerYouTubeIdInCurrentContext(for: meta),
               let source = await youtubeSource(ytId, meta: meta, preview: preview) {
                guard source.isBelowHD, !isEnglish else { return source }
                return await englishHDTrailer(for: meta, besides: ytId, preview: preview, includeDirect: true)
                    ?? source
            }

            // 4. Fallback for non-English if YouTube failed: try IMDb high-res, then Trailerio
            if let source = await resolveImdbTrailer(for: meta) {
                return source
            }

            // The YouTube ID may be present while its stream is unavailable. Keep
            // Trailerio as a fallback for both language paths in that case.
            return isEnglish ? nil : await resolveTrailerio(for: meta)
        }
    }

    private var isEnglishTrailerLanguage: Bool {
        TmdbMetadataLanguage.normalized(preferredLanguageProvider())
            .split(separator: "-").first?.lowercased() == "en"
    }

    /// The English trailer in HD, in place of a localized YouTube trailer that tops out below
    /// 720p (often a dub uploaded in SD): Trailerio's and IMDb's when `includeDirect`, then the
    /// English YouTube trailer (unless it is the same video, `localizedId`) if it reaches 720p.
    /// Nil when none does, so the caller keeps the localized trailer.
    private func englishHDTrailer(
        for meta: NuvioMeta,
        besides localizedId: String,
        preview: Bool,
        includeDirect: Bool
    ) async -> TrailerPlaybackSource? {
        if includeDirect {
            if let source = await resolveTrailerio(for: meta) { return source }
            guard !Task.isCancelled else { return nil }
            if let source = await resolveImdbTrailer(for: meta) { return source }
        }
        guard !Task.isCancelled,
              let ytId = await preferredTrailerYouTubeIdInCurrentContext(for: meta, language: "en-US"),
              ytId != localizedId,
              let source = await youtubeSource(ytId, meta: meta, preview: preview),
              !source.isBelowHD else { return nil }
        return source
    }

    private func youtubeSource(_ ytId: String, meta: NuvioMeta, preview: Bool) async -> TrailerPlaybackSource? {
        let source: TrailerPlaybackSource?
        if let youtubeSourceProvider {
            source = await youtubeSourceProvider(ytId, meta.name, meta.year.map(String.init), preview)
        } else if preview {
            source = await resolvePreview(youtubeVideoId: ytId, title: meta.name, year: meta.year.map(String.init))
        } else {
            source = await resolve(youtubeVideoId: ytId, title: meta.name, year: meta.year.map(String.init))
        }
        return source?.withYouTubeMetadata(videoId: ytId)
    }

    /// An AniList title: its own trailer on YouTube first, in any language, as it is the
    /// season's own. Without one, or when YouTube won't play it, Trailerio's and then IMDb's,
    /// by the IMDb id ani.zip or arm-server gives; for a later season those may be the series'
    /// or its first season's, which beats no trailer. The IMDb id is used for this only: the
    /// title keeps its AniList id for streams and ratings.
    private func resolveAniListTrailer(_ meta: NuvioMeta, preview: Bool) async -> TrailerPlaybackSource? {
        if let ytId = meta.trailerYtIds?
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { Self.isYouTubeVideoId($0) }),
           let source = await youtubeSource(ytId, meta: meta, preview: preview) {
            return source
        }
        guard !Task.isCancelled else { return nil }
        return await resolveAniListDirectTrailer(meta, includeIMDb: true)
    }

    private func resolveAniListDirectTrailer(_ meta: NuvioMeta, includeIMDb: Bool) async -> TrailerPlaybackSource? {
        let imdbID: String?
        if let aniListIMDbIDProvider {
            imdbID = await aniListIMDbIDProvider(meta)
        } else {
            imdbID = await AniListService.trailerIMDbID(metaID: meta.id)
        }
        guard let imdbID, !Task.isCancelled else { return nil }
        let trailerio: TrailerPlaybackSource?
        if let trailerioProvider {
            trailerio = await trailerioProvider(imdbID, meta.isSeries)
        } else {
            trailerio = await resolveTrailerio(imdbId: imdbID, isSeries: meta.isSeries)
        }
        if let trailerio { return trailerio }
        guard includeIMDb, !Task.isCancelled else { return nil }
        if let imdbTrailerProvider {
            return await imdbTrailerProvider(imdbID)
        }
        return await resolveImdbTrailer(imdbId: imdbID)
    }

    private func resolveTrailerio(for meta: NuvioMeta) async -> TrailerPlaybackSource? {
        guard let imdbId = meta.imdbId ?? NuvioMeta.canonicalImdbID(from: meta.id) else {
            return nil
        }
        if let trailerioProvider {
            return await trailerioProvider(imdbId, meta.isSeries)
        }
        return await resolveTrailerio(imdbId: imdbId, isSeries: meta.isSeries)
    }
    private struct Client {
        let key: String
        let id: String
        let version: String
        let userAgent: String
        let context: [String: Any]
        let priority: Int
    }

    private struct WatchConfig {
        let apiKey: String
        let visitorData: String?
        let fetchedAt: Date
    }

    private struct StreamCandidate {
        let clientKey: String
        let url: String
        let height: Int
        let score: Double
        let hasN: Bool
        let ext: String
        let priority: Int
    }

    private struct HlsCandidate {
        let manifestUrl: String
        let clientKey: String
        let height: Int
        let bandwidth: Int
        let priority: Int
    }

    private struct TrailerBackendResponse: Decodable {
        let url: String?
        let videoUrl: String?
        let streamUrl: String?
        let hls: String?
        let hlsUrl: String?
        let quality: String?
        let resolution: String?

        var effectiveUrl: String? {
            url ?? videoUrl ?? streamUrl ?? hls ?? hlsUrl
        }
    }

    private static let defaultUserAgent =
        "Mozilla/5.0 (AppleTV; CPU OS 17_0 like Mac OS X) AppleWebKit/605.1.15 " +
        "(KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    private static let fallbackApiKey = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"
    private static let configTTL: TimeInterval = 3 * 60 * 60
    /// How long a config without a visitor ID is kept before the next attempt asks for one again.
    private static let configWithoutVisitorTTL: TimeInterval = 10 * 60
    private static let resolverBaseKey = "nuvio.tv.settings.playback.trailerResolverBaseURL"
    private static let embeddedPlayerOrigin = "https://nuvioapp.space/"
    private static let probeTimeout: TimeInterval = 3
    private static let attemptBudget: TimeInterval = 12

    /// YouTube's visionOS client gets an HLS manifest (H.264 and VP9 up to 1080p, audio
    /// muxed in) that AVPlayer plays in full. It needs a visitor ID, or YouTube answers
    /// LOGIN_REQUIRED. The mobile clients below only get DASH formats now, whose URLs
    /// answer 403 past the first few megabytes without a PO token.
    private static let visionOSClient = Client(
        key: "visionos",
        id: "101",
        version: "1.02",
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 " +
            "(KHTML, like Gecko) Version/26.0 Safari/605.1.15",
        context: [
            "clientName": "VISIONOS",
            "clientVersion": "1.02",
            "deviceMake": "Apple",
            "deviceModel": "RealityDevice17,1",
            "osName": "visionOS",
            "osVersion": "26.5.23O471",
            "hl": "en",
            "gl": "US"
        ],
        priority: 0
    )

    private static let clients: [Client] = [
        visionOSClient,
        Client(
            key: "ios",
            id: "5",
            version: "20.10.1",
            userAgent: "com.google.ios.youtube/20.10.1 (iPhone16,2; U; CPU iOS 17_4 like Mac OS X)",
            context: [
                "clientName": "IOS",
                "clientVersion": "20.10.1",
                "deviceModel": "iPhone16,2",
                "osName": "iPhone",
                "osVersion": "17.4.0.21E219",
                "platform": "MOBILE",
                "hl": "en",
                "gl": "US"
            ],
            priority: 1
        ),
        Client(
            key: "android",
            id: "3",
            version: "20.10.35",
            userAgent: "com.google.android.youtube/20.10.35 (Linux; U; Android 14; en_US) gzip",
            context: [
                "clientName": "ANDROID",
                "clientVersion": "20.10.35",
                "osName": "Android",
                "osVersion": "14",
                "platform": "MOBILE",
                "androidSdkVersion": 34,
                "hl": "en",
                "gl": "US"
            ],
            priority: 2
        ),
        Client(
            key: "android_vr",
            id: "28",
            version: "1.56.21",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.56.21 (Linux; U; Android 12; en_US; Quest 3; Build/SQ3A.220605.009.A1) gzip",
            context: [
                "clientName": "ANDROID_VR",
                "clientVersion": "1.56.21",
                "deviceMake": "Oculus",
                "deviceModel": "Quest 3",
                "osName": "Android",
                "osVersion": "12",
                "platform": "MOBILE",
                "androidSdkVersion": 32,
                "hl": "en",
                "gl": "US"
            ],
            priority: 3
        )
    ]

    private var cachedConfig: WatchConfig?
    private var previewCache: [String: (source: TrailerPlaybackSource, date: Date)] = [:]
    private var probeResults: [String: Bool] = [:]
    private enum AttemptContext {
        @TaskLocal static var startedAt: Date?
    }
    private let session: URLSession
    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpAdditionalHeaders = [
            "Accept-Language": "en-US,en;q=0.9"
        ]
        return URLSession(configuration: configuration)
    }()

    private let probeSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 3
        return URLSession(configuration: configuration)
    }()

    func resolve(youtubeVideoId: String, title: String?, year: String?) async -> TrailerPlaybackSource? {
        guard Self.isYouTubeVideoId(youtubeVideoId) else { return nil }

        let youtubeUrl = "https://www.youtube.com/watch?v=\(youtubeVideoId)"
        if let source = await resolveWithBackend(
            videoId: youtubeVideoId,
            youtubeUrl: youtubeUrl,
            title: title,
            year: year
        ) {
            return source
        }

        // Full player supports adaptive streams (1080p and 720p)
        if let source = await resolveWithInnertube(
            videoId: youtubeVideoId,
            forceRefreshConfig: false,
            preferIntegratedStream: false
        ) {
            return source
        }

        guard !Task.isCancelled else { return nil }
        cachedConfig = nil

        // Retry with refreshed config
        if let source = await resolveWithInnertube(
            videoId: youtubeVideoId,
            forceRefreshConfig: true,
            preferIntegratedStream: false
        ) {
            return source
        }

        return nil
    }

    /// Returns an integrated trailer preview stream and the headers required by its
    /// originating YouTube client.
    func resolvePreview(youtubeVideoId: String, title: String?, year: String?) async -> TrailerPlaybackSource? {
        guard Self.isYouTubeVideoId(youtubeVideoId) else { return nil }

        if let cached = previewCache[youtubeVideoId], Date().timeIntervalSince(cached.date) < 1800 {
            return cached.source
        }

        let youtubeUrl = "https://www.youtube.com/watch?v=\(youtubeVideoId)"
        if let source = await resolveWithBackend(
            videoId: youtubeVideoId,
            youtubeUrl: youtubeUrl,
            title: title,
            year: year
        ) {
            previewCache[youtubeVideoId] = (source, Date())
            return source
        }

        if let source = await resolveWithInnertube(
            videoId: youtubeVideoId,
            forceRefreshConfig: false,
            preferIntegratedStream: true
        ) {
            previewCache[youtubeVideoId] = (source, Date())
            return source
        }

        guard !Task.isCancelled else { return nil }
        cachedConfig = nil
        if let source = await resolveWithInnertube(
            videoId: youtubeVideoId,
            forceRefreshConfig: true,
            preferIntegratedStream: true
        ) {
            previewCache[youtubeVideoId] = (source, Date())
            return source
        }

        return nil
    }

    private func resolveWithInnertube(
        videoId: String,
        forceRefreshConfig: Bool,
        preferIntegratedStream: Bool = false
    ) async -> TrailerPlaybackSource? {
        await AttemptContext.$startedAt.withValue(Date()) {
            await resolveInnertubeAttempt(
                videoId: videoId,
                forceRefreshConfig: forceRefreshConfig,
                preferIntegratedStream: preferIntegratedStream
            )
        }
    }

    private func resolveInnertubeAttempt(
        videoId: String,
        forceRefreshConfig: Bool,
        preferIntegratedStream: Bool
    ) async -> TrailerPlaybackSource? {
        guard !Task.isCancelled else { return nil }
        probeResults.removeAll(keepingCapacity: true)
        guard let config = try? await watchConfig(forceRefresh: forceRefreshConfig),
              canContinueAttempt else { return nil }
        var hlsCandidates: [HlsCandidate] = []
        var progressive: [StreamCandidate] = []
        var adaptiveVideo: [StreamCandidate] = []
        var adaptiveAudio: [StreamCandidate] = []
        var captions: [NuvioSubtitle] = []
        var autoGeneratedCaptions: [NuvioSubtitle] = []
        var visitorData = config.visitorData

        for client in Self.clients {
            guard canContinueAttempt else { return nil }
            guard var playerResponse = try? await fetchPlayerResponse(
                apiKey: config.apiKey,
                videoId: videoId,
                client: client,
                visitorData: visitorData
            ) else {
                guard canContinueAttempt else { return nil }
                continue
            }
            guard canContinueAttempt else { return nil }

            // Without a visitor ID YouTube refuses the visionOS client, but its answer carries
            // one: keep it for this attempt and the next ones, and ask this client again.
            if visitorData == nil, let issued = Self.visitorData(in: playerResponse) {
                visitorData = issued
                cachedConfig = WatchConfig(apiKey: config.apiKey, visitorData: issued, fetchedAt: Date())
                if stringValue(mapValue(playerResponse, key: "playabilityStatus"), key: "status") != "OK",
                   let retried = try? await fetchPlayerResponse(
                       apiKey: config.apiKey,
                       videoId: videoId,
                       client: client,
                       visitorData: issued
                   ) {
                    playerResponse = retried
                }
                guard canContinueAttempt else { return nil }
            }

            if let status = stringValue(mapValue(playerResponse, key: "playabilityStatus"), key: "status"),
               status != "OK" {
                continue
            }

            // Every client lists the same tracks; the first one that has them is kept.
            if captions.isEmpty {
                captions = Self.youtubeCaptions(in: playerResponse)
                autoGeneratedCaptions = Self.youtubeCaptions(in: playerResponse, autoGeneratedOnly: true)
            }

            guard let streamingData = mapValue(playerResponse, key: "streamingData") else { continue }

            if let manifestUrl = stringValue(streamingData, key: "hlsManifestUrl") {
                do {
                    let candidate = try await hlsCandidate(
                        manifestUrl: manifestUrl,
                        client: client,
                        includeReferer: false
                    )
                    hlsCandidates.append(candidate)
                } catch {
                }
            }
            guard canContinueAttempt else { return nil }

            for format in listMapValue(streamingData, key: "formats") {
                guard let url = stringValue(format, key: "url") else { continue }
                let mimeType = stringValue(format, key: "mimeType") ?? ""
                guard mimeType.contains("video/") else { continue }

                let height = Int(numberValue(format, key: "height") ?? Double(parseQualityLabel(stringValue(format, key: "qualityLabel")) ?? 0))
                let fps = Int(numberValue(format, key: "fps") ?? 0)
                let bitrate = numberValue(format, key: "bitrate") ?? numberValue(format, key: "averageBitrate") ?? 0

                progressive.append(
                    StreamCandidate(
                        clientKey: client.key,
                        url: url,
                        height: height,
                        score: videoScore(height: height, fps: fps, bitrate: bitrate),
                        hasN: hasNParam(url),
                        ext: mimeType.contains("webm") ? "webm" : "mp4",
                        priority: client.priority
                    )
                )
            }

            for format in listMapValue(streamingData, key: "adaptiveFormats") {
                guard let url = stringValue(format, key: "url") else { continue }
                let mimeType = stringValue(format, key: "mimeType") ?? ""
                let hasVideo = mimeType.contains("video/")
                let hasAudio = mimeType.contains("audio/") || mimeType.hasPrefix("audio/")

                if hasVideo {
                    let height = Int(numberValue(format, key: "height") ?? Double(parseQualityLabel(stringValue(format, key: "qualityLabel")) ?? 0))
                    let fps = Int(numberValue(format, key: "fps") ?? 0)
                    let bitrate = numberValue(format, key: "bitrate") ?? numberValue(format, key: "averageBitrate") ?? 0

                    adaptiveVideo.append(
                        StreamCandidate(
                            clientKey: client.key,
                            url: url,
                            height: height,
                            score: videoScore(height: height, fps: fps, bitrate: bitrate),
                            hasN: hasNParam(url),
                            ext: mimeType.contains("webm") ? "webm" : "mp4",
                            priority: client.priority
                        )
                    )
                } else if hasAudio {
                    let bitrate = numberValue(format, key: "bitrate") ?? numberValue(format, key: "averageBitrate") ?? 0
                    let sampleRate = numberValue(format, key: "audioSampleRate") ?? 0

                    adaptiveAudio.append(
                        StreamCandidate(
                            clientKey: client.key,
                            url: url,
                            height: 0,
                            score: audioScore(bitrate: bitrate, sampleRate: sampleRate),
                            hasN: hasNParam(url),
                            ext: mimeType.contains("webm") ? "webm" : "m4a",
                            priority: client.priority
                        )
                    )
                }
            }

            // An HD HLS manifest is what step 1 below plays, so the other clients aren't asked.
            if hlsCandidates.contains(where: { $0.height >= 720 }) { break }
        }

        let sortedHLS = hlsCandidates.sorted(by: sortHlsCandidates)
        let sortedAdaptiveVideo = adaptiveVideo.sorted(by: sortStreamCandidates)
        let sortedAdaptiveAudio = adaptiveAudio.sorted(by: sortStreamCandidates)
        let sortedProgressive = progressive.filter { $0.height > 0 }.sorted(by: sortStreamCandidates)

        var summaryParts: [String] = []
        let hlsDesc = sortedHLS.map { "\($0.clientKey):\($0.height)p" }.joined(separator: ", ")
        if !hlsDesc.isEmpty { summaryParts.append("HLS[\(hlsDesc)]") }
        let progDesc = sortedProgressive.map { "\($0.clientKey):\($0.height)p" }.joined(separator: ", ")
        if !progDesc.isEmpty { summaryParts.append("Prog[\(progDesc)]") }
        let adaptDesc = sortedAdaptiveVideo.prefix(6).map { "\($0.clientKey):\($0.height)p" }.joined(separator: ", ")
        if !adaptDesc.isEmpty { summaryParts.append("Adaptive[\(adaptDesc)]") }
        let availableSummary = summaryParts.joined(separator: " | ")

        let unthrottledAdaptiveVideo = sortedAdaptiveVideo
        let unthrottledAdaptiveAudio = sortedAdaptiveAudio

        func makeYouTubeSource(
            videoUrl: String,
            audioUrl: String? = nil,
            clientKey: String,
            height: Int,
            label: String,
            diag: String,
            isHLS: Bool = false
        ) -> TrailerPlaybackSource {
            // The stream of an HLS source already lists YouTube's author-written tracks.
            TrailerPlaybackSource(
                videoUrl: videoUrl,
                audioUrl: audioUrl,
                requestHeaders: requestHeaders(for: clientKey, includeReferer: false),
                qualityLabel: label,
                diagnostics: diag,
                providerKind: .youtube,
                providerName: "\(label) [\(clientKey)]",
                youtubeVideoId: videoId,
                captions: isHLS ? autoGeneratedCaptions : captions,
                videoHeight: height
            )
        }

        // 1. Prioritize HD HLS master manifest (1080p / 720p).
        // HLS contains video+audio natively, decoded by AetherEngine / AVPlayer in full 1080p HD with zero 403 errors.
        if let bestHls = sortedHLS.first, bestHls.height >= 720 {
            let label = "\(bestHls.height)p (HLS)"
            let diag = "TRAILER: \(label) [\(bestHls.clientKey)] | Available: \(availableSummary)"
            return makeYouTubeSource(
                videoUrl: bestHls.manifestUrl,
                clientKey: bestHls.clientKey,
                height: bestHls.height,
                label: label,
                diag: diag,
                isHLS: true
            )
        }

        // 2. Check for HD progressive streams (1080p / 720p muxed MP4)
        if let bestProg = await firstReachable(
            sortedProgressive.filter { $0.height >= 720 },
            includeReferer: false
        ) {
            let label = "\(bestProg.height)p (MP4)"
            let diag = "TRAILER: \(label) [\(bestProg.clientKey)] | Available: \(availableSummary)"
            return makeYouTubeSource(
                videoUrl: bestProg.url,
                clientKey: bestProg.clientKey,
                height: bestProg.height,
                label: label,
                diag: diag
            )
        }

        // 3. For full player: Check for 1080p+ unthrottled adaptive pair
        if !preferIntegratedStream,
           let pair = await firstReachableAdaptivePair(
               videos: unthrottledAdaptiveVideo.filter { $0.height >= 1080 },
               audios: unthrottledAdaptiveAudio,
               includeReferer: false
           ) {
            let label = "\(pair.video.height)p (Adaptive)"
            let diag = "TRAILER: \(label) [\(pair.video.clientKey)] | Available: \(availableSummary)"
            return makeYouTubeSource(
                videoUrl: pair.video.url,
                audioUrl: pair.audio.url,
                clientKey: pair.video.clientKey,
                height: pair.video.height,
                label: label,
                diag: diag
            )
        }

        // 4. For full player: Check for 720p unthrottled adaptive pair
        if !preferIntegratedStream,
           let pair = await firstReachableAdaptivePair(
               videos: unthrottledAdaptiveVideo.filter { $0.height >= 720 },
               audios: unthrottledAdaptiveAudio,
               includeReferer: false
           ) {
            let label = "\(pair.video.height)p (Adaptive)"
            let diag = "TRAILER: \(label) [\(pair.video.clientKey)] | Available: \(availableSummary)"
            return makeYouTubeSource(
                videoUrl: pair.video.url,
                audioUrl: pair.audio.url,
                clientKey: pair.video.clientKey,
                height: pair.video.height,
                label: label,
                diag: diag
            )
        }

        // 5. Fall back to any HLS stream (often contains 1080p/720p variants)
        if let bestHls = sortedHLS.first {
            let label = "\(bestHls.height > 0 ? "\(bestHls.height)p" : "Adaptive") (HLS)"
            let diag = "TRAILER: \(label) [\(bestHls.clientKey)] | Available: \(availableSummary)"
            return makeYouTubeSource(
                videoUrl: bestHls.manifestUrl,
                clientKey: bestHls.clientKey,
                height: bestHls.height,
                label: label,
                diag: diag,
                isHLS: true
            )
        }

        // 6. For video-only callers: Check for HD adaptive video (>= 720p) if audio was not paired
        if !preferIntegratedStream,
           let bestAdaptive = await firstReachable(
            sortedAdaptiveVideo.filter { $0.height >= 720 },
            includeReferer: false
        ) {
            let label = "\(bestAdaptive.height)p (Adaptive Video)"
            let diag = "TRAILER: \(label) [\(bestAdaptive.clientKey)] video-only | Available: \(availableSummary)"
            return makeYouTubeSource(
                videoUrl: bestAdaptive.url,
                clientKey: bestAdaptive.clientKey,
                height: bestAdaptive.height,
                label: label,
                diag: diag
            )
        }

        // 7. Fall back to standard progressive (e.g. 360p)
        if let progressiveMatch = await firstReachable(
            sortedProgressive,
            includeReferer: false
        ) {
            let label = "\(progressiveMatch.height)p (MP4)"
            let diag = "TRAILER: \(label) [\(progressiveMatch.clientKey)] fallback | Available: \(availableSummary)"
            return makeYouTubeSource(
                videoUrl: progressiveMatch.url,
                clientKey: progressiveMatch.clientKey,
                height: progressiveMatch.height,
                label: label,
                diag: diag
            )
        }

        // 8. Fall back to any adaptive pair
        if !preferIntegratedStream,
           let pair = await firstReachableAdaptivePair(
               videos: unthrottledAdaptiveVideo,
               audios: unthrottledAdaptiveAudio,
               includeReferer: false
           ) {
            let label = "\(pair.video.height)p (Adaptive)"
            let diag = "TRAILER: \(label) [\(pair.video.clientKey)] fallback | Available: \(availableSummary)"
            return makeYouTubeSource(
                videoUrl: pair.video.url,
                audioUrl: pair.audio.url,
                clientKey: pair.video.clientKey,
                height: pair.video.height,
                label: label,
                diag: diag
            )
        }

        // 9. Fall back to any reachable adaptive video
        if let bestAdaptive = await firstReachable(
            sortedAdaptiveVideo,
            includeReferer: false
        ) {
            let label = "\(bestAdaptive.height)p (Adaptive Video)"
            let diag = "TRAILER: \(label) [\(bestAdaptive.clientKey)] fallback | Available: \(availableSummary)"
            return makeYouTubeSource(
                videoUrl: bestAdaptive.url,
                clientKey: bestAdaptive.clientKey,
                height: bestAdaptive.height,
                label: label,
                diag: diag
            )
        }

        return nil
    }

    private func watchConfig(forceRefresh: Bool) async throws -> WatchConfig {
        if !forceRefresh,
           let cachedConfig,
           Date().timeIntervalSince(cachedConfig.fetchedAt)
            < (cachedConfig.visitorData == nil ? Self.configWithoutVisitorTTL : Self.configTTL) {
            return cachedConfig
        }

        // Return the reliable fallback Innertube API key directly.
        // Web scraping youtube.com/watch triggers 302 captcha/bot challenges that fail or stall on tvOS,
        // so the visitor ID comes from Innertube's own visitor_id endpoint instead.
        let config = WatchConfig(
            apiKey: Self.fallbackApiKey,
            visitorData: await fetchVisitorData(apiKey: Self.fallbackApiKey),
            fetchedAt: Date()
        )
        cachedConfig = config
        return config
    }

    /// A visitor ID for the player requests, from `/youtubei/v1/visitor_id`. Nil when YouTube
    /// doesn't give one; the player response then still carries one (see `resolveInnertubeAttempt`).
    private func fetchVisitorData(apiKey: String) async -> String? {
        let encodedKey = apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? apiKey
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/visitor_id?key=\(encodedKey)"),
              let timeout = requestTimeout(cap: 4) else { return nil }
        let client = Self.visionOSClient
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["context": ["client": client.context]])
        addDefaultHeaders(to: &request)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue(client.id, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return Self.visitorData(in: json)
    }

    /// The visitor ID an Innertube response carries in `responseContext.visitorData`.
    static func visitorData(in response: [String: Any]) -> String? {
        guard let visitorData = (response["responseContext"] as? [String: Any])?["visitorData"] as? String else {
            return nil
        }
        let trimmed = visitorData.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The caption tracks a player response lists, as subtitles the player loads on demand:
    /// WebVTT from YouTube's timedtext URL, with speech-recognition tracks marked as
    /// auto-generated. YouTube's translated captions (`tlang`) are left out: it answers them
    /// with HTTP 429 unless the request comes from a signed-in session.
    /// `autoGeneratedOnly` keeps just the speech-recognition tracks, for an HLS source:
    /// YouTube's HLS manifest carries the author-written tracks itself.
    static func youtubeCaptions(
        in playerResponse: [String: Any],
        autoGeneratedOnly: Bool = false
    ) -> [NuvioSubtitle] {
        let renderer = (playerResponse["captions"] as? [String: Any])?["playerCaptionsTracklistRenderer"] as? [String: Any]
        let tracks = renderer?["captionTracks"] as? [[String: Any]] ?? []
        var seen = Set<String>()
        return tracks.compactMap { track in
            let isAutoGenerated = (track["kind"] as? String) == "asr"
            guard isAutoGenerated || !autoGeneratedOnly,
                  let baseUrl = track["baseUrl"] as? String,
                  var components = URLComponents(string: baseUrl),
                  let host = components.host?.lowercased(),
                  host == "youtube.com" || host.hasSuffix(".youtube.com"),
                  let language = (track["languageCode"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !language.isEmpty else { return nil }
            components.scheme = "https"
            var items = (components.percentEncodedQueryItems ?? [])
                .filter { $0.name != "fmt" && $0.name != "tlang" }
            items.append(URLQueryItem(name: "fmt", value: "vtt"))
            components.percentEncodedQueryItems = items
            guard let url = components.url?.absoluteString, seen.insert(url).inserted else { return nil }
            return NuvioSubtitle(
                url: url,
                language: language,
                label: isAutoGenerated
                    ? L10n.string("player_youtube_subs_auto_generated", fallback: "Auto-generated")
                    : nil,
                source: "YouTube"
            )
        }
    }

    private func fetchPlayerResponse(
        apiKey: String,
        videoId: String,
        client: Client,
        visitorData: String?
    ) async throws -> [String: Any] {
        let encodedKey = apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? apiKey
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?key=\(encodedKey)") else {
            throw URLError(.badURL)
        }

        let context = client.context
        var requestContext: [String: Any] = ["client": context]
        if client.key == "web_embedded_player" || client.key == "tv_embedded" {
            requestContext["thirdParty"] = [
                "embedUrl": "https://www.youtube.com/embed/\(videoId)"
            ]
        }

        let payload: [String: Any] = [
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "context": requestContext,
            "playbackContext": [
                "contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]
            ]
        ]

        var request = URLRequest(url: url)
        guard let timeout = requestTimeout(cap: 8) else { throw CancellationError() }
        request.timeoutInterval = timeout
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        addDefaultHeaders(to: &request)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        if client.key == "web_embedded_player" || client.key == "tv_embedded" {
            request.setValue("https://www.youtube.com/embed/\(videoId)", forHTTPHeaderField: "Referer")
        }
        request.setValue(client.id, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        if let visitorData, !visitorData.isEmpty {
            request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
            throw URLError(.badServerResponse)
        }

        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private func hlsCandidate(
        manifestUrl: String,
        client: Client,
        includeReferer: Bool
    ) async throws -> HlsCandidate {
        guard let url = URL(string: manifestUrl) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        guard let timeout = requestTimeout(cap: 6) else { throw CancellationError() }
        request.timeoutInterval = timeout
        addDefaultHeaders(to: &request)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
            throw URLError(.badServerResponse)
        }

        let text = String(data: data, encoding: .utf8) ?? ""
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var best = HlsCandidate(
            manifestUrl: manifestUrl,
            clientKey: client.key,
            height: 0,
            bandwidth: 0,
            priority: client.priority
        )
        for index in lines.indices {
            let line = lines[index]
            guard line.hasPrefix("#EXT-X-STREAM-INF:"),
                  index + 1 < lines.count,
                  !lines[index + 1].hasPrefix("#") else {
                continue
            }

            let attrs = parseHlsAttributeList(line)
            let (_, height) = parseResolution(attrs["RESOLUTION"] ?? "")
            let bandwidth = Int(attrs["BANDWIDTH"] ?? "") ?? 0

            if height > best.height ||
                (height == best.height && bandwidth > best.bandwidth) {
                best = HlsCandidate(
                    manifestUrl: manifestUrl,
                    clientKey: client.key,
                    height: height,
                    bandwidth: bandwidth,
                    priority: client.priority
                )
            }
        }

        if best.height == 0 && text.contains("#EXTM3U") {
            best = HlsCandidate(
                manifestUrl: manifestUrl,
                clientKey: client.key,
                height: 1080,
                bandwidth: 5_000_000,
                priority: client.priority
            )
        }

        return best
    }

    private func resolveWithBackend(
        videoId: String,
        youtubeUrl: String,
        title: String?,
        year: String?
    ) async -> TrailerPlaybackSource? {
        guard let baseUrl = configuredBackendBaseURL() else { return nil }
        let endpoint = baseUrl.lastPathComponent == "trailer" ? baseUrl : baseUrl.appendingPathComponent("trailer")
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }

        components.queryItems = [
            URLQueryItem(name: "videoId", value: videoId),
            URLQueryItem(name: "youtube_url", value: youtubeUrl),
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "year", value: year)
        ].filter { $0.value != nil }

        guard let url = components.url else { return nil }

        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 6
            addDefaultHeaders(to: &request)
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
                return nil
            }
            let decoded = try JSONDecoder().decode(TrailerBackendResponse.self, from: data)
            guard let resolved = decoded.effectiveUrl,
                  resolved.hasPrefix("http://") || resolved.hasPrefix("https://") else {
                return nil
            }
            let label = decoded.quality ?? decoded.resolution ?? "1080p (Proxy)"
            let diag = "TRAILER: \(label) [backend proxy]"
            return TrailerPlaybackSource(
                videoUrl: resolved,
                audioUrl: nil,
                qualityLabel: label,
                diagnostics: diag,
                providerKind: .backendProxy,
                providerName: label,
                youtubeVideoId: videoId
            )
        } catch {
            return nil
        }
    }

    private func configuredBackendBaseURL() -> URL? {
        let candidates = [
            UserDefaults.standard.string(forKey: Self.resolverBaseKey),
            Bundle.main.object(forInfoDictionaryKey: "NuvioTrailerAPIBaseURL") as? String
        ]

        return candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
            .flatMap(URL.init(string:))
    }

    private func addDefaultHeaders(to request: inout URLRequest) {
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
    }

    private func requestHeaders(for clientKey: String, includeReferer: Bool) -> [String: String] {
        guard let client = Self.clients.first(where: { $0.key == clientKey }) else {
            return ["User-Agent": Self.defaultUserAgent]
        }
        var headers = ["User-Agent": client.userAgent]
        if includeReferer {
            headers["Referer"] = client.key == "web_embedded_player"
                ? Self.embeddedPlayerOrigin
                : "https://www.youtube.com/"
        }
        return headers
    }

    private func addStreamHeaders(
        to request: inout URLRequest,
        client: Client,
        includeReferer: Bool
    ) {
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        if includeReferer {
            request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
            request.setValue(
                client.key == "web_embedded_player"
                    ? Self.embeddedPlayerOrigin
                    : "https://www.youtube.com/",
                forHTTPHeaderField: "Referer"
            )
        }
    }

    private func firstReachable(
        _ candidates: [StreamCandidate],
        includeReferer: Bool
    ) async -> StreamCandidate? {
        // Keep probing sequential and bounded: each candidate is an actual
        // network request, and a signed URL can fail independently of its API
        // response.
        for candidate in candidates.prefix(8) {
            guard canContinueAttempt else { return nil }
            if await isReachable(
                candidate.url,
                clientKey: candidate.clientKey,
                includeReferer: includeReferer
            ) {
                return candidate
            }
        }
        return nil
    }

    private func firstReachableAdaptivePair(
        videos: [StreamCandidate],
        audios: [StreamCandidate],
        includeReferer: Bool
    ) async -> (video: StreamCandidate, audio: StreamCandidate)? {
        var pairs: [(video: StreamCandidate, audio: StreamCandidate)] = []
        for video in videos.prefix(8) {
            guard canContinueAttempt else { return nil }
            let sameClient = audios.filter { $0.clientKey == video.clientKey }
            for audio in sameClient.prefix(3) {
                pairs.append((video: video, audio: audio))
            }
        }

        for pair in pairs.prefix(12) {
            guard canContinueAttempt else { return nil }
            guard await isReachable(
                pair.video.url,
                clientKey: pair.video.clientKey,
                includeReferer: includeReferer
            ) else {
                continue
            }
            guard await isReachable(
                pair.audio.url,
                clientKey: pair.audio.clientKey,
                includeReferer: includeReferer
            ) else {
                continue
            }
            return pair
        }
        return nil
    }

    private func isReachable(
        _ streamUrl: String,
        clientKey: String,
        includeReferer: Bool
    ) async -> Bool {
        guard canContinueAttempt else { return false }
        if let cached = probeResults[streamUrl] {
            return cached
        }
        guard let url = URL(string: streamUrl),
              let client = Self.clients.first(where: { $0.key == clientKey }) else {
            probeResults[streamUrl] = false
            return false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        guard let timeout = requestTimeout(cap: Self.probeTimeout) else { return false }
        request.timeoutInterval = timeout
        // Ask for the whole file from the start, the way AVPlayer does. Without a PO token
        // googlevideo still serves a small range at the start (bytes=0-1023 answers 206)
        // but refuses an open one with 403, so a bounded probe passed streams AVPlayer
        // then failed on, and the resolver never fell back to another trailer source.
        request.setValue("bytes=0-", forHTTPHeaderField: "Range")
        addStreamHeaders(to: &request, client: client, includeReferer: includeReferer)
        do {
            let (bytes, response) = try await probeSession.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 206,
                  let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
                  contentRange.hasPrefix("bytes 0-") else {
                probeResults[streamUrl] = false
                return false
            }
            // Touch only the first response chunk, then cancel the download.
            // `bytes(for:)` avoids buffering the rest of the file.
            var iterator = bytes.makeAsyncIterator()
            guard (try await iterator.next()) != nil, canContinueAttempt else {
                probeResults[streamUrl] = false
                return false
            }
            let reachable = true
            probeResults[streamUrl] = reachable
            return reachable
        } catch {
            probeResults[streamUrl] = false
            return false
        }
    }

    private var attemptBudgetExceeded: Bool {
        guard let attemptStartedAt = AttemptContext.startedAt else { return false }
        return Date().timeIntervalSince(attemptStartedAt) >= Self.attemptBudget
    }

    private var canContinueAttempt: Bool {
        !Task.isCancelled && !attemptBudgetExceeded
    }

    private func requestTimeout(cap: TimeInterval) -> TimeInterval? {
        guard canContinueAttempt else { return nil }
        guard let attemptStartedAt = AttemptContext.startedAt else { return cap }
        let remaining = Self.attemptBudget - Date().timeIntervalSince(attemptStartedAt)
        guard remaining > 0 else { return nil }
        return min(cap, remaining)
    }

    private func sortHlsCandidates(_ lhs: HlsCandidate, _ rhs: HlsCandidate) -> Bool {
        if lhs.height != rhs.height { return lhs.height > rhs.height }
        if lhs.bandwidth != rhs.bandwidth { return lhs.bandwidth > rhs.bandwidth }
        return lhs.priority < rhs.priority
    }

    private func sortStreamCandidates(_ lhs: StreamCandidate, _ rhs: StreamCandidate) -> Bool {
        let lhsTier = lhs.height >= 1080 ? (lhs.height >= 2160 ? 2160 : (lhs.height >= 1440 ? 1440 : 1080)) : lhs.height
        let rhsTier = rhs.height >= 1080 ? (rhs.height >= 2160 ? 2160 : (rhs.height >= 1440 ? 1440 : 1080)) : rhs.height
        if lhsTier != rhsTier { return lhsTier > rhsTier }
        if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        if lhs.hasN != rhs.hasN { return !lhs.hasN }
        if containerPreference(lhs.ext) != containerPreference(rhs.ext) {
            return containerPreference(lhs.ext) < containerPreference(rhs.ext)
        }
        return lhs.priority < rhs.priority
    }

    private func videoScore(height: Int, fps: Int, bitrate: Double) -> Double {
        Double(height) * 1_000_000_000 + Double(fps) * 1_000_000 + bitrate
    }

    private func audioScore(bitrate: Double, sampleRate: Double) -> Double {
        bitrate * 1_000_000 + sampleRate
    }

    private func containerPreference(_ ext: String) -> Int {
        switch ext.lowercased() {
        case "mp4", "m4a": return 0
        case "webm": return 1
        default: return 2
        }
    }

    private func parseQualityLabel(_ label: String?) -> Int? {
        guard let label else { return nil }
        return firstCapture(in: label, pattern: #"\b(\d{2,4})p\b"#).flatMap(Int.init)
    }

    private func hasNParam(_ url: String) -> Bool {
        URLComponents(string: url)?.queryItems?.contains { $0.name == "n" && !($0.value ?? "").isEmpty } ?? false
    }

    private func parseHlsAttributeList(_ line: String) -> [String: String] {
        guard let colon = line.firstIndex(of: ":") else { return [:] }
        let raw = line[line.index(after: colon)...]
        var output: [String: String] = [:]
        var key = ""
        var value = ""
        var inKey = true
        var inQuote = false

        for char in raw {
            if inKey {
                if char == "=" {
                    inKey = false
                } else {
                    key.append(char)
                }
                continue
            }

            if char == "\"" {
                inQuote.toggle()
                continue
            }

            if char == "," && !inQuote {
                let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedKey.isEmpty {
                    output[trimmedKey] = value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                key = ""
                value = ""
                inKey = true
                continue
            }

            value.append(char)
        }

        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            output[trimmedKey] = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return output
    }

    private func parseResolution(_ raw: String) -> (Int, Int) {
        let parts = raw.split(separator: "x", maxSplits: 1)
        guard parts.count == 2 else { return (0, 0) }
        return (Int(parts[0]) ?? 0, Int(parts[1]) ?? 0)
    }

    private func mapValue(_ dictionary: [String: Any]?, key: String) -> [String: Any]? {
        dictionary?[key] as? [String: Any]
    }

    private func listMapValue(_ dictionary: [String: Any], key: String) -> [[String: Any]] {
        (dictionary[key] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    private func stringValue(_ dictionary: [String: Any]?, key: String) -> String? {
        guard let value = dictionary?[key] else { return nil }
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private func numberValue(_ dictionary: [String: Any], key: String) -> Double? {
        if let number = dictionary[key] as? NSNumber { return number.doubleValue }
        if let string = dictionary[key] as? String { return Double(string) }
        return nil
    }

    private func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[captureRange])
    }

    static func isYouTubeVideoId(_ value: String) -> Bool {
        value.count == 11 && value.allSatisfy { char in
            char.isLetter || char.isNumber || char == "_" || char == "-"
        }
    }

    static func isYouTubePageURL(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
        return host == "youtu.be"
            || host == "youtube.com"
            || host.hasSuffix(".youtube.com")
            || host == "youtube-nocookie.com"
            || host.hasSuffix(".youtube-nocookie.com")
    }

    static func youtubeVideoId(from url: URL) -> String? {
        let host = (url.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")

        if host == "youtu.be" {
            let id = url.pathComponents.dropFirst().first ?? ""
            return isYouTubeVideoId(id) ? id : nil
        }

        guard host == "youtube.com"
                || host.hasSuffix(".youtube.com")
                || host == "youtube-nocookie.com"
                || host.hasSuffix(".youtube-nocookie.com") else {
            return nil
        }

        if let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "v" })?
            .value,
           isYouTubeVideoId(id) {
            return id
        }

        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count >= 2,
              ["embed", "shorts", "live"].contains(components[0]),
              isYouTubeVideoId(components[1]) else {
            return nil
        }

        return components[1]
    }
}

enum SmartPlaybackSelector {
    /// Cached-only is a VOD preference. Live and sports catalogs often have
    /// no cache markers. Keep the legacy `tv` alias local to this policy instead
    /// of changing shared type classification used by series handling.
    static func effectiveCachedOnly(_ preference: Bool, contentType: String) -> Bool {
        let normalizedType = contentType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return preference
            && normalizedType != "tv"
            && !CinemetaCatalogRepository.isLiveContentType(normalizedType)
    }

    static func bestStream(
        from streams: [NuvioStream],
        qualityPreference: String,
        subtitleLanguages: [String],
        shouldMatchSubtitles: Bool,
        includeDebrid: Bool = false,
        preferredTags: StreamQualityTags? = nil,
        cachedOnly: Bool = false,
        preferAV1Sources: Bool? = nil,
        capability: AppleTVCapability = .current
    ) -> NuvioStream? {
        rankedStreams(
            from: streams,
            qualityPreference: qualityPreference,
            subtitleLanguages: subtitleLanguages,
            shouldMatchSubtitles: shouldMatchSubtitles,
            includeDebrid: includeDebrid,
            preferredTags: preferredTags,
            cachedOnly: cachedOnly,
            preferAV1Sources: preferAV1Sources,
            capability: capability
        ).first
    }

    /// Ordered playable candidates: best match first (for resume failover).
    static func rankedStreams(
        from streams: [NuvioStream],
        qualityPreference: String,
        subtitleLanguages: [String],
        shouldMatchSubtitles: Bool,
        includeDebrid: Bool = false,
        preferredTags: StreamQualityTags? = nil,
        cachedOnly: Bool = false,
        preferAV1Sources: Bool? = nil,
        capability: AppleTVCapability = .current
    ) -> [NuvioStream] {
        let playable = streams.enumerated().compactMap { index, stream -> (index: Int, stream: NuvioStream)? in
            guard stream.unavailabilityReason == nil else { return nil }
            guard !stream.isNotPlayable else { return nil }
            if let url = stream.directURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                return (index, stream)
            }
            // Torrent-only streams are candidates when either Debrid or the
            // embedded P2P engine can turn them into a playable URL.
            if includeDebrid, stream.isDebridResolvable { return (index, stream) }
            return nil
        }
        let compatible = playable.filter { isPlatformPlaybackCompatible($0.stream, capability: capability) }
        let cacheEligible = cachedOnly ? compatible.filter { $0.stream.isLikelyCached } : compatible
        var candidates = cacheEligible.filter { !isPromotionalStream($0.stream) }
        if candidates.isEmpty { candidates = cacheEligible }

        // Strictly exclude ticket / N/A / 0-resolution streams whenever valid >= 720p streams exist.
        let validCandidates = candidates.filter { item in
            let tags = StreamQualityTags.parse(stream: item.stream)
            let res = tags.resolution > 0 ? tags.resolution : inferredResolution(for: item.stream)
            return !isLowQualityOrTicketStream(item.stream) && res >= 720
        }
        let candidatePool = validCandidates.isEmpty ? candidates : validCandidates

        let preferHardware = ProfileSettings.current.object(forKey: SettingsKey.preferHardwareDecodedStreams) as? Bool ?? true
        let effectivePreferAV1 = capability.shouldPreferAV1Sources(preferenceOverride: preferAV1Sources)

        let ranked = candidatePool.map { index, stream -> (index: Int, stream: NuvioStream, score: Int) in
            let tags = StreamQualityTags.parse(stream: stream)
            let resolution = tags.resolution > 0 ? tags.resolution : inferredResolution(for: stream)
            let subtitleScore = shouldMatchSubtitles ? subtitleScore(in: stream, languages: subtitleLanguages) : 0
            let qualityScore = score(resolution: resolution, preference: qualityPreference)
            let featureScore = featureBoost(tags: tags, preference: qualityPreference)
            let resumeScore = preferredTags.map { tags.matchScore(against: $0) } ?? 0
            let cachedBoost = (stream.isLikelyCached || tags.isCached) ? 15_000 : 0
            let lowQualityPenalty: Int = {
                if isLowQualityOrTicketStream(stream) || resolution == 0 {
                    return -300_000
                }
                if resolution < 720 {
                    return -100_000
                }
                return 0
            }()
            let hardwareBoost: Int
            if effectivePreferAV1 {
                hardwareBoost = tags.isAV1 ? 25_000 : 0
            } else if preferHardware, resolution >= 2160, !capability.supportsAV1HardwareDecode {
                if tags.isHardwareAccelerated(on: capability) {
                    hardwareBoost = 25_000
                } else if tags.isAV1 {
                    hardwareBoost = -25_000
                } else {
                    hardwareBoost = 0
                }
            } else {
                hardwareBoost = 0
            }
            return (index, stream, subtitleScore + qualityScore + featureScore + resumeScore + cachedBoost + lowQualityPenalty + hardwareBoost)
        }

        return ranked.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }.map(\.stream)
    }

    static func playableStreams(
        from streams: [NuvioStream],
        includeDebrid: Bool = false,
        cachedOnly: Bool = false,
        preserveAddonStreams: Bool = false,
        includeUnavailable: Bool = false,
        includeUnknownCacheStatus: Bool = false,
        filterPromotional: Bool = true,
        capability: AppleTVCapability = .current
    ) -> [NuvioStream] {
        let playable = streams.filter { stream in
            if stream.unavailabilityReason != nil { return includeUnavailable }
            if stream.isNotPlayable { return true }
            if let url = stream.directURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                return true
            }
            return includeDebrid && stream.isDebridResolvable
        }
        let compatible = playable.filter {
            $0.unavailabilityReason != nil || $0.isNotPlayable || isPlatformPlaybackCompatible($0, capability: capability)
        }
        var result = compatible
        if cachedOnly {
            result = result.filter {
                $0.unavailabilityReason != nil
                    || $0.isNotPlayable
                    || $0.isLikelyCached
                    || (includeUnknownCacheStatus && $0.debridCacheStatusUnavailable == true)
            }
        }
        if filterPromotional {
            let available = result.filter { $0.unavailabilityReason == nil && !$0.isNotPlayable }
            let nonPromotional = available.filter { !isPromotionalStream($0) }
            let selectedAvailable = nonPromotional.isEmpty ? available : nonPromotional
            let selectedAvailableIDs = Set(selectedAvailable.map(\.id))
            // Actions and notices remain visible but cannot suppress fallback.
            result = result.filter {
                $0.unavailabilityReason != nil || $0.isNotPlayable || selectedAvailableIDs.contains($0.id)
            }
        }
        if preserveAddonStreams {
            return result
        }
        let valid = result.filter { stream in
            guard stream.unavailabilityReason == nil, !stream.isNotPlayable else { return false }
            let tags = StreamQualityTags.parse(stream: stream)
            let res = tags.resolution > 0 ? tags.resolution : inferredResolution(for: stream)
            return !isLowQualityOrTicketStream(stream) && res >= 720
        }
        guard !valid.isEmpty else { return result }
        let validIDs = Set(valid.map(\.id))
        return result.filter { $0.unavailabilityReason != nil || $0.isNotPlayable || validIDs.contains($0.id) }
    }

    /// Prefer DV / HDR / Atmos when aiming for highest quality.
    private static func featureBoost(tags: StreamQualityTags, preference: String) -> Int {
        guard preference == "Highest" || preference == "4K" else { return 0 }
        var boost = 0
        if tags.isDolbyVision { boost += 12_000 }
        else if tags.isHDR { boost += 8_000 }
        if tags.isAtmos { boost += 6_000 }
        return boost
    }

    static func matchingSubtitles(in stream: NuvioStream, languages: [String]) -> [NuvioSubtitle] {
        var seen: Set<String> = []
        return languages.flatMap { language in
            stream.subtitles.enumerated().compactMap { offset, subtitle -> (offset: Int, rank: Int, subtitle: NuvioSubtitle)? in
                guard let rank = SubtitleLanguagePreferences.trackMatchRank([subtitle.language, subtitle.label], target: language) else {
                    return nil
                }
                return (offset, rank, subtitle)
            }
            .sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }
            .map(\.subtitle)
        }
        .filter { subtitle in
            seen.insert(subtitle.url).inserted
        }
    }

    static func isLowQualityOrTicketStream(_ stream: NuvioStream) -> Bool {
        if stream.isNotPlayable {
            return false
        }
        let res = StreamPickerListBuilder.resolution(for: stream)
        // Verified HD/UHD streams (>= 720p) are NEVER low quality or ticket streams,
        // even if add-ons like AIOStreams annotate them with the 🎫 (ticket/debrid) emoji.
        if res >= 720 {
            return false
        }
        let text = metadataSearchText(for: stream)
        if text.contains("🎫") || text.contains("[ticket]") || text.contains("ticket") || text.contains("download ticket") {
            return true
        }
        let nameLower = (stream.name ?? "").lowercased()
        if nameLower.contains("n/a") || text.contains("n/a") {
            return true
        }
        return res == 0
    }

    static func inferredResolution(for stream: NuvioStream) -> Int {
        let text = metadataSearchText(for: stream)
        return StreamQualityTags.resolution(in: text)
    }

    private static func metadataSearchText(for stream: NuvioStream) -> String {
        [stream.name, stream.description, stream.filename]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()
    }

    static func score(resolution: Int, preference: String) -> Int {
        if resolution == 0 { return -200_000 }
        switch preference {
        case "4K":
            if resolution >= 2160 { return 250_000 + resolution }
            if resolution == 1440 { return 180_000 }
            if resolution == 1080 { return 150_000 }
            if resolution == 720 { return 60_000 }
            return 10_000
        case "1080p":
            if resolution == 1080 { return 250_000 }
            if resolution >= 2160 { return 180_000 }
            if resolution == 1440 { return 160_000 }
            if resolution == 720 { return 60_000 }
            return 10_000
        case "720p":
            if resolution == 720 { return 250_000 }
            if resolution == 1080 { return 150_000 }
            if resolution >= 2160 { return 80_000 }
            return 10_000
        case "Smallest":
            return resolution == 0 ? -100_000 : 200_000 - resolution
        default: // "Highest"
            return resolution >= 2160 ? 300_000 + resolution : resolution * 100
        }
    }

    private static func subtitleScore(in stream: NuvioStream, languages: [String]) -> Int {
        for (index, language) in languages.enumerated() {
            let priorityScore = max(1, 3 - index) * 3_000
            if !matchingSubtitles(in: stream, languages: [language]).isEmpty {
                return priorityScore + 4_000
            }
            if SubtitleLanguagePreferences.matches(searchableText(for: stream), target: language) {
                return priorityScore
            }
        }
        return 0
    }

    private static let explicitPromotionalLabel = try! NSRegularExpression(
        pattern: #"^(?:(?:official|final)\s+)?(?:teaser\s+trailer|trailer|teaser|preview|promo|sample|featurette)(?:\s*#?\d{1,2})?(?:\s+(?:\d{3,4}p|4k|hd|uhd))?$"#,
        options: .caseInsensitive
    )

    private static func isPromotionalStream(_ stream: NuvioStream) -> Bool {
        // A whole line is a stronger signal than a word inside a title,
        // filename, add-on name, or opaque URL.
        for text in [stream.name, stream.description].compactMap({ $0 }) {
            for line in text.components(separatedBy: .newlines) {
                let label = line.trimmingCharacters(in: .whitespacesAndNewlines)
                let range = NSRange(label.startIndex..., in: label)
                if explicitPromotionalLabel.firstMatch(in: label, range: range) != nil { return true }
            }
        }
        guard let rawURL = stream.url,
              let host = URLComponents(string: rawURL)?.host?.lowercased() else { return false }
        return host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be"
    }

    private static func searchableText(for stream: NuvioStream) -> String {
        ([stream.name, stream.description, stream.addonName, stream.filename] +
         stream.subtitles.flatMap { [$0.language, $0.label, $0.url] })
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()
    }

    /// Codec-relevant fields only (name / description / filename). Subtitle
    /// labels, languages, and URLs are intentionally excluded so AV1 detection
    /// does not scan large subtitle payloads during list derivation.
    static func isAV1LabeledStream(_ stream: NuvioStream) -> Bool {
        for field in [stream.name, stream.description, stream.filename] {
            guard let field, !field.isEmpty else { continue }
            if fieldContainsAV1CodecToken(field) { return true }
        }
        return false
    }

    /// Tokenizes a single field and looks for standalone `av1` / `av01` codec tags.
    private static func fieldContainsAV1CodecToken(_ field: String) -> Bool {
        // Lowercase only this field (not subtitles / joined blob).
        let lower = field.lowercased()
        var tokenStart: String.Index?
        var index = lower.startIndex
        while index <= lower.endIndex {
            let atEnd = index == lower.endIndex
            let isTokenChar = !atEnd && (lower[index].isLetter || lower[index].isNumber)
            if isTokenChar {
                if tokenStart == nil { tokenStart = index }
            } else if let start = tokenStart {
                let token = lower[start..<index]
                if token == "av1" || token == "av01" { return true }
                tokenStart = nil
            }
            if atEnd { break }
            index = lower.index(after: index)
        }
        return false
    }

    private static func isPlatformPlaybackCompatible(
        _ stream: NuvioStream,
        capability: AppleTVCapability = .current
    ) -> Bool {
        #if targetEnvironment(simulator)
        // AV1 falls back to software decoding in the tvOS simulator. Its
        // decoded frames then use MoltenVK/libplacebo's PBO upload path, which
        // MTLSimDriver can terminate as XPC API misuse. Prefer another stream;
        // physical Apple TV keeps AV1 available through its real Metal driver.
        if !capability.supportsAV1HardwareDecode, isAV1LabeledStream(stream) { return false }
        #endif
        // Apple TV HD cannot hardware-decode 4K/HDR/Dolby Vision sources.
        return capability.isPlayable(
            tags: StreamQualityTags.parse(stream: stream)
        )
    }

}

/// How the stream picker orders results. `.default` keeps the add-ons' own
/// order (usually already best-first); the others re-rank across all sources.
enum StreamSortOption: String, CaseIterable, Identifiable, Sendable {
    case `default` = "Default"
    case quality = "Quality"
    case size = "Size"
    case name = "Name"
    /// Used only by the local picker; not persisted as a shared sync sort mode.
    case recommended = "Nuvio Recommended"

    var id: String { rawValue }

    init?(rawValueOrSync: String) {
        let upper = rawValueOrSync.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch upper {
        case "DEFAULT":
            self = .default
        case "QUALITY", "QUALITY_DESC":
            self = .quality
        case "SIZE", "SIZE_DESC", "SIZE_ASC":
            self = .size
        case "NAME":
            self = .name
        default:
            if let direct = StreamSortOption(rawValue: rawValueOrSync) {
                self = direct
            } else {
                return nil
            }
        }
    }

    static func configured(in store: UserDefaults) -> StreamSortOption {
        if store.object(forKey: SettingsKey.recommendedStreamSort) as? Bool == true {
            return .recommended
        }
        return store.string(forKey: SettingsKey.streamSortOption)
            .flatMap(StreamSortOption.init(rawValueOrSync:)) ?? .quality
    }
}

/// Pure stream-list derivation for the tvOS stream picker. Kept free of view
/// state so focus movement cannot re-filter/sort, and unit tests can assert
/// caching/identity behavior without mounting SwiftUI.
/// A debrid link the details page resolved before the result was picked.
struct PreparedDebridLink {
    let url: URL
    let filename: String?
    let videoSize: Int64?
    let preparedAt: Date
}

enum StreamPickerListBuilder {
    /// What changed relative to the viewer's currently focused stream row during a list rebuild.
    enum AnchorChange: Equatable {
        /// No anchor row is focused, or the anchor row was removed.
        case applyImmediately
        /// All rows before and at the anchor row are unchanged; changes are strictly below.
        case changedBelowAnchorOnly
        /// Rows before (or at) the anchor row were inserted, removed, or reordered.
        case changedAboveAnchor(newRowsAboveCount: Int)
    }

    /// Compares the currently displayed row focus IDs with a proposed list around `anchorID`.
    /// Used to keep the focused stream card still when late add-on results arrive or reorder above it.
    static func anchorChange(
        from currentRowIDs: [String],
        to proposedRowIDs: [String],
        anchorID: String?
    ) -> AnchorChange {
        guard let anchorID,
              let oldIndex = currentRowIDs.firstIndex(of: anchorID),
              let newIndex = proposedRowIDs.firstIndex(of: anchorID) else {
            return .applyImmediately
        }
        if oldIndex == newIndex && currentRowIDs[..<oldIndex] == proposedRowIDs[..<newIndex] {
            return .changedBelowAnchorOnly
        }
        let previousAbove = Set(currentRowIDs[..<oldIndex])
        let newAboveCount = proposedRowIDs[..<newIndex].reduce(0) { count, id in
            previousAbove.contains(id) ? count : count + 1
        }
        return .changedAboveAnchor(newRowsAboveCount: newAboveCount)
    }

    /// True when two cache keys differ only by background arrivals (a new add-on revision or
    /// Usenet availability order), not by a user-selected filter, sort, or setting change.
    static func isBackgroundListUpdate(
        from previous: StreamPickerListCacheKey?,
        to next: StreamPickerListCacheKey
    ) -> Bool {
        guard let previous else { return false }
        return previous.selectedAddonId == next.selectedAddonId
            && previous.sortOption == next.sortOption
            && previous.includeDebrid == next.includeDebrid
            && previous.cachedOnly == next.cachedOnly
            && previous.preserveAddonStreams == next.preserveAddonStreams
            && previous.episodeTarget == next.episodeTarget
            && previous.preferAV1Sources == next.preferAV1Sources
            && previous.usenetPlayedFirst == next.usenetPlayedFirst
            && (previous.revision != next.revision || previous.usenetOrder != next.usenetOrder)
    }

    /// Short window after the stream list moves under the viewer during which Select is ignored,
    /// so a click already in flight cannot launch a different stream.
    static let listMovedClickGuardDuration: TimeInterval = 0.6

    static func shouldIgnoreSelection(now: TimeInterval, guardedUntil: TimeInterval?) -> Bool {
        guard let guardedUntil else { return false }
        return now < guardedUntil
    }

    /// The row that takes the focus when the focused row [focused], at [oldIndex] before the
    /// list was rebuilt, went further down because it's incomplete: the one now at its old
    /// place. Nil when the focus stays on [focused].
    static func rowTakingPlace(
        of focused: String?,
        wasAt oldIndex: Int?,
        in rowIDs: [String],
        isIncomplete: (String) -> Bool
    ) -> String? {
        guard let focused, let oldIndex,
              let newIndex = rowIDs.firstIndex(of: focused), newIndex > oldIndex,
              isIncomplete(focused) else { return nil }
        return rowIDs[oldIndex]
    }

    enum SelectionMode {
        case manual
        case automatic
    }

    /// Streams for the current add-on filter, preserving group order when "All".
    static func sourceStreams(
        streams: [NuvioStream],
        groups: [AddonStreamGroup],
        selectedAddonId: String?
    ) -> [NuvioStream] {
        if let selectedAddonId {
            if let group = groups.first(where: { $0.addonId == selectedAddonId }) {
                return group.streams
            }
            let displayName = groups.first(where: { $0.addonId == selectedAddonId })?.displayName
            return streams.filter { $0.addonName == displayName }
        }
        if !groups.isEmpty {
            return groups.flatMap(\.streams)
        }
        return streams
    }

    /// A filter pill's title with how many streams it holds, e.g. "Torrentio (393)", so a
    /// self-hosted add-on that returned nothing stands out (#948). An add-on still loading
    /// keeps its ellipsis and no count, since its number isn't final yet. With the counts
    /// off in Settings › Stream List (`showsCount`), the title is the name alone, as before.
    static func filterTitle(_ name: String, count: Int, isLoading: Bool = false, showsCount: Bool = true) -> String {
        if isLoading { return "\(name)…" }
        return showsCount ? "\(name) (\(count))" : name
    }

    /// Default page batch size for lazy-loading stream lists.
    static let defaultPageSize = 20

    /// Pure pagination slice helper.
    static func paginatedSlice(
        streams: [NuvioStream],
        limit: Int
    ) -> [NuvioStream] {
        guard limit > 0 else { return [] }
        return Array(streams.prefix(limit))
    }

    /// The source rows of the page shown, and how many sources the list holds. A row is built
    /// for a source the page shows: the panel is evaluated on every focus move, and built one
    /// for every source, twice. `excludedRowFocusID` is the last-played row shown above the list.
    static func sourceRowsPage<Row>(
        streams: [NuvioStream],
        rowFocusIDs: [String],
        excludedRowFocusID: String?,
        limit: Int,
        makeRow: (NuvioStream, String) -> Row
    ) -> (rows: [Row], totalCount: Int) {
        var rows: [Row] = []
        var totalCount = 0
        for (stream, focusID) in zip(streams, rowFocusIDs) where focusID != excludedRowFocusID {
            if totalCount < limit { rows.append(makeRow(stream, focusID)) }
            totalCount += 1
        }
        return (rows, totalCount)
    }

    /// The last-played row Recommended shows on a card above its picks instead of in the list,
    /// nil while Move Last Played Source to Top is off. The card and the list both ask here, so
    /// the row is always in exactly one of them.
    static func pinnedRowFocusID(_ lastPlayed: String?, sortOption: StreamSortOption, enabled: Bool) -> String? {
        enabled && sortOption == .recommended ? lastPlayed : nil
    }

    /// Distinct focus identities for rows with the same source identity. Use
    /// source ID and add-on name only so progressive metadata cannot change a
    /// row's focus identity; occurrence separates duplicates from one add-on.
    static func rowFocusIDs(for streams: [NuvioStream]) -> [String] {
        var occurrenceBySourceAndAddon: [String: Int] = [:]

        return streams.map { stream in
            let identityKey = rowIdentityKey(for: stream)
            let occurrence = occurrenceBySourceAndAddon[identityKey, default: 0]
            occurrenceBySourceAndAddon[identityKey] = occurrence + 1
            return "stream-row::\(identityKey)::\(occurrence)"
        }
    }

    /// Transfers the identities assigned in source order onto the sorted rows.
    /// Equality distinguishes duplicate rows without using sort-dependent fields.
    static func rowFocusIDs(
        for displayedStreams: [NuvioStream],
        inSourceOrder sourceStreams: [NuvioStream]
    ) -> [String] {
        let sourceRowFocusIDs = rowFocusIDs(for: sourceStreams)
        var remainingIndicesByIdentity: [String: [Int]] = [:]
        for index in sourceStreams.indices {
            remainingIndicesByIdentity[rowIdentityKey(for: sourceStreams[index]), default: []].append(index)
        }

        return displayedStreams.enumerated().map { displayedIndex, stream in
            let identityKey = rowIdentityKey(for: stream)
            guard var remainingIndices = remainingIndicesByIdentity[identityKey],
                  let matchingOffset = remainingIndices.firstIndex(where: {
                      sourceStreams[$0] == stream
                  }) else {
                let sourceKey = Data(stream.id.utf8).base64EncodedString()
                return "stream-row::unmatched::\(sourceKey)::\(displayedIndex)"
            }
            let sourceIndex = remainingIndices.remove(at: matchingOffset)
            remainingIndicesByIdentity[identityKey] = remainingIndices
            return sourceRowFocusIDs[sourceIndex]
        }
    }

    private static func rowIdentityKey(for stream: NuvioStream) -> String {
        let sourceKey = Data(stream.id.utf8).base64EncodedString()
        let addonKey = Data((stream.addonName ?? "").utf8).base64EncodedString()
        return "\(sourceKey)::\(addonKey)"
    }

    static func promotingRowFocusIDs(at index: Int?, in rowFocusIDs: [String], enabled: Bool = true) -> [String] {
        guard enabled, let index, rowFocusIDs.indices.contains(index), index > 0 else { return rowFocusIDs }
        var promoted = rowFocusIDs
        let rowFocusID = promoted.remove(at: index)
        promoted.insert(rowFocusID, at: 0)
        return promoted
    }

    /// The persisted history records a playable source ID, which can occur in
    /// several add-ons. Pass each playable ID once to the history matcher, then
    /// use `firstPlayableIndex` to select its deterministic displayed row.
    static func uniquePlayableSourceIDs(in streams: [NuvioStream]) -> [String] {
        var seen = Set<String>()
        return streams.compactMap { stream in
            guard !stream.isNotPlayable, stream.unavailabilityReason == nil,
                  seen.insert(stream.id).inserted else { return nil }
            return stream.id
        }
    }

    static func firstPlayableIndex(for sourceID: String, in streams: [NuvioStream]) -> Int? {
        streams.indices.first {
            streams[$0].id == sourceID
                && !streams[$0].isNotPlayable
                && streams[$0].unavailabilityReason == nil
        }
    }

    /// Returns a match only when its ID maps to one playable row. The picker
    /// uses stream IDs for focus and row identity, so duplicates are ambiguous.
    static func uniquePlayableIndex(for sourceID: String, in streams: [NuvioStream]) -> Int? {
        let matchingIndices = streams.indices.filter { streams[$0].id == sourceID }
        guard matchingIndices.count == 1,
              let index = matchingIndices.first,
              !streams[index].isNotPlayable,
              streams[index].unavailabilityReason == nil else { return nil }
        return index
    }

    /// Promotes the last played source while preserving the relative order of
    /// every other result. Ambiguous or unavailable identities keep normal order.
    static func promotingPlayableSource(_ sourceID: String?, in streams: [NuvioStream]) -> [NuvioStream] {
        guard let sourceID,
              let index = uniquePlayableIndex(for: sourceID, in: streams),
              index > 0 else { return streams }
        return promotingPlayableSource(at: index, in: streams)
    }

    static func promotingPlayableSource(at index: Int?, in streams: [NuvioStream], enabled: Bool = true) -> [NuvioStream] {
        guard enabled, let index, streams.indices.contains(index), index > 0,
              !streams[index].isNotPlayable,
              streams[index].unavailabilityReason == nil else { return streams }
        var promoted = streams
        let source = promoted.remove(at: index)
        promoted.insert(source, at: 0)
        return promoted
    }

    /// Check whether more streams remain beyond the currently requested limit.
    static func hasMorePages(
        totalCount: Int,
        currentLimit: Int
    ) -> Bool {
        totalCount > currentLimit
    }

    static func playableStreams(
        streams: [NuvioStream],
        groups: [AddonStreamGroup],
        selectedAddonId: String?,
        includeDebrid: Bool,
        cachedOnly: Bool = false,
        preserveAddonStreams: Bool = false,
        includeUnknownCacheStatus: Bool = false,
        selectionMode: SelectionMode = .manual
    ) -> [NuvioStream] {
        let source = sourceStreams(streams: streams, groups: groups, selectedAddonId: selectedAddonId)
        return SmartPlaybackSelector.playableStreams(
            from: source,
            includeDebrid: includeDebrid,
            cachedOnly: cachedOnly,
            preserveAddonStreams: preserveAddonStreams,
            includeUnavailable: true,
            includeUnknownCacheStatus: includeUnknownCacheStatus,
            filterPromotional: selectionMode == .automatic
        )
    }

    /// True when `cachedOnly` is active and hid every playable stream that
    /// would otherwise be shown for the current add-on filter.
    static func cachedOnlyFilteredOutAllStreams(
        streams: [NuvioStream],
        groups: [AddonStreamGroup],
        selectedAddonId: String?,
        includeDebrid: Bool,
        cachedOnly: Bool,
        preserveAddonStreams: Bool,
        includeUnknownCacheStatus: Bool = true,
        displayedCount: Int
    ) -> Bool {
        guard cachedOnly, displayedCount == 0 else { return false }
        let unfiltered = playableStreams(
            streams: streams,
            groups: groups,
            selectedAddonId: selectedAddonId,
            includeDebrid: includeDebrid,
            cachedOnly: false,
            preserveAddonStreams: preserveAddonStreams,
            includeUnknownCacheStatus: includeUnknownCacheStatus,
            selectionMode: .manual
        )
        return !unfiltered.isEmpty
    }

    /// One line per add-on that could not be reached, for the empty panel.
    static func unreachableAddonsDetail(_ names: [String]) -> String {
        let issue = L10n.string("error_state_issue_addon_unreachable", fallback: "could not be reached")
        return names.map { "\($0) \(issue)" }.joined(separator: "\n")
    }

    static func showsCachedOnlyFilter(
        debridEnabled: Bool,
        cachedOnlyPreference: Bool,
        contentType: String
    ) -> Bool {
        SmartPlaybackSelector.effectiveCachedOnly(true, contentType: contentType)
            && (debridEnabled || cachedOnlyPreference)
    }

    /// Whether the empty panel offers the add-on settings: only when no add-on
    /// beyond the built-in ones is on, where nothing else on the panel leads anywhere.
    /// Add-ons that found nothing keep the panel as it is.
    static func offersAddonSettings(emptyReason: StreamsEmptyStateReason?) -> Bool {
        emptyReason == .noAddonsConfigured
    }

    /// Filter + sort result shown in the picker list.
    static func displayedStreams(
        streams: [NuvioStream],
        groups: [AddonStreamGroup],
        selectedAddonId: String?,
        sortOption: StreamSortOption,
        includeDebrid: Bool,
        cachedOnly: Bool = false,
        preserveAddonStreams: Bool = false,
        includeUnknownCacheStatus: Bool = false,
        selectionMode: SelectionMode = .manual,
        episodeTarget: StreamEpisodeTarget? = nil,
        preferAV1Sources: Bool? = nil,
        capability: AppleTVCapability = .current,
        applyingResultRules: Bool = true
    ) -> [NuvioStream] {
        let source = sourceStreams(streams: streams, groups: groups, selectedAddonId: selectedAddonId)
        let preservesEpisodeOrder = preserveAddonStreams && sortOption == .default
        let ordered = displayedStreams(
            tiers: episodeTiers(from: source, target: episodeTarget, selectionMode: selectionMode,
                                ownedLibraries: ownedLibraryNames(in: groups),
                                preserveAddonOrder: preservesEpisodeOrder),
            sortOption: sortOption,
            includeDebrid: includeDebrid,
            cachedOnly: cachedOnly,
            preserveAddonStreams: preserveAddonStreams,
            includeUnknownCacheStatus: includeUnknownCacheStatus,
            selectionMode: selectionMode,
            subtitleLanguages: [],
            preferAV1Sources: preferAV1Sources,
            capability: capability
        )
        // Settings → Connected Services → Result Management trims the lists
        // a viewer picks from. Auto-select ranks every source.
        // Link Preparation passes false: it is not a list a viewer sees.
        guard selectionMode == .manual, applyingResultRules else { return ordered }
        return DebridResultLimits(settings: ProfileSettings.current).applied(to: ordered)
    }

    private static func displayedStreams(
        tiers: [[NuvioStream]],
        sortOption: StreamSortOption,
        includeDebrid: Bool,
        cachedOnly: Bool,
        preserveAddonStreams: Bool,
        includeUnknownCacheStatus: Bool,
        selectionMode: SelectionMode,
        subtitleLanguages: [String],
        preferAV1Sources: Bool? = nil,
        capability: AppleTVCapability = .current
    ) -> [NuvioStream] {
        return tiers.flatMap { tier in
            let playable = SmartPlaybackSelector.playableStreams(
                from: tier,
                includeDebrid: includeDebrid,
                cachedOnly: cachedOnly,
                preserveAddonStreams: preserveAddonStreams || sortOption == .recommended,
                includeUnavailable: true,
                includeUnknownCacheStatus: includeUnknownCacheStatus,
                filterPromotional: selectionMode == .automatic,
                capability: capability
            )
            return sorted(
                playable,
                by: sortOption,
                preserveAddonStreams: preserveAddonStreams,
                subtitleLanguages: sortOption == .quality || sortOption == .recommended ? subtitleLanguages : [],
                preferAV1Sources: preferAV1Sources,
                capability: capability
            )
        }
    }

    /// Ordered, playable candidates used by every automatic playback entry point.
    /// Episode confidence is established before stream quality and cache filters
    /// can discard an exact but sparse-metadata result.
    static func automaticStreams(
        streams: [NuvioStream],
        groups: [AddonStreamGroup] = [],
        sortOption: StreamSortOption,
        includeDebrid: Bool,
        cachedOnly: Bool,
        preserveAddonStreams: Bool,
        includeUnknownCacheStatus: Bool = false,
        episodeTarget: StreamEpisodeTarget? = nil,
        preferredTags: StreamQualityTags? = nil,
        subtitleLanguages: [String] = [],
        preferAV1Sources: Bool? = nil,
        capability: AppleTVCapability = .current
    ) -> [NuvioStream] {
        let source = sourceStreams(streams: streams, groups: groups, selectedAddonId: nil)
        let preservesEpisodeOrder = preserveAddonStreams && sortOption == .default
        let displayed = displayedStreams(
            tiers: episodeTiers(from: source, target: episodeTarget, selectionMode: .automatic,
                                ownedLibraries: ownedLibraryNames(in: groups),
                                preserveAddonOrder: preservesEpisodeOrder),
            sortOption: sortOption,
            includeDebrid: includeDebrid,
            cachedOnly: cachedOnly,
            preserveAddonStreams: preserveAddonStreams,
            includeUnknownCacheStatus: includeUnknownCacheStatus,
            selectionMode: .automatic,
            subtitleLanguages: subtitleLanguages,
            preferAV1Sources: preferAV1Sources,
            capability: capability
        )
        var result = displayed.filter { $0.unavailabilityReason == nil && !$0.isNotPlayable }

        if let preferredTags,
           preferredTags.bingeGroup != nil || preferredTags.releaseFingerprint != nil {
            let firstTier = result.first.flatMap { episodeTarget?.match(for: $0) }
            if let matchingIndex = result.indices.first(where: { index in
                (preservesEpisodeOrder || episodeTarget?.match(for: result[index]) == firstTier)
                    && tags(result[index], match: preferredTags)
            }), matchingIndex > 0 {
                let matching = result.remove(at: matchingIndex)
                result.insert(matching, at: 0)
            }
        }
        return result
    }

    /// The viewer's own libraries: downloads, network shares, Jellyfin, Emby, and Plex.
    static let ownedLibraryAddonIds: Set<String> = ["local.downloads", "local.smb", "local.jellyfin", "local.emby", "local.plex"]

    /// Add-on names of the library groups in `groups`.
    static func ownedLibraryNames(in groups: [AddonStreamGroup]) -> Set<String> {
        Set(groups.filter { ownedLibraryAddonIds.contains($0.addonId) }.map(\.displayName))
    }

    private static func episodeTiers(
        from source: [NuvioStream],
        target: StreamEpisodeTarget?,
        selectionMode: SelectionMode,
        ownedLibraries: Set<String> = [],
        preserveAddonOrder: Bool = false
    ) -> [[NuvioStream]] {
        guard let target else { return [source] }
        if preserveAddonOrder {
            // Preserve the add-on's relative order across confirmed and episode-untagged
            // (e.g. Priority Mode / dynamic) streams while keeping explicit wrong-episode
            // mismatches out of automatic selection and at the bottom of the picker.
            var primary: [NuvioStream] = []
            var mismatch: [NuvioStream] = []
            for stream in source {
                if !ownedLibraries.contains(stream.addonName ?? ""),
                   target.match(for: stream) == .mismatch {
                    if selectionMode == .manual { mismatch.append(stream) }
                } else {
                    primary.append(stream)
                }
            }
            return mismatch.isEmpty ? [primary] : [primary, mismatch]
        }
        var confirmed: [NuvioStream] = []
        var unknown: [NuvioStream] = []
        var mismatch: [NuvioStream] = []
        for stream in source {
            // A library stream comes from the library's own entry for this
            // episode, though its label ("720p WEB-DL") rarely names it.
            if ownedLibraries.contains(stream.addonName ?? "") {
                confirmed.append(stream)
                continue
            }
            switch target.match(for: stream) {
            case .confirmed:
                confirmed.append(stream)
            case .unknown:
                unknown.append(stream)
            case .mismatch:
                if selectionMode == .manual { mismatch.append(stream) }
            }
        }
        return [confirmed, unknown, mismatch]
    }

    private static func tags(_ stream: NuvioStream, match preferred: StreamQualityTags) -> Bool {
        let tags = StreamQualityTags.parse(stream: stream)
        if let preferredGroup = preferred.bingeGroup,
           let group = tags.bingeGroup,
           preferredGroup.compare(group, options: .caseInsensitive) == .orderedSame {
            return true
        }
        if let preferredFingerprint = preferred.releaseFingerprint,
           let fingerprint = tags.releaseFingerprint,
           preferredFingerprint.compare(fingerprint, options: .caseInsensitive) == .orderedSame {
            return true
        }
        return false
    }

    private static func subtitleRank(_ stream: NuvioStream, languages: [String]) -> Int {
        for (index, language) in languages.enumerated()
        where !SmartPlaybackSelector.matchingSubtitles(in: stream, languages: [language]).isEmpty {
            return index
        }
        return languages.count
    }

    /// Constant-size cache key. Repository revision captures every publication,
    /// including metadata/subtitle changes with unchanged stream ids and counts.
    static func cacheKey(
        revision: UInt64,
        selectedAddonId: String?,
        sortOption: StreamSortOption,
        includeDebrid: Bool,
        cachedOnly: Bool = false,
        preserveAddonStreams: Bool = false,
        episodeTarget: StreamEpisodeTarget? = nil,
        preferAV1Sources: Bool = false,
        usenetOrder: Int = 0,
        usenetPlayedFirst: Bool = false
    ) -> StreamPickerListCacheKey {
        StreamPickerListCacheKey(
            revision: revision,
            selectedAddonId: selectedAddonId,
            sortOption: sortOption,
            includeDebrid: includeDebrid,
            cachedOnly: cachedOnly,
            preserveAddonStreams: preserveAddonStreams,
            episodeTarget: episodeTarget,
            preferAV1Sources: preferAV1Sources,
            usenetOrder: usenetOrder,
            usenetPlayedFirst: usenetPlayedFirst
        )
    }

    /// Re-orders streams for the chosen sort matching Android TV's `DirectDebridStreamFilter.compareFacts`.
    /// `.default` preserves the add-on's own order for valid streams while sinking unknown/0-res items
    /// unless `preserveAddonStreams` is true, which strictly preserves the add-on's exact output order.
    /// `.quality` (Android's QUALITY_DESC) orders:
    ///   1. Resolution DESC (2160 > 1440 > 1080 > 720 > 576 > 480 > 360 > 0)
    ///   2. AV1 preference (when enabled and device supports native AV1 hardware decode)
    ///   3. Release Quality DESC (Remux > BluRay > Web-DL > WebRip > HDRip > HD-Rip > DVDRip > HDTV > Cam/TS/TC/SCR > UNKNOWN)
    ///   4. Size bytes DESC
    ///   5. Apple TV hardware acceleration (AV1 check for 4K)
    ///   6. Stable original offset
    static func sorted(
        _ streams: [NuvioStream],
        by option: StreamSortOption,
        preserveAddonStreams: Bool = false,
        subtitleLanguages: [String] = [],
        preferAV1Sources: Bool? = nil,
        capability: AppleTVCapability = .current,
        unavailabilityReason: (NuvioStream) -> String? = { $0.unavailabilityReason }
    ) -> [NuvioStream] {
        if preserveAddonStreams && option == .default {
            return streams
        }
        // Action / informational items remain anchored at their returned positions,
        // while playable video streams are sorted around them.
        let actionItemIndices = streams.enumerated().filter { $0.element.isNotPlayable }
        if !actionItemIndices.isEmpty {
            let playableOnly = streams.filter { !$0.isNotPlayable }
            let sortedPlayable = sortPlayableStreams(
                playableOnly,
                by: option,
                preserveAddonStreams: preserveAddonStreams,
                subtitleLanguages: subtitleLanguages,
                preferAV1Sources: preferAV1Sources,
                capability: capability,
                unavailabilityReason: unavailabilityReason
            )
            var result = sortedPlayable
            for item in actionItemIndices {
                let insertIndex = min(item.offset, result.count)
                result.insert(item.element, at: insertIndex)
            }
            return result
        }
        return sortPlayableStreams(
            streams,
            by: option,
            preserveAddonStreams: preserveAddonStreams,
            subtitleLanguages: subtitleLanguages,
            preferAV1Sources: preferAV1Sources,
            capability: capability,
            unavailabilityReason: unavailabilityReason
        )
    }

    private static func sortPlayableStreams(
        _ streams: [NuvioStream],
        by option: StreamSortOption,
        preserveAddonStreams: Bool = false,
        subtitleLanguages: [String] = [],
        preferAV1Sources: Bool? = nil,
        capability: AppleTVCapability = .current,
        unavailabilityReason: (NuvioStream) -> String?
    ) -> [NuvioStream] {
        // Parse sort facts once per stream, not on every O(n log n) comparison.
        // Keep mode-specific work out of modes that do not use it.
        let effectivePreferAV1 = capability.shouldPreferAV1Sources(preferenceOverride: preferAV1Sources)
        let needsResolution = !preserveAddonStreams || option == .quality || option == .default || option == .recommended
        let needsHardwareCheck = option == .quality && !capability.supportsAV1HardwareDecode
            && (ProfileSettings.current.object(forKey: SettingsKey.preferHardwareDecodedStreams) as? Bool ?? true)
        let preferRecommendedHardware = option == .recommended
            && (ProfileSettings.current.object(forKey: SettingsKey.preferHardwareDecodedStreams) as? Bool ?? true)
        let entries = streams.enumerated().map { entry in
            let stream = entry.element
            let resolutionValue = needsResolution ? resolution(for: stream) : 0
            let needsTags = option == .recommended || (effectivePreferAV1 && option == .quality)
            let tags = needsTags ? StreamQualityTags.parse(stream: stream) : StreamQualityTags()
            let hasKnownCodec = tags.isAV1 || tags.isHEVC || tags.isAVC
            let isBad = (!preserveAddonStreams || option == .default || option == .recommended)
                && (SmartPlaybackSelector.isLowQualityOrTicketStream(stream) || resolutionValue == 0)
            return (
                offset: entry.offset,
                element: stream,
                resolution: resolutionValue,
                isBad: isBad,
                isAvailable: option != .recommended || unavailabilityReason(stream) == nil,
                isAV1: effectivePreferAV1 && tags.isAV1,
                quality: option == .quality || option == .recommended ? streamQuality(for: stream) : DebridStreamQuality.unknown,
                size: option == .quality || option == .size || option == .recommended ? sizeBytes(for: stream) : 0,
                recommendedTags: tags,
                recommendedHardware: hasKnownCodec ? (tags.isHardwareAccelerated(on: capability) ? 1 : -1) : 0,
                recommendedCached: option == .recommended && stream.isLikelyCached,
                recommendedAudio: option == .recommended ? recommendedAudioRank(for: stream) : 0,
                hardwareAccelerated: needsHardwareCheck && resolutionValue >= 2160
                    ? StreamQualityTags.parse(stream: stream).isHardwareAccelerated(on: capability) : false,
                subtitleRank: subtitleLanguages.isEmpty ? Int.max : subtitleRank(stream, languages: subtitleLanguages)
            )
        }

        switch option {
        case .recommended:
            return entries.sorted {
                if $0.isAvailable != $1.isAvailable { return $0.isAvailable && !$1.isAvailable }
                if $0.isBad != $1.isBad { return !$0.isBad && $1.isBad }
                if $0.resolution != $1.resolution { return $0.resolution > $1.resolution }
                if effectivePreferAV1, $0.isAV1 != $1.isAV1 { return $0.isAV1 && !$1.isAV1 }
                let hdr0 = $0.recommendedTags.isDolbyVision ? 2 : ($0.recommendedTags.isHDR ? 1 : 0)
                let hdr1 = $1.recommendedTags.isDolbyVision ? 2 : ($1.recommendedTags.isHDR ? 1 : 0)
                if hdr0 != hdr1 { return hdr0 > hdr1 }
                if $0.quality != $1.quality { return $0.quality > $1.quality }
                if $0.recommendedAudio != $1.recommendedAudio { return $0.recommendedAudio > $1.recommendedAudio }
                if preferRecommendedHardware {
                    let hw0 = $0.recommendedHardware
                    let hw1 = $1.recommendedHardware
                    if hw0 != hw1 { return hw0 > hw1 }
                }
                let cached0 = $0.recommendedCached
                let cached1 = $1.recommendedCached
                if cached0 != cached1 { return cached0 && !cached1 }
                if $0.size != $1.size { return $0.size > $1.size }
                if $0.subtitleRank != $1.subtitleRank { return $0.subtitleRank < $1.subtitleRank }
                return $0.offset < $1.offset
            }.map(\.element)
        case .default:
            return entries.sorted {
                let bad0 = $0.isBad
                let bad1 = $1.isBad
                if bad0 != bad1 {
                    return !bad0 && bad1
                }
                return $0.offset < $1.offset
            }.map(\.element)
        case .quality:
            return entries.sorted {
                let res0 = $0.resolution
                let res1 = $1.resolution
                if !preserveAddonStreams {
                    let bad0 = $0.isBad
                    let bad1 = $1.isBad
                    if bad0 != bad1 {
                        return !bad0 && bad1
                    }
                }
                // Tier 1: Resolution DESC (Android DebridStreamSortKey.RESOLUTION)
                if res0 != res1 {
                    return res0 > res1
                }
                // Tier 2: Prefer AV1 sources on devices with native hardware AV1 decode
                if effectivePreferAV1, $0.isAV1 != $1.isAV1 {
                    return $0.isAV1 && !$1.isAV1
                }
                // Tier 3: Release Quality DESC (Android DebridStreamSortKey.QUALITY)
                let q0 = $0.quality
                let q1 = $1.quality
                if q0 != q1 {
                    return q0 > q1
                }
                // Tier 4: Size bytes DESC (Android DebridStreamSortKey.SIZE)
                let s0 = $0.size
                let s1 = $1.size
                if s0 != s1 {
                    return s0 > s1
                }
                // Tier 5: Hardware decode capability check (Apple TV AV1 decode at 4K)
                if res0 >= 2160, needsHardwareCheck {
                    let hw0 = $0.hardwareAccelerated
                    let hw1 = $1.hardwareAccelerated
                    if hw0 != hw1 {
                        return hw0 && !hw1
                    }
                }
                if $0.subtitleRank != $1.subtitleRank {
                    return $0.subtitleRank < $1.subtitleRank
                }
                // Tier 6: Preserved original offset
                return $0.offset < $1.offset
            }.map(\.element)
        case .size:
            return entries.sorted {
                if !preserveAddonStreams {
                    let bad0 = $0.isBad
                    let bad1 = $1.isBad
                    if bad0 != bad1 {
                        return !bad0 && bad1
                    }
                }
                let s0 = $0.size
                let s1 = $1.size
                if s0 != s1 {
                    return s0 > s1
                }
                return $0.offset < $1.offset
            }.map(\.element)
        case .name:
            return entries.sorted {
                if !preserveAddonStreams {
                    let bad0 = $0.isBad
                    let bad1 = $1.isBad
                    if bad0 != bad1 {
                        return !bad0 && bad1
                    }
                }
                let c = ($0.element.name ?? "").localizedCaseInsensitiveCompare($1.element.name ?? "")
                if c != .orderedSame {
                    return c == .orderedAscending
                }
                return $0.offset < $1.offset
            }.map(\.element)
        }
    }

    /// A best-effort ranking of *declared* audio formats. Metadata can be
    /// missing or incorrect and does not describe the user's sound system.
    static func recommendedAudioRank(for stream: NuvioStream) -> Int {
        let text = [stream.name, stream.description, stream.filename].compactMap { $0 }.joined(separator: " ").lowercased()
        func matches(_ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }
        if matches(#"\batmos\b"#) { return 5 }
        if matches(#"\btrue[ ._-]*hd\b|\bdts[ ._-]*hd\b|\bdts[ ._-]*x\b"#) { return 4 }
        if matches(#"\bddp(?:[ ._-]?[0-9])?\b|\be[ ._-]?ac[ ._-]?3\b|\bdd\+"#) { return 3 }
        if matches(#"\bac[ ._-]?3\b|\bdts\b|\baac\b|\bdolby[ ._-]+digital\b"#) { return 2 }
        if matches(#"\bstereo\b|\b2[.]0\b"#) { return 1 }
        return 0
    }

    /// Whether an add-on ranked above the one that supplies `firstRow` is still loading.
    /// The Default sort keeps add-on order, so that add-on's sources would go above
    /// `firstRow`. Other sorts, and a single add-on's filter, never wait.
    static func higherRankedAddonStillLoading(
        sortOption: StreamSortOption,
        selectedAddonId: String?,
        groups: [AddonStreamGroup],
        firstRow: NuvioStream?
    ) -> Bool {
        guard sortOption == .default, selectedAddonId == nil, let firstRow,
              let rowGroup = groups.firstIndex(where: { group in
                  group.streams.contains { $0.id == firstRow.id }
              })
        else { return false }
        return groups[..<rowGroup].contains(where: \.isLoading)
    }

    /// One candidate per known resolution, in descending resolution order.
    /// Input is already ranked and filtered for the current source scope.
    static func recommendedByResolution(from streams: [NuvioStream]) -> [(resolution: Int, stream: NuvioStream)] {
        var seen = Set<Int>()
        var picks: [(resolution: Int, stream: NuvioStream)] = []
        for stream in streams where !stream.isNotPlayable && stream.unavailabilityReason == nil {
            let value = resolution(for: stream)
            guard value > 0, seen.insert(value).inserted else { continue }
            picks.append((value, stream))
        }
        return picks.sorted { $0.resolution > $1.resolution }
    }

    /// Best-effort resolution parsed from a stream's release metadata (2160/1440/1080/720/576/480/360),
    /// 0 when unknown so untagged streams sink to the bottom of a Quality sort.
    static func resolution(for stream: NuvioStream) -> Int {
        let tags = StreamQualityTags.parse(stream: stream)
        if tags.resolution > 0 { return tags.resolution }
        return SmartPlaybackSelector.inferredResolution(for: stream)
    }

    /// Release quality tier matching Android TV's `DebridStreamQuality`.
    static func streamQuality(for stream: NuvioStream) -> DebridStreamQuality {
        let text = "\(stream.name ?? "") \(stream.description ?? "") \(stream.filename ?? "")"
        return StreamQualityTags.quality(in: text)
    }

    /// Best-effort file size in bytes matching Android TV's `StreamTextSizeParser`:
    /// structured videoSize field first, then free-text parsing as last resort.
    static func sizeBytes(for stream: NuvioStream) -> Int64 {
        if let videoSize = stream.videoSize, videoSize > 0 {
            return videoSize
        }
        let text = "\(stream.description ?? "") \(stream.name ?? "")"
        let pattern = #"(\d+(?:[.,]\d+)?)\s*(TB|GB|MB|KB)\b"#
        guard let match = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else {
            return 0
        }
        let token = String(text[match])
        let number = token.replacingOccurrences(of: ",", with: ".")
            .components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
            .first { Double($0) != nil }
            .flatMap(Double.init) ?? 0
        let unit = token.uppercased()
        let multiplier: Double
        if unit.contains("TB") { multiplier = 1_099_511_627_776 }
        else if unit.contains("GB") { multiplier = 1_073_741_824 }
        else if unit.contains("MB") { multiplier = 1_048_576 }
        else { multiplier = 1024 }
        return Int64(number * multiplier)
    }
}

/// Small Equatable key used by the picker cache. It deliberately contains no
/// stream URLs, descriptions, or subtitle payloads, so focus changes are O(1).
struct StreamPickerListCacheKey: Equatable {
    let revision: UInt64
    let selectedAddonId: String?
    let sortOption: StreamSortOption
    let includeDebrid: Bool
    var cachedOnly: Bool = false
    var preserveAddonStreams: Bool = false
    var episodeTarget: StreamEpisodeTarget? = nil
    var preferAV1Sources: Bool = false
    /// `UsenetAvailabilityChecker.orderRevision` and Played Releases First.
    var usenetOrder: Int = 0
    var usenetPlayedFirst: Bool = false
}

private enum TvDetailsFocusSection: Hashable {
    case actions
    case episodes
    case parentalGuide
    case cast
    case related
    case network
    case production
    case comments
}

private enum TvDetailsLowerSection: Hashable {
    case configured(TVDetailsSection)
    case parentalGuide

    var scrollTopKey: String {
        switch self {
        case .configured(let section):
            return String(describing: section)
        case .parentalGuide:
            return "parentalGuide"
        }
    }
}

private final class TvDetailsEpisodeFocusMemory {
    var generation = 0
    /// The episode control the strip last reported focused.
    var focusedKey: String?
}

/// Details asking the episode strip to put focus on an episode control, a new generation each
/// time. One that a strip only now built finds is applied if it is under a second old.
struct TvEpisodeFocusRequest: Equatable {
    var key: String?
    var generation = 0
    var issuedAt = ProcessInfo.processInfo.systemUptime

    var isFresh: Bool { ProcessInfo.processInfo.systemUptime - issuedAt < 1 }
}

struct TvDetailsContent: View {
    let uiState: DetailsUiState
    var libraryWatchedContext: LibraryWatchedContext? = nil
    var initialPlayRequestID: UInt? = nil
    var initialFocusEpisode: DetailsEpisodeFocus? = nil
    var initialFocusTarget: DetailsFocusTarget? = nil
    var initialFocusPersonName: String? = nil
    var onFocusRequestFinished: ((DetailsFocusTarget) -> Void)? = nil
    /// The id the screen was opened with. An AniList card of a later season opens the whole
    /// series on that season's tab.
    var openedID: String? = nil
    var onInitialPlayRequestConsumed: ((UInt) -> Void)? = nil
    let onPlayClick: () -> Void
    var onPlayManually: (() -> Void)? = nil
    var onHostWatchParty: ((NuvioVideo?) -> Void)? = nil
    let onEpisodeSelected: (NuvioVideo) -> Void
    var onEpisodePlayManually: ((NuvioVideo) -> Void)? = nil
    var onEpisodeMenuPresented: ((Bool) -> Void)? = nil
    let onWatchlistClick: () -> Void
    let onWatchedClick: () -> Void
    let onShareClick: () -> Void
    let onTrailerClick: (Double?) -> Void
    var onOpenTitle: ((String, String, DetailsFocusTarget?, [RelatedTitle]?, [TmdbPersonMetadata], [MetaCompany], SimklTitleRatings?, TmdbMovieCollection?) -> Void)? = nil
    var onOpenProduction: ((MetaCompany, DetailsFocusTarget?, [RelatedTitle]?, [TmdbPersonMetadata], [MetaCompany], SimklTitleRatings?) -> Void)? = nil
    var onOpenPerson: ((TmdbPersonMetadata, DetailsFocusTarget?, [RelatedTitle]?, [TmdbPersonMetadata], [MetaCompany], SimklTitleRatings?, Bool) -> Void)? = nil
    var onCommentSelect: ((TraktCommentReview) -> Void)? = nil
    var onSynopsisSelect: ((String, String) -> Void)? = nil
    let onBack: () -> Void

    @FocusState private var actionFocus: DetailsActionFocus?
    @FocusState private var parentalGuideFocus: String?
    @FocusState private var castHeaderFocus: DetailsCastHeaderFocus?
    @FocusState private var collectionCardFocus: String?
    @FocusState private var relatedCardFocus: String?
    @FocusState private var castCardFocus: String?
    @FocusState private var networkCardFocus: String?
    @FocusState private var productionCardFocus: String?
    /// Whether an episode control holds focus. Read by the body instead of the focused
    /// episode, which changes on every move along the strip and would redraw all of Details
    /// with it.
    @State private var isEpisodeFocused = false
    /// The content fades in over a backdrop shown at once.
    @State private var isContentRevealed = false
    /// Counts episode focus changes, so a delayed "focus left the episodes" can tell whether
    /// focus came back meanwhile, and holds the episode control the strip last reported focused.
    /// A reference, so neither redraws anything.
    @State private var episodeFocusMemory = TvDetailsEpisodeFocusMemory()
    /// The episode strip holds its episodes' focus and Details only hears of it, so a move along
    /// the strip redraws the strip, not all of Details. Details puts focus on an episode by asking the strip.
    @State private var episodeFocusRequest = TvEpisodeFocusRequest()
    /// The section that currently owns focus. Other sections expose only their
    /// remembered entry anchor, matching Settings' pre-spatial focus lock.
    @State private var focusedDetailsSection: TvDetailsFocusSection = .actions
    /// Details' scroll view and where each lower section starts in it, for moving to the section
    /// focus goes to (tvOS doesn't scroll Details).
    @State private var detailsSectionTops = TVScrollTops()
    @State private var isChoosingWatchPartyEpisode = false
    /// Settings → Integrations → AniList: which AniList entry and episode the play target is.
    @State private var aniListTarget: AniListScrobbler.Target?
    @State private var showingAniListMenu = false
    @State private var showingAniListScore = false
    @State private var malID: Int?
    @State private var malStatus: MALAccount.ListStatus?
    @State private var showingMALMenu = false
    @State private var showingMALScore = false
    @State private var kitsuID: Int?
    @State private var kitsuEntry: KitsuAccount.Entry?
    @State private var showingKitsuMenu = false
    @State private var showingKitsuScore = false
    @State private var ratingTrackers: [RatingTracker] = []
    @State private var trackerRatings: [RatingTracker: Int] = [:]
    @State private var showingRatingTrackerDialog = false
    @State private var showingRatingValueDialog = false
    @State private var activeRatingTracker: RatingTracker?

    /// The Kitsu button's menus, joined to the MAL button's (one modifier in the body's chain).
    private func kitsuMenus(_ meta: NuvioMeta) -> TvDetailsKitsuMenus {
        TvDetailsKitsuMenus(
            title: aniListTarget?.label ?? meta.name,
            entryID: aniListTarget?.entryID,
            kitsuEntry: aniListTarget?.kitsuID ?? (AnimeSource.isKitsuTitle(meta.id) ? AnimeSource.kitsuID(from: meta.id) : nil),
            kitsuID: $kitsuID,
            entry: $kitsuEntry,
            showingMenu: $showingKitsuMenu,
            showingScore: $showingKitsuScore
        )
    }

    private func ratingMenus(_ meta: NuvioMeta) -> TvDetailsRatingMenus {
        TvDetailsRatingMenus(
            meta: meta,
            aniListTarget: aniListTarget,
            malID: malID,
            malStatus: malStatus,
            kitsuID: kitsuID,
            kitsuEntry: kitsuEntry,
            availableTrackers: $ratingTrackers,
            trackerRatings: $trackerRatings,
            showingTrackerDialog: $showingRatingTrackerDialog,
            showingValueDialog: $showingRatingValueDialog,
            activeTracker: $activeRatingTracker
        )
    }
    @State private var consumedInitialPlayRequestID: UInt?
    @State private var detailsFocusMoveGeneration = 0
    @State private var pendingPlayFocusGeneration: Int?
    @State private var focusRestoreTarget: DetailsFocusTarget?
    @State private var focusRestoreAttemptTarget: DetailsFocusTarget?
    @State private var focusRestoreGeneration = 0
    @State private var focusRestoreSectionIsMounted = false
    @State private var mountedFocusTargetKinds: Set<DetailsFocusTargetKind> = []
    @State private var restoredCastFocusTarget: DetailsFocusTarget?
    @State private var restoredCastFocusItemID: String?
    @State private var restoredCastFocusGeneration = 0
    @State private var isSettingFocusRestoreFallback = false
    /// Episode control to re-focus once the stream picker closes, captured when
    /// this content gets disabled. Same approach Home uses for the card you
    /// left when entering Details — see `restoreEpisodeFocus`.
    @State private var restoreEpisodeKey: String?
    @State private var pendingDirectEpisodeScroll = false
    @State private var restoreGeneration = 0
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(SettingsKey.shuffleAllSeries) private var shuffleAllSeries = false
    /// Redraws the Shuffle button after it's turned on or off.
    @State private var shuffleRevision = 0
    @AppStorage(SettingsKey.smartStreamSelection) private var smartStreamSelection = false
    @AppStorage(SettingsKey.reuseLastLink) private var reuseLastLink = false
    @AppStorage(SettingsKey.trailersEnabled) private var trailersEnabled = true
    @AppStorage(SettingsKey.backgroundTrailersEnabled) private var backgroundTrailersEnabled = true
    @AppStorage(SettingsKey.trailerSound) private var trailerSound = false
    @AppStorage(SettingsKey.trailerDelay) private var trailerDelay = 7
    @AppStorage(SettingsKey.trailerSource) private var trailerSourceRaw = TrailerSourceMode.auto.rawValue
    @AppStorage(SettingsKey.trailerLanguage) private var trailerLanguageRaw = TrailerLanguagePreference.autoValue
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = "Modern"
    @AppStorage(SettingsKey.detailsActionsBelowInfo) private var detailsActionsBelowInfo = false
    private var showsActionsBelowInfo: Bool {
        // Read `@AppStorage` so SwiftUI updates immediately when toggled in Settings.
        _ = detailsActionsBelowInfo
        let stored = ProfileSettings.current.object(forKey: SettingsKey.detailsActionsBelowInfo) as? Bool
        return DetailsActionButtonLook.actionsBelowInfo(storedValue: stored, homeLayout: homeLayout)
    }
    @AppStorage(SettingsKey.detailsShowPoster) private var detailsShowPoster = false
    @AppStorage(SettingsKey.detailsShowParentalGuide) private var detailsShowParentalGuide = false
    /// The sections below the first screen (episodes, cast, more like this…) are built a moment
    /// after Details opens, once its transition is over: the top part fills the first screen,
    /// and building everything at once held the opening transition up for 150-250 ms. Opened
    /// with focus going to an episode (calendar, Continue Watching), they are built at once.
    ///
    /// They then come one at a time, a short step apart: all of them in one frame (the episode
    /// cards, the cast, the posters of More Like This, the companies, the comments) held Details
    /// up for 260-320 ms just as focus landed on Play. `Int.max` once all are built.
    ///
    /// They start once focus has landed in the action row and its animation is over: started
    /// at a fixed 300 ms, they came just as focus landed on Play (380-650 ms after opening) and
    /// made it jerk. At the latest `lowerSectionsLatest` after opening.
    ///
    /// After the first one, a section is built only while focus rests: built while focus moved
    /// down (often within a second of opening), they made that scroll carry 30-47 cards. The
    /// section below the one focus moves into is built at once, so there is always somewhere to
    /// go down to.
    @State private var builtLowerSectionCount = 0
    private static let lowerSectionsAfterFocus: UInt64 = 160_000_000
    private static let lowerSectionsFocusRest: CFTimeInterval = 0.3
    private static let lowerSectionsLatest: UInt64 = 900_000_000
    private static let lowerSectionStep: UInt64 = 45_000_000
    @State private var configuredDetailsSections: [TVDetailsSection] = TVDetailsSectionOrder.currentOrder()
    @State private var disabledDetailsSections: Set<TVDetailsSection> = TVDetailsSectionOrder.disabledSections()

    private var activeDetailsSections: [TVDetailsSection] {
        configuredDetailsSections.filter { !disabledDetailsSections.contains($0) }
    }

    private var hasParentalGuide: Bool {
        detailsShowParentalGuide && !uiState.parentalGuide.isEmpty
    }

    private var activeLowerSections: [TvDetailsLowerSection] {
        var sections = activeDetailsSections.map(TvDetailsLowerSection.configured)
        guard hasParentalGuide else { return sections }
        if let castIndex = sections.firstIndex(of: .configured(.cast)) {
            sections.insert(.parentalGuide, at: castIndex)
        } else if let episodesIndex = sections.firstIndex(of: .configured(.episodes)) {
            sections.insert(.parentalGuide, at: episodesIndex + 1)
        } else {
            sections.insert(.parentalGuide, at: 0)
        }
        return sections
    }
    /// Holds Details' background trailer player via `@StateObject` so body rebuilds never
    /// allocate a throwaway `AVPlayer`, and offloads item teardown off the main thread.
    @StateObject private var trailerPlayerHolder = TvDetailsTrailerPlayerHolder()
    private var trailerPlayer: AVPlayer? { trailerPlayerHolder.player }
    /// The trailer paused because Details scrolled down (see `updateTrailerParkingForScroll`).
    @State private var isTrailerParkedForScroll = false
    @State private var isTrailerPlaying = false
    @State private var isTrailerRenderReady = false
    @State private var trailerCaptions: [NuvioSubtitle] = []
    @State private var isFullscreenTrailerPresented = false
    @State private var didStopTrailerManually = false
    @State private var trailerTask: Task<Void, Never>? = nil
    /// Bumped whenever a watched mark or a progress write lands. Resume progress
    /// is read straight from the stores below rather than from `uiState`, so
    /// without this the episode strip keeps drawing the bar it rendered with —
    /// marking an episode watched cleared the stores but nothing re-read them.
    @State private var progressRevision = 0
    @State private var scrollOffset: CGFloat = 0
    @State private var hasAppearedBefore = false
    /// Details just opened (or came back) asking for Play, and focus hasn't come to the actions
    /// yet (`keepAskingForPlay`, `settleOpeningPlayFocus`).
    @State private var openingPlayFocusPending = false
    /// Opened from the calendar before the title listed that episode (a
    /// cached copy shows first): focus it once the full title arrives.
    @State private var calendarFocusPending = false
    @State private var reentryProgressRefreshPending = false
    @StateObject private var episodeCache = TvDetailsEpisodeCache()

    private func isBackgroundTrailerAllowed(hasHandoff: Bool = false) -> Bool {
        guard trailersEnabled && backgroundTrailersEnabled && !didStopTrailerManually && isEnabled else { return false }
        return true
    }

    private func scheduleBackgroundTrailer(for meta: NuvioMeta, skipDelay: Bool = false) {
        trailerPlayerHolder.latestMeta = meta
        trailerTask?.cancel()
        let handoff = TrailerPlaybackHandoff.shared.takeHandoff(for: meta.id)
        let hasHandoff = handoff != nil
        guard isBackgroundTrailerAllowed(hasHandoff: hasHandoff) else {
            stopBackgroundTrailer(manual: false)
            return
        }
        trailerPlayerHolder.delayCompleted = skipDelay || hasHandoff

        trailerTask = Task { @MainActor in
            if !skipDelay && !hasHandoff {
                let delaySeconds = max(0, trailerDelay)
                if delaySeconds > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(delaySeconds) * 1_000_000_000)
                }
            }
            trailerPlayerHolder.delayCompleted = true
            guard !Task.isCancelled, isBackgroundTrailerAllowed(hasHandoff: hasHandoff) else { return }

            let targetMeta = trailerPlayerHolder.latestMeta ?? meta
            let playbackSource: TrailerPlaybackSource?
            if let source = handoff?.playbackSource {
                playbackSource = source
            } else {
                playbackSource = await YouTubeTrailerResolver.shared.resolvePreview(for: targetMeta)
            }

            guard !Task.isCancelled, isBackgroundTrailerAllowed(hasHandoff: hasHandoff) else { return }

            let diagToken = TrailerPlaybackDiagnostics.shared.recordResolution(
                meta: targetMeta,
                context: "Details Background",
                source: playbackSource
            )
            guard let playbackSource else { return }

            await startResolvedTrailerSource(
                playbackSource,
                token: diagToken,
                handoffTime: handoff?.time,
                soundEnabled: trailerSound,
                requireBackgroundAllowed: true,
                hasHandoff: hasHandoff
            )
        }
    }

    private func presentFullscreenTrailer() {
        isTrailerParkedForScroll = false
        if trailerPlayerHolder.isTrailerUnavailable {
            // The trailer held doesn't play: look for one again.
            stopBackgroundTrailer(manual: false)
        }
        if isTrailerPlaying, trailerPlayerHolder.player != nil, trailerPlayerHolder.currentItem != nil {
            trailerPlayerHolder.setSoundEnabled(true, activateAudioSession: true)
            trailerPlayerHolder.play()
            withAnimation(.easeInOut(duration: 0.22)) {
                isFullscreenTrailerPresented = true
            }
        } else if let meta = uiState.meta {
            trailerPlayerHolder.ensurePlayer()
            withAnimation(.easeInOut(duration: 0.22)) {
                isFullscreenTrailerPresented = true
            }
            startFullscreenTrailer(for: meta)
        }
    }

    private func dismissFullscreenTrailer() {
        withAnimation(.easeInOut(duration: 0.22)) {
            isFullscreenTrailerPresented = false
        }
        if trailerPlayerHolder.player != nil {
            trailerPlayerHolder.setSoundEnabled(trailerSound, activateAudioSession: trailerSound)
        }
        if !isBackgroundTrailerAllowed() {
            stopBackgroundTrailer(manual: false)
        } else if isTrailerPlaying {
            // Paused in fullscreen, it would stay behind Details as a still picture.
            trailerPlayerHolder.play()
        }
        DispatchQueue.main.async { updateTrailerParkingForScroll() }
        DispatchQueue.main.async {
            actionFocus = .trailer
        }
    }

    private func startFullscreenTrailer(for meta: NuvioMeta) {
        trailerPlayerHolder.latestMeta = meta
        trailerTask?.cancel()
        let handoff = TrailerPlaybackHandoff.shared.takeHandoff(for: meta.id)
        trailerTask = Task { @MainActor in
            let targetMeta = trailerPlayerHolder.latestMeta ?? meta
            let playbackSource: TrailerPlaybackSource?
            if let source = handoff?.playbackSource {
                playbackSource = source
            } else {
                playbackSource = await trailerPlayerHolder.findTrailer {
                    if let source = await YouTubeTrailerResolver.shared.resolve(for: targetMeta) {
                        return source
                    }
                    return await YouTubeTrailerResolver.shared.resolvePreview(for: targetMeta)
                }
            }

            guard !Task.isCancelled else { return }

            let diagToken = TrailerPlaybackDiagnostics.shared.recordResolution(
                meta: targetMeta,
                context: "Details Fullscreen",
                source: playbackSource
            )
            guard let playbackSource else { return }

            await startResolvedTrailerSource(
                playbackSource,
                token: diagToken,
                handoffTime: handoff?.time,
                soundEnabled: true,
                requireBackgroundAllowed: false,
                hasHandoff: handoff != nil
            )
        }
    }

    @MainActor
    private func startResolvedTrailerSource(
        _ playbackSource: TrailerPlaybackSource,
        token: UUID,
        handoffTime: Double?,
        soundEnabled: Bool,
        requireBackgroundAllowed: Bool,
        hasHandoff: Bool
    ) async {
        trailerPlayerHolder.diagnosticObserver?.invalidate()
        trailerPlayerHolder.diagnosticObserver = nil
        let needsHandoffSeek = (handoffTime ?? 0) > 0.1
        let result = await trailerPlayerHolder.prepareAndLoad(
            itemBuilder: { playbackSource.makePlayerItem() },
            soundEnabled: soundEnabled,
            shouldPlay: !needsHandoffSeek
        )
        switch result {
        case .invalidItem:
            TrailerPlaybackDiagnostics.shared.recordPlaybackFailed(token: token, errorDescription: "Invalid trailer URL")
            guard !Task.isCancelled else { return }
            await trailerPlayerHolder.watchLoading(of: nil)
            return
        case .cancelled:
            return
        case .ready(let player, let item):
            guard !Task.isCancelled else {
                trailerPlayerHolder.detachAndReleasePlayer()
                return
            }
            if requireBackgroundAllowed, !isBackgroundTrailerAllowed(hasHandoff: hasHandoff) {
                trailerPlayerHolder.detachAndReleasePlayer()
                return
            }

            trailerPlayerHolder.diagnosticObserver = TrailerAVPlayerDiagnosticObserver(item: item, token: token)
            trailerPlayerHolder.activeSource = playbackSource
            trailerPlayerHolder.latestPlaybackSource = playbackSource
            trailerCaptions = playbackSource.captions
            trailerPlayerHolder.latestPlaybackSeconds = 0
            trailerPlayerHolder.trackPlaybackTime(on: player, item: item)

            if needsHandoffSeek, let handoffTime {
                await player.seek(
                    to: CMTime(seconds: handoffTime, preferredTimescale: 600),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero
                )
                guard !Task.isCancelled else {
                    if trailerPlayerHolder.player === player {
                        trailerPlayerHolder.detachAndReleasePlayer()
                    }
                    return
                }
                if requireBackgroundAllowed || !isFullscreenTrailerPresented,
                   !isBackgroundTrailerAllowed(hasHandoff: hasHandoff) {
                    if trailerPlayerHolder.player === player {
                        trailerPlayerHolder.detachAndReleasePlayer()
                    }
                    return
                }
                trailerPlayerHolder.setSoundEnabled(soundEnabled, activateAudioSession: soundEnabled)
                trailerPlayerHolder.play()
            } else {
                if requireBackgroundAllowed || !isFullscreenTrailerPresented,
                   !isBackgroundTrailerAllowed(hasHandoff: hasHandoff) {
                    if trailerPlayerHolder.player === player {
                        trailerPlayerHolder.detachAndReleasePlayer()
                    }
                    return
                }
                if soundEnabled {
                    PlaybackAudioSession.activateMoviePlayback()
                }
            }
            isTrailerPlaying = true
            await trailerPlayerHolder.watchLoading(of: item)
        }
    }

    private func trailerMetadataIdentity(for meta: NuvioMeta) -> String {
        let streams = meta.trailerStreams?.map(\.url).joined(separator: ",") ?? ""
        let ytIds = meta.trailerYtIds?.joined(separator: ",") ?? ""
        return "\(meta.id)\u{1f}\(meta.imdbId ?? "")\u{1f}\(streams)\u{1f}\(ytIds)"
    }

    private func stopBackgroundTrailer(manual: Bool) {
        trailerTask?.cancel()
        trailerTask = nil
        trailerPlayerHolder.delayCompleted = false
        trailerPlayerHolder.diagnosticObserver?.invalidate()
        trailerPlayerHolder.diagnosticObserver = nil
        trailerPlayerHolder.activeSource = nil
        if manual {
            didStopTrailerManually = true
        }
        isTrailerPlaying = false
        isTrailerRenderReady = false
        isTrailerParkedForScroll = false
        trailerPlayerHolder.detachAndReleasePlayer()
    }

    private func updateTrailerParkingForScroll() {
        let shouldPark = isScrolledDown
            && isTrailerPlaying
            && !isFullscreenTrailerPresented
        guard shouldPark != isTrailerParkedForScroll else { return }
        isTrailerParkedForScroll = shouldPark
        guard trailerPlayer != nil else { return }
        if shouldPark {
            trailerPlayerHolder.pause()
        } else if isTrailerPlaying, !isFullscreenTrailerPresented {
            trailerPlayerHolder.play()
        }
    }

    private func handleEpisodeFocusChange(_ newFocus: String?) {
        episodeFocusMemory.generation &+= 1
        episodeFocusMemory.focusedKey = newFocus
        if newFocus != nil {
            setEpisodeFocused(true)
        } else if isEpisodeFocused {
            // A move along the strip passes through "no episode focused" for a moment, which
            // redrew all of Details twice per move; only an exit that lasts counts.
            let generation = episodeFocusMemory.generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard episodeFocusMemory.generation == generation else { return }
                setEpisodeFocused(false)
            }
        }
        // Restoration landed — lift the restriction.
        if let newFocus, newFocus == restoreEpisodeKey {
            restoreEpisodeKey = nil
        }
    }

    private func setEpisodeFocused(_ focused: Bool) {
        guard isEpisodeFocused != focused else { return }
        isEpisodeFocused = focused
        updateTrailerParkingForScroll()
    }

    /// The episode control holding focus, as the strip reported it.
    private var currentEpisodeFocus: String? {
        episodeFocusMemory.focusedKey
    }

    /// Puts focus on episode control `key`, by asking the strip.
    private func setEpisodeFocus(_ key: String?) {
        guard let key, episodeFocusMemory.focusedKey != key else { return }
        episodeFocusRequest = TvEpisodeFocusRequest(key: key, generation: episodeFocusRequest.generation &+ 1)
    }

    private func applySoundPreference(_ soundEnabled: Bool, to player: AVPlayer) {
        player.isMuted = !soundEnabled
        player.volume = soundEnabled ? 1 : 0
        guard soundEnabled else { return }
        PlaybackAudioSession.activateMoviePlayback()
    }

    private func handleDetailsBack() {
        cancelFocusRestoration()
        if isFullscreenTrailerPresented {
            dismissFullscreenTrailer()
            return
        }
        if isTrailerPlaying {
            if let metaId = uiState.meta?.id {
                let seconds = trailerPlayerHolder.latestPlaybackSeconds
                if seconds > 0.1 && !seconds.isNaN && !seconds.isInfinite {
                    TrailerPlaybackHandoff.shared.recordHandoff(metaId: metaId, time: seconds)
                }
            }
        }
        // Only paused here: releasing the player's item takes time on the main thread just as
        // Details starts to leave. `onDisappear` detaches and releases it off the main thread.
        pauseBackgroundTrailerForExit()
        onBack()
    }



    private func pauseBackgroundTrailerForExit() {
        trailerTask?.cancel()
        trailerTask = nil
        isTrailerPlaying = false
        isTrailerRenderReady = false
        isTrailerParkedForScroll = false
        trailerPlayerHolder.pause()
    }

    private var isScrolledDown: Bool {
        focusedDetailsSection != .actions || isEpisodeFocused || castHeaderFocus != nil || scrollOffset > 30
    }

    private var backdropBlurRadius: CGFloat {
        isScrolledDown ? 22 : 0
    }

    private func isWatchedForDetails(_ meta: NuvioMeta) -> Bool {
        guard let libraryWatchedContext else {
            return WatchedStore.isWatchedForDisplay(meta: meta)
        }
        return WatchedStore.isWatchedForLibrary(
            meta: meta,
            source: libraryWatchedContext.source,
            profileId: libraryWatchedContext.profileId
        )
    }

    @ViewBuilder
    private func backdropView(for meta: NuvioMeta) -> some View {
        TvDetailsBackdrop(
            meta: meta,
            blurRadius: backdropBlurRadius,
            player: isFullscreenTrailerPresented ? nil : trailerPlayer,
            currentItem: isFullscreenTrailerPresented ? nil : trailerPlayerHolder.currentItem,
            isTrailerVisible: isTrailerPlaying && isTrailerRenderReady && !isFullscreenTrailerPresented && !isTrailerParkedForScroll,
            onTrailerLayerAvailable: { layer in
                trailerPlayerHolder.attachedLayer = layer
            },
            onTrailerReadyForDisplay: handleTrailerReady
        )
    }

    private func handleTrailerReady() {
        guard isTrailerPlaying, !isTrailerRenderReady else { return }
        isTrailerRenderReady = true
    }

    private func hasStoredPlaybackStream(for playTarget: TvDetailsPlayTarget) -> Bool {
        guard let meta = uiState.meta else { return false }
        let season = playTarget.episode?.season
        let episode = playTarget.episode?.episode
        return LastPlaybackStreamStore.load(
            metaId: meta.id,
            season: season,
            episode: episode,
            meta: meta,
            profileId: ProfileSettings.activeProfileID
        ) != nil
    }

    @ViewBuilder
    private func actionRowView(
        meta: NuvioMeta,
        playTarget: TvDetailsPlayTarget,
        episodes: [NuvioVideo]
    ) -> some View {
        let canBypassPicker = smartStreamSelection || (reuseLastLink && hasStoredPlaybackStream(for: playTarget))
        TvDetailsActionRow(
            isInWatchlist: uiState.isInWatchlist,
            isWatched: isWatchedForDetails(meta),
            playTitle: playTarget.label,
            playHint: canBypassPicker
                ? L10n.string("details_play_hint_smart", fallback: "Plays the best link. Hold Select to choose a source manually.")
                : L10n.string("details_play_hint", fallback: "Starts playback or opens stream sources"),
            onPlayClick: {
                handlePlayClick(playTarget: playTarget)
            },
            onPlayLongPress: canBypassPicker ? {
                handlePlayLongPress(playTarget: playTarget)
            } : nil,
            onShuffleClick: shuffleAction(meta: meta, episodes: episodes),
            isShuffleOn: shuffleRevision >= 0 && EpisodeShuffle.shared.isActive(seriesID: meta.id),
            onHostWatchParty: onHostWatchParty == nil ? nil : {
                beginWatchPartyEpisodeSelection(meta: meta, playTarget: playTarget)
            },
            onWatchlistClick: {
                cancelFocusRestoration()
                // An AniList title also goes onto (or off) the viewer's AniList and MAL lists; a
                // MyAnimeList title onto its own MAL entry.
                let openedTitle = openedID ?? meta.id
                let malEntry = aniListTarget?.malID ?? (AnimeSource.isMALTitle(openedTitle) ? AnimeSource.malID(from: openedTitle) : nil)
                let kitsuAnime = aniListTarget?.kitsuID ?? (AnimeSource.isKitsuTitle(openedTitle) ? AnimeSource.kitsuID(from: openedTitle) : nil)
                let aniListEntry = aniListTarget?.entryID ?? AniListMetaBuilder.aniListID(from: openedTitle)
                if AniListAccount.isLoggedIn || MALAccount.isLoggedIn || KitsuAccount.isLoggedIn,
                   malEntry != nil || aniListEntry != nil || kitsuAnime != nil {
                    let added = !uiState.isInWatchlist
                    Task {
                        if AniListAccount.isLoggedIn, let aniListEntry, aniListEntry > 0 {
                            await AniListAccount.libraryChanged(entryID: aniListEntry, added: added)
                        }
                        if let malEntry {
                            await MALAccount.libraryChanged(mal: malEntry, added: added)
                        } else if let aniListEntry, aniListEntry > 0 {
                            await MALAccount.libraryChanged(aniListID: aniListEntry, added: added)
                        }
                        if KitsuAccount.isLoggedIn {
                            var kitsu = kitsuAnime
                            if kitsu == nil, let aniListEntry, aniListEntry > 0 {
                                kitsu = await AniListOfflineMaps.shared.entry(aniListID: aniListEntry)?.kitsu
                            }
                            if let kitsu { await KitsuAccount.libraryChanged(kitsu: kitsu, added: added) }
                        }
                    }
                }
                onWatchlistClick()
            },
            onWatchedClick: {
                cancelFocusRestoration()
                onWatchedClick()
            },
            rateTitle: TrackerRatingsService.buttonTitle(for: ratingTrackers, ratings: trackerRatings),
            rateAccessibilityLabel: TrackerRatingsService.buttonAccessibilityLabel(for: ratingTrackers, ratings: trackerRatings),
            hasUserRating: ratingTrackers.contains(where: { trackerRatings[$0] != nil }),
            onRateClick: !ratingTrackers.isEmpty ? {
                cancelFocusRestoration()
                stopBackgroundTrailer(manual: false)
                if ratingTrackers.count == 1, let onlyTracker = ratingTrackers.first {
                    activeRatingTracker = onlyTracker
                    showingRatingValueDialog = true
                } else {
                    showingRatingTrackerDialog = true
                }
            } : nil,
            aniListTitle: aniListButtonTitle,
            onAniListClick: (AniListSettings.showsDetailsButton && aniListTarget?.hasAniListEntry == true) ? {
                cancelFocusRestoration()
                stopBackgroundTrailer(manual: false)
                showingAniListMenu = true
            } : nil,
            malTitle: MALAccount.buttonTitle(malStatus),
            onMALClick: (MALSettings.showsDetailsButton && malID != nil) ? {
                cancelFocusRestoration()
                stopBackgroundTrailer(manual: false)
                showingMALMenu = true
            } : nil,
            kitsuTitle: KitsuAccount.buttonTitle(kitsuEntry),
            onKitsuClick: (KitsuSettings.showsDetailsButton && kitsuID != nil) ? {
                cancelFocusRestoration()
                stopBackgroundTrailer(manual: false)
                showingKitsuMenu = true
            } : nil,
            onTrailerClick: {
                cancelFocusRestoration()
                presentFullscreenTrailer()
            },
            onBack: handleDetailsBack,
            focus: $actionFocus,
            entryLocked: focusedDetailsSection != .actions,
            onFocus: {
                guard focusRestoreAttemptTarget == nil else { return }
                if focusedDetailsSection != .actions {
                    focusedDetailsSection = .actions
                }
            }
        )
        .disabled(
            restoreEpisodeKey != nil
                || isFullscreenTrailerPresented
                || !isDetailsFocusReachable(.actions)
        )
    }

    @ViewBuilder
    private func renderDetailsSection(
        _ section: TVDetailsSection,
        meta: NuvioMeta,
        episodes: [NuvioVideo],
        episodeGuide: TvEpisodeGuide,
        episodePresentation: TvDetailsEpisodePresentation,
        continueItem: ContinueWatchingItem?,
        networks: [MetaCompany],
        productionCompanies: [MetaCompany],
        scrollProxy: ScrollViewProxy
    ) -> some View {
        switch section {
        case .episodes:
            if !episodes.isEmpty {
                TvDetailsEpisodes(
                    meta: meta,
                    libraryWatchedContext: libraryWatchedContext,
                    episodeGuide: episodeGuide,
                    initialState: episodePresentation.initialState,
                    presentationRevision: episodePresentation.revision,
                    seriesRating: meta.rating,
                    continueItem: continueItem,
                    isChoosingWatchPartyEpisode: isChoosingWatchPartyEpisode,
                    onCancelWatchPartySelection: { isChoosingWatchPartyEpisode = false },
                    onFocus: {
                        guard focusRestoreAttemptTarget == nil else { return }
                        cancelPendingFocusHandoff()
                        if focusedDetailsSection != .episodes {
                            focusedDetailsSection = .episodes
                        }
                    },
                    onSelect: { video in
                        cancelFocusRestoration()
                        stopBackgroundTrailer(manual: false)
                        if isChoosingWatchPartyEpisode {
                            isChoosingWatchPartyEpisode = false
                            onHostWatchParty?(video)
                        } else {
                            onEpisodeSelected(video)
                        }
                    },
                    onPlayManually: onEpisodePlayManually != nil ? { video in
                        cancelFocusRestoration()
                        stopBackgroundTrailer(manual: false)
                        onEpisodePlayManually?(video)
                    } : nil,
                    onEpisodeMenuPresented: { isPresented in
                        if isPresented { cancelFocusRestoration() }
                        onEpisodeMenuPresented?(isPresented)
                    },
                    onBack: handleDetailsBack,
                    restrictFocusToKey: restoreEpisodeKey,
                    entryLocked: focusedDetailsSection != .episodes,
                    onMoveUpFromSeason: {
                        handleMoveUpFromEpisodes()
                    },
                    onMoveDownFromEpisode: {
                        handleMoveDownFromEpisodes()
                    },
                    episodeFocusRequest: episodeFocusRequest,
                    onEpisodeFocusChange: { key in
                        episodeFocusMemory.focusedKey = key
                        handleEpisodeFocusChange(key)
                    }
                )
                .detailsSnapshot(TvDetailsEpisodesSnapshotKey(
                    meta: meta,
                    revision: episodePresentation.revision,
                    continueItem: continueItem,
                    choosingWatchPartyEpisode: isChoosingWatchPartyEpisode,
                    restoreEpisodeKey: restoreEpisodeKey,
                    entryLocked: focusedDetailsSection != .episodes,
                    hasManualPlay: onEpisodePlayManually != nil,
                    episodeFocusRequest: episodeFocusRequest
                ))
                .padding(.top, 40)
                .id(TvDetailsScrollID.episodesSection)
                .disabled(!isDetailsFocusReachable(.episodes))
            }
        case .cast:
            if hasCastOrTrailer, let meta = uiState.meta {
                TvDetailsCastAndTrailer(
                    mediaType: meta.type,
                    people: displayedCastPeople,
                    focusRequestID: focusRequestItemID(for: .cast),
                    externalFocus: $castCardFocus,
                    onMounted: {
                        setFocusRestoreSectionMounted(for: .cast, mounted: true, using: scrollProxy)
                    },
                    onUnmounted: {
                        setFocusRestoreSectionMounted(for: .cast, mounted: false, using: scrollProxy)
                    },
                    onPersonFocus: { person in
                        focusRestoreItemDidFocus(
                            DetailsFocusTarget(kind: .cast, itemID: person.id),
                            using: scrollProxy
                        )
                    },
                    onPersonClick: { person in
                        let clean = person.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        guard !clean.isEmpty && clean != "cast" else { return }
                        // An AniList title's characters open their voice actor's AniList page
                        // (or the character's); they have no TMDB page.
                        guard !AnimeSource.isAnimeTitleID(meta.id) || person.hasAniListPage else { return }
                        stopBackgroundTrailer(manual: false)
                        onOpenPerson?(
                            person,
                            DetailsFocusTarget(kind: .cast, itemID: person.id),
                            uiState.moreLikeThis,
                            displayedCastPeople,
                            uiState.companies,
                            uiState.simklRatings,
                            uiState.people.isEmpty
                        )
                    },
                    onTrailerClick: {
                        presentFullscreenTrailer()
                    },
                    onBack: handleDetailsBack,
                    headerFocus: $castHeaderFocus,
                    entryLocked: focusedDetailsSection != .cast,
                    onFocus: {
                        guard focusRestoreAttemptTarget == nil else { return }
                        if focusedDetailsSection != .cast {
                            focusedDetailsSection = .cast
                        }
                    }
                )
                .detailsSnapshot(TvDetailsRowSnapshotKey(
                    content: TvDetailsCastSnapshot(
                        metaID: meta.id,
                        cast: meta.cast,
                        director: meta.director,
                        writer: meta.writer,
                        people: uiState.people,
                        focusRequestID: focusRequestItemID(for: .cast)
                    ),
                    entryLocked: focusedDetailsSection != .cast
                ))
                .padding(.top, 34)
                .padding(.bottom, 52)
                .id(TvDetailsScrollID.castSection)
                .disabled(
                    restoreEpisodeKey != nil
                        || !isDetailsFocusReachable(.cast)
                )
            }
        case .related:
            if !relatedRowsAreEmpty(meta: meta) {
                VStack(alignment: .leading, spacing: 34) {
                    // Settings → Integrations → AniList: the title's OVAs, films and other
                    // relations, above AniList's recommendations (drawn again as MyAnimeList's
                    // pictures come in).
                    let _ = uiState.relatedPicturesRevision
                    if !AniListTitleIndex.related(metaID: meta.id).isEmpty {
                        relatedTitlesRow(
                            title: L10n.string("details_anilist_related", fallback: "Related"),
                            items: AniListTitleIndex.related(metaID: meta.id),
                            scrollProxy: scrollProxy
                        )
                    }
                    if let collection = uiState.collection, !collection.items.isEmpty {
                        relatedTitlesRow(
                            title: collection.name.isEmpty
                                ? L10n.string("settings_tmdb_module_collections", fallback: "Collections")
                                : collection.name,
                            items: collection.items,
                            scrollProxy: scrollProxy,
                            restoresFocusKind: .collection,
                            externalFocus: $collectionCardFocus
                        )
                    }
                    if !uiState.moreLikeThis.isEmpty {
                        relatedTitlesRow(
                            title: L10n.string("settings_tmdb_module_more_like_this", fallback: "More Like This"),
                            items: uiState.moreLikeThis,
                            scrollProxy: scrollProxy,
                            restoresFocusKind: .moreLikeThis,
                            externalFocus: $relatedCardFocus
                        )
                    }
                }
                .padding(.top, 34)
                .id(TvDetailsScrollID.moreLikeThisSection)
                .disabled(
                    restoreEpisodeKey != nil
                        || !isDetailsFocusReachable(.related)
                )
            }
        case .network:
            if !networks.isEmpty {
                TvDetailsProductionRow(
                    title: L10n.string("details_network", fallback: "Network"),
                    companies: networks,
                    entryLocked: focusedDetailsSection != .network,
                    focusRequestID: focusRequestItemID(for: .network),
                    externalFocus: $networkCardFocus,
                    onMounted: {
                        setFocusRestoreSectionMounted(for: .network, mounted: true, using: scrollProxy)
                    },
                    onUnmounted: {
                        setFocusRestoreSectionMounted(for: .network, mounted: false, using: scrollProxy)
                    },
                    onItemFocus: { company in
                        focusRestoreItemDidFocus(
                            DetailsFocusTarget(kind: .network, itemID: company.id),
                            using: scrollProxy
                        )
                    },
                    onSelect: { company in
                        onOpenProduction?(
                            company,
                            DetailsFocusTarget(kind: .network, itemID: company.id),
                            uiState.moreLikeThis,
                            uiState.people,
                            uiState.companies,
                            uiState.simklRatings
                        )
                    },
                    onBack: handleDetailsBack,
                    onFocus: {
                        guard focusRestoreAttemptTarget == nil else { return }
                        if focusedDetailsSection != .network {
                            focusedDetailsSection = .network
                        }
                    }
                )
                .padding(.top, 40)
                .id(TvDetailsScrollID.networkSection)
                .disabled(
                    restoreEpisodeKey != nil
                        || !isDetailsFocusReachable(.network)
                )
            }
        case .production:
            if !productionCompanies.isEmpty {
                TvDetailsProductionRow(
                    title: L10n.string("details_production", fallback: "Production"),
                    companies: productionCompanies,
                    entryLocked: focusedDetailsSection != .production,
                    focusRequestID: focusRequestItemID(for: .production),
                    externalFocus: $productionCardFocus,
                    onMounted: {
                        setFocusRestoreSectionMounted(for: .production, mounted: true, using: scrollProxy)
                    },
                    onUnmounted: {
                        setFocusRestoreSectionMounted(for: .production, mounted: false, using: scrollProxy)
                    },
                    onItemFocus: { company in
                        focusRestoreItemDidFocus(
                            DetailsFocusTarget(kind: .production, itemID: company.id),
                            using: scrollProxy
                        )
                    },
                    onSelect: { company in
                        onOpenProduction?(
                            company,
                            DetailsFocusTarget(kind: .production, itemID: company.id),
                            uiState.moreLikeThis,
                            uiState.people,
                            uiState.companies,
                            uiState.simklRatings
                        )
                    },
                    onBack: handleDetailsBack,
                    onFocus: {
                        guard focusRestoreAttemptTarget == nil else { return }
                        if focusedDetailsSection != .production {
                            focusedDetailsSection = .production
                        }
                    }
                )
                .padding(.top, 40)
                .id(TvDetailsScrollID.productionSection)
                .disabled(
                    restoreEpisodeKey != nil
                        || !isDetailsFocusReachable(.production)
                )
            }
        case .comments:
            if hasCommentRows {
                commentRows(scrollProxy: scrollProxy)
                    .padding(.top, 40)
                    .id(TvDetailsScrollID.commentsSection)
                    .disabled(
                        restoreEpisodeKey != nil
                            || !isDetailsFocusReachable(.comments)
                    )
            }
        }
    }

    /// Trakt's comments, and an anime's reviews from AniList and MAL (`AnimeReviews`).
    private var hasCommentRows: Bool {
        !uiState.comments.isEmpty || !uiState.aniListReviews.isEmpty || !uiState.malReviews.isEmpty
    }

    private func commentRows(scrollProxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 34) {
            if !uiState.comments.isEmpty {
                TvDetailsCommentsRow(
                    comments: uiState.comments,
                    entryLocked: focusedDetailsSection != .comments,
                    onSelect: { comment in
                        onCommentSelect?(comment)
                    },
                    onBack: handleDetailsBack,
                    onFocus: {
                        guard focusRestoreAttemptTarget == nil else { return }
                        if focusedDetailsSection != .comments {
                            focusedDetailsSection = .comments
                        }
                    }
                )
                .detailsSnapshot(TvDetailsRowSnapshotKey(
                    content: uiState.comments,
                    entryLocked: focusedDetailsSection != .comments
                ))
                .padding(.top, 40)
                .id(TvDetailsScrollID.commentsSection)
                .disabled(
                    restoreEpisodeKey != nil
                        || !isDetailsFocusReachable(.comments)
                )
            }
            if !uiState.aniListReviews.isEmpty {
                commentRow(
                    uiState.aniListReviews,
                    title: L10n.string("details_anilist_reviews", fallback: "AniList Reviews"),
                    logo: AnimeFind.aniListIcon,
                    scrollProxy: scrollProxy
                )
            }
            if !uiState.malReviews.isEmpty {
                commentRow(
                    uiState.malReviews,
                    title: L10n.string("details_mal_reviews", fallback: "MAL Reviews"),
                    logoAsset: MALEpisodeRatings.assetName,
                    scrollProxy: scrollProxy
                )
            }
        }
    }

    private func commentRow(
        _ comments: [TraktCommentReview],
        title: String? = nil,
        logo: UIImage? = nil,
        logoAsset: String? = nil,
        scrollProxy: ScrollViewProxy
    ) -> some View {
        TvDetailsCommentsRow(
            comments: comments,
            title: title,
            logo: logo,
            logoAsset: logoAsset,
            entryLocked: focusedDetailsSection != .comments,
            onSelect: { comment in
                onCommentSelect?(comment)
            },
            onBack: handleDetailsBack,
            onFocus: {
                guard focusRestoreAttemptTarget == nil else { return }
                if focusedDetailsSection != .comments {
                    focusedDetailsSection = .comments
                    withAnimation(.easeOut(duration: TvDetailsScrollTiming.duration)) {
                        scrollProxy.scrollTo(TvDetailsScrollID.commentsSection, anchor: .top)
                    }
                } else {
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        scrollProxy.scrollTo(TvDetailsScrollID.commentsSection, anchor: .top)
                    }
                }
            }
        )
    }

    /// Offered for an episodic series (see `EpisodeShuffle.suitsShuffle`) with at
    /// least two episodes that can play.
    /// Shuffle stays on, across launches, until the viewer turns it off: here
    /// (pressing the button again) or with Turn Off Shuffle in the player.
    private func shuffleAction(meta: NuvioMeta, episodes: [NuvioVideo]) -> (() -> Void)? {
        let isOn = EpisodeShuffle.shared.isActive(seriesID: meta.id)
        guard meta.isSeries,
              isOn || shuffleAllSeries || EpisodeShuffle.suitsShuffle(genres: meta.genres),
              episodes.filter({ EpisodeShuffle.isEligible($0, in: episodes) }).count > 1 else { return nil }
        return {
            cancelFocusRestoration()
            if isOn {
                EpisodeShuffle.shared.stop(seriesID: meta.id)
                shuffleRevision &+= 1
                return
            }
            stopBackgroundTrailer(manual: false)
            shuffleRevision &+= 1
            guard let first = EpisodeShuffle.shared.start(
                seriesID: meta.id,
                episodes: episodes,
                isWatched: { WatchedStore.containsEpisode(meta: meta, season: $0.season, episode: $0.episode) }
            ) else { return }
            onEpisodeSelected(first)
        }
    }

    private func handlePlayClick(playTarget: TvDetailsPlayTarget) {
        cancelFocusRestoration()
        stopBackgroundTrailer(manual: false)
        guard playTarget.isPlayable else { return }
        if let episode = playTarget.episode {
            onEpisodeSelected(episode)
        } else {
            onPlayClick()
        }
    }

    private func handlePlayLongPress(playTarget: TvDetailsPlayTarget) {
        cancelFocusRestoration()
        stopBackgroundTrailer(manual: false)
        guard playTarget.isPlayable else { return }
        if let episode = playTarget.episode {
            if let onEpisodePlayManually {
                onEpisodePlayManually(episode)
            } else {
                onEpisodeSelected(episode)
            }
        } else if let onPlayManually {
            onPlayManually()
        } else {
            onPlayClick()
        }
    }

    private func beginWatchPartyEpisodeSelection(
        meta: NuvioMeta,
        playTarget: TvDetailsPlayTarget
    ) {
        cancelFocusRestoration()
        stopBackgroundTrailer(manual: false)
        guard meta.isSeries else {
            onHostWatchParty?(nil)
            return
        }
        guard let episode = playTarget.episode else { return }

        isChoosingWatchPartyEpisode = true
        cancelPendingFocusHandoff()
        focusedDetailsSection = .episodes
        let target = TvEpisodeFocus.card(episode.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + TvDetailsScrollTiming.duration) {
            guard isChoosingWatchPartyEpisode else { return }
            setEpisodeFocus(target)
        }
    }

    // MARK: AniList

    /// "Watching 5/12", "Planning", "Add" (on no list yet).
    private var aniListButtonTitle: String {
        guard let target = aniListTarget else { return "AniList" }
        guard let entry = AniListAccount.entry(for: target.entryID) else { return "Add" }
        let label = AniListAccount.statusLabel(entry.status)
        if entry.status == "PLANNING" || entry.status == "COMPLETED" { return label }
        let progress = entry.progress ?? 0
        return AniListAccount.mediaState(for: target.entryID)?.episodes.map { "\(label) \(progress)/\($0)" } ?? "\(label) \(progress)"
    }

    var body: some View {
        if let meta = uiState.meta {
            let episodePresentation = episodeCache.resolve(
                meta: meta,
                progressRevision: progressRevision,
                focusEpisode: initialFocusEpisode ?? aniListTabFocus(for: meta),
                libraryWatchedContext: libraryWatchedContext,
                continueItemProvider: { currentContinueWatchingItem(for: meta) },
                playTargetBuilder: { episodes, continueItem, watchedKeys in
                    TvDetailsPlayTargetBuilder.makePlayTarget(
                        episodes: episodes,
                        continueItem: continueItem,
                        watchedKeys: watchedKeys
                    )
                }
            )
            let episodeGuide = episodePresentation.guide
            let episodes = episodeGuide.episodes
            let continueItem = episodePresentation.continueItem
            let playTarget = episodePresentation.playTarget
            let detailsPosterURL = detailsShowPoster ? posterURLString(for: meta) : nil

            let isTVApp = TVAppHome.isActive(homeLayout)

            GeometryReader { proxy in
                let showsDetailsPoster = detailsPosterURL != nil && proxy.size.width >= 1280
                ZStack(alignment: .topLeading) {
                    backdropView(for: meta)

                    TvDetailsScrolledBackdropDimmer(isScrolledDown: isScrolledDown)

                    ScrollViewReader { scrollProxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            GeometryReader { geometry in
                                Color.clear
                                    .preference(
                                        key: TvDetailsScrollOffsetKey.self,
                                        value: geometry.frame(in: .named("tv-details-scroll")).minY
                                    )
                            }
                            .frame(height: 0)
                            .id(TvDetailsScrollID.topSection)

                            VStack(alignment: .leading, spacing: 0) {
                                HStack(alignment: .bottom, spacing: 56) {
                                    VStack(alignment: .leading, spacing: isTVApp ? 24 : 32) {
                                        Spacer(minLength: 0)

                                        TvDetailsLogo(
                                            meta: meta,
                                            width: isTVApp ? 420 : 560,
                                            height: isTVApp ? 100 : 162,
                                            isTVApp: isTVApp
                                        )

                                        let isSynopsisDisabled = restoreEpisodeKey != nil
                                            || isFullscreenTrailerPresented
                                            || !isDetailsFocusReachable(.actions)
                                        let synopsisFocusHandler: () -> Void = {
                                            guard focusRestoreAttemptTarget == nil else { return }
                                            if focusedDetailsSection != .actions {
                                                focusedDetailsSection = .actions
                                            }
                                        }
                                        let synopsisSelectHandler: ((String) -> Void)? = onSynopsisSelect.map { handler in
                                            { text in
                                                cancelFocusRestoration()
                                                handler(meta.name, text)
                                            }
                                        }

                                        if showsActionsBelowInfo {
                                            TvDetailsSummary(
                                                meta: meta,
                                                creators: DetailsCreditLine.creators(in: uiState.people),
                                                simkl: uiState.simklRatings,
                                                isBackgroundTrailerPlaying: isTrailerPlaying && isTrailerRenderReady,
                                                isTVApp: isTVApp,
                                                isSynopsisDisabled: isSynopsisDisabled,
                                                onSynopsisFocus: synopsisFocusHandler,
                                                onSynopsisSelect: synopsisSelectHandler,
                                                onSynopsisBack: handleDetailsBack
                                            )

                                            actionRowView(meta: meta, playTarget: playTarget, episodes: episodes)
                                                .padding(.top, isTVApp ? 10 : 0)
                                        } else {
                                            actionRowView(meta: meta, playTarget: playTarget, episodes: episodes)

                                            TvDetailsSummary(
                                                meta: meta,
                                                creators: DetailsCreditLine.creators(in: uiState.people),
                                                simkl: uiState.simklRatings,
                                                isBackgroundTrailerPlaying: isTrailerPlaying && isTrailerRenderReady,
                                                isTVApp: isTVApp,
                                                isSynopsisDisabled: isSynopsisDisabled,
                                                onSynopsisFocus: synopsisFocusHandler,
                                                onSynopsisSelect: synopsisSelectHandler,
                                                onSynopsisBack: handleDetailsBack
                                            )
                                        }
                                    }
                                    .frame(
                                        maxWidth: showsDetailsPoster ? 1_060 : .infinity,
                                        alignment: .leading
                                    )

                                    Spacer(minLength: 0)

                                    if showsDetailsPoster, let detailsPosterURL {
                                        TvDetailsPoster(urlString: detailsPosterURL, title: meta.name)
                                            .offset(y: -3)
                                    }
                                }
                                .padding(.trailing, isTVApp ? 0 : -90)
                                .padding(.bottom, isTVApp ? 58 : 52)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .frame(height: max(proxy.size.height, 800), alignment: .bottomLeading)

                            let productionCompanies = uiState.companies.filter { $0.kind == .production && $0.tmdbId != nil }
                            let networks = uiState.companies.filter { $0.kind == .network && $0.tmdbId != nil }

                            let lowerSections = activeLowerSections
                            let builtSections = (initialFocusEpisode != nil || initialFocusTarget != nil) ? lowerSections.count : builtLowerSectionCount
                            if builtSections > 0 {
                                ForEach(Array(lowerSections.prefix(builtSections)), id: \.self) { lowerSection in
                                    Group {
                                        switch lowerSection {
                                        case .configured(let section):
                                            renderDetailsSection(
                                                section,
                                                meta: meta,
                                                episodes: episodes,
                                                episodeGuide: episodeGuide,
                                                episodePresentation: episodePresentation,
                                                continueItem: continueItem,
                                                networks: networks,
                                                productionCompanies: productionCompanies,
                                                scrollProxy: scrollProxy
                                            )
                                        case .parentalGuide:
                                            if hasParentalGuide {
                                                TvDetailsParentalGuideSection(
                                                    warnings: uiState.parentalGuide,
                                                    maxRowWidth: max(proxy.size.width - (TVAppHome.isActive(homeLayout) ? 0 : 112), 1180),
                                                    entryLocked: focusedDetailsSection != .parentalGuide,
                                                    externalFocus: $parentalGuideFocus,
                                                    onBack: handleDetailsBack,
                                                    onFocus: {
                                                        guard focusRestoreAttemptTarget == nil else { return }
                                                        cancelPendingFocusHandoff()
                                                        if focusedDetailsSection != .parentalGuide {
                                                            focusedDetailsSection = .parentalGuide
                                                        }
                                                    }
                                                )
                                                .padding(.top, 34)
                                                .id(TvDetailsScrollID.parentalGuideSection)
                                                .disabled(
                                                    restoreEpisodeKey != nil
                                                        || !isDetailsFocusReachable(.parentalGuide)
                                                )
                                            }
                                        }
                                    }
                                    .modifier(TVScrollTopReader(
                                        key: lowerSection.scrollTopKey,
                                        tops: detailsSectionTops,
                                        space: "tv-details-content"
                                    ))
                                }
                            }
                            }
                            .background {
                                TVScrollViewFinder(box: detailsSectionTops.scrollBox)
                                    .frame(width: 1, height: 1)
                                    .allowsHitTesting(false)
                                TVScrollLock(locked: true)
                                    .frame(width: 1, height: 1)
                                    .allowsHitTesting(false)
                            }
                            .task {
                                guard builtLowerSectionCount == 0, initialFocusEpisode == nil, initialFocusTarget == nil else { return }
                                TvDetailsFocusActivity.start()
                                // The section right below the actions is there from the start
                                // (built in the frame after Details' first): built only once
                                // focus had settled on Play, a press down before that found
                                // nothing below Play and was lost, and it took two.
                                buildLowerSections(upTo: 1)
                                await waitForActionFocusToSettle()
                                let count = activeLowerSections.count
                                for built in 2..<max(count, 2) {
                                    await waitForFocusToRest()
                                    guard !Task.isCancelled else { return }
                                    // Already built: focus moved into the section above.
                                    if builtLowerSectionCount < built { buildLowerSections(upTo: built) }
                                    try? await Task.sleep(nanoseconds: Self.lowerSectionStep)
                                }
                                await waitForFocusToRest()
                                guard !Task.isCancelled else { return }
                                buildLowerSections(upTo: .max)
                            }
                            .onChange(of: focusedDetailsSection) { _, section in
                                moveDetails(to: section)
                                buildSectionBelow(section)
                            }
                            .onChange(of: hasParentalGuide) { _, available in
                                if !available && focusedDetailsSection == .parentalGuide {
                                    focusedDetailsSection = .actions
                                    actionFocus = .play
                                }
                            }
                            // TV App starts at the safe-area edge like Home; other layouts keep Android TV's 56 pt inset.
                            .padding(.leading, TVAppHome.isActive(homeLayout) ? 0 : 56)
                            .padding(.bottom, 96)
                            .frame(
                                width: detailsWidth(
                                    proxy,
                                    hasEpisodes: !episodes.isEmpty,
                                    showsPoster: showsDetailsPoster
                                ),
                                alignment: .leading
                            )
                            .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .topLeading)
                            // Where the sections start in the content, for `moveDetails`.
                            .coordinateSpace(name: "tv-details-content")
                        }
                        .scrollClipDisabledIfAvailable()
                        .coordinateSpace(name: "tv-details-scroll")
                        .onChange(of: isScrolledDown) { _, _ in
                            updateTrailerParkingForScroll()
                        }
                        .onAppear {
                            if let initialFocusTarget {
                                beginFocusRestoration(initialFocusTarget, using: scrollProxy)
                            }
                        }
                        .onChange(of: uiState.moreLikeThis.map(\.id)) { _, _ in
                            restoreFocusWhenAvailable(using: scrollProxy)
                        }
                        .onChange(of: uiState.collection?.items.map(\.id)) { _, _ in
                            restoreFocusWhenAvailable(using: scrollProxy)
                        }
                        .onChange(of: uiState.people.map(\.id)) { _, _ in
                            restoreFocusWhenAvailable(using: scrollProxy)
                            reconcileRestoredCastFocus()
                        }
                        .onChange(of: uiState.companies.map(\.id)) { _, _ in
                            restoreFocusWhenAvailable(using: scrollProxy)
                        }
                        .onChange(of: pendingDirectEpisodeScroll) { _, shouldScroll in
                            guard shouldScroll else { return }
                            pendingDirectEpisodeScroll = false
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) {
                                scrollProxy.scrollTo(TvDetailsScrollID.episodesSection, anchor: .top)
                            }
                        }
                    }
                    .opacity(isContentRevealed ? 1 : 0)
                    .onAppear {
                        guard !isContentRevealed else { return }
                        // Back to a card (from a person's or a title's page): the content is
                        // there at once, where it was. Faded in, only the backdrop showed for a
                        // moment before it.
                        guard initialFocusTarget == nil, initialFocusEpisode == nil else {
                            isContentRevealed = true
                            return
                        }
                        withAnimation(.easeOut(duration: 0.28)) { isContentRevealed = true }
                    }

                    if isFullscreenTrailerPresented, let fullscreenPlayer = trailerPlayer {
                        AVPlayerFullscreenOverlay(
                            player: fullscreenPlayer,
                            title: meta.name,
                            year: meta.year,
                            isLive: false,
                            isReady: isTrailerRenderReady,
                            isUnavailable: trailerPlayerHolder.isTrailerUnavailable,
                            captions: trailerCaptions,
                            onTrailerReady: {
                                isTrailerRenderReady = true
                            },
                            onDismiss: dismissFullscreenTrailer
                        )
                        // It observes the player it opened with: another player needs a new one.
                        .id(ObjectIdentifier(fullscreenPlayer))
                        .transition(.opacity)
                        .zIndex(100)
                    }
                }
                .onPreferenceChange(TvDetailsScrollOffsetKey.self) { minY in
                    let newOffset = max(0, -minY)
                    let wasScrolled = scrollOffset > 30
                    let isScrolled = newOffset > 30
                    if wasScrolled != isScrolled {
                        scrollOffset = newOffset
                    }
                }
            }
            .background(Color.black.ignoresSafeArea())
            .onExitCommand(perform: handleDetailsBack)
            #if os(tvOS)
            .onMoveCommand { _ in
                clearRestoredCastFocusHandoff()
                cancelFocusRestoration()
            }
            #endif
            // tvOS doesn't re-run default-focus when this content swaps in after
            // the async load finishes, so focus lands nowhere / off the Play
            // button. Move it onto Play explicitly once the content appears
            // (async so it runs after the focus engine's own first pass).
            .onAppear {
                configuredDetailsSections = TVDetailsSectionOrder.currentOrder()
                disabledDetailsSections = TVDetailsSectionOrder.disabledSections()
                let focusRestoreRequest = initialFocusTarget
                var calendarEpisodeKey: String?
                if hasAppearedBefore {
                    refreshProgressAfterReturn()
                } else {
                    hasAppearedBefore = true
                    if focusRestoreRequest == nil {
                        // Opened from the calendar: start on that episode card
                        // instead of Play.
                        calendarEpisodeKey = calendarEpisodeFocusKey(in: episodePresentation.guide.episodes)
                        calendarFocusPending = initialFocusEpisode != nil && calendarEpisodeKey == nil
                    }
                }
                if focusRestoreRequest != nil {
                    // Restored card focus takes precedence over a retained
                    // calendar episode target when returning through Details.
                    buildLowerSections(upTo: .max)
                    calendarFocusPending = false
                    restoreGeneration &+= 1
                    restoreEpisodeKey = nil
                } else {
                    if let calendarEpisodeKey {
                        focusCalendarEpisode(calendarEpisodeKey)
                    } else {
                        focusedDetailsSection = .actions
                        DispatchQueue.main.async { actionFocus = .play }
                        openingPlayFocusPending = true
                        keepAskingForPlay()
                    }
                }
                trailerPlayerHolder.latestMeta = meta
                scheduleBackgroundTrailer(for: meta)
            }
            .onReceive(NotificationCenter.default.publisher(for: TVDetailsSectionOrder.changedNotification).receive(on: RunLoop.main)) { _ in
                configuredDetailsSections = TVDetailsSectionOrder.currentOrder()
                disabledDetailsSections = TVDetailsSectionOrder.disabledSections()
                if let target = focusRestoreTarget,
                   !isFocusTargetSectionEnabled(target) {
                    cancelFocusRestoration()
                    requestFocusRestoreFallbackPlayFocus()
                }
            }
            .onChange(of: episodePresentation.guide.revision) { _, _ in
                guard calendarFocusPending,
                      let key = calendarEpisodeFocusKey(in: episodePresentation.guide.episodes) else { return }
                calendarFocusPending = false
                // Only while focus is still on Play, where the screen put it.
                guard focusedDetailsSection == .actions, actionFocus == nil || actionFocus == .play else { return }
                focusCalendarEpisode(key)
            }
            .onChange(of: actionFocus) { _, focus in
                settleOpeningPlayFocus(focus)
            }
            .onDisappear {
                openingPlayFocusPending = false
                clearRestoredCastFocusHandoff()
                cancelFocusRestoration()
                let seconds = trailerPlayerHolder.latestPlaybackSeconds
                if seconds > 0.1 && !seconds.isNaN && !seconds.isInfinite {
                    TrailerPlaybackHandoff.shared.recordHandoff(metaId: meta.id, time: seconds)
                }
                stopBackgroundTrailer(manual: false)
            }
            .onChange(of: meta) { _, updated in
                trailerPlayerHolder.latestMeta = updated
            }
            .onChange(of: meta.id) { _, _ in
                didStopTrailerManually = false
                stopBackgroundTrailer(manual: false)
                trailerPlayerHolder.latestMeta = meta
                scheduleBackgroundTrailer(for: meta)
            }
            .onChange(of: trailerMetadataIdentity(for: meta)) { _, _ in
                trailerPlayerHolder.latestMeta = meta
                if isFullscreenTrailerPresented, !isTrailerPlaying {
                    // The background lookup would replace this one and never say it found nothing.
                    // Fullscreen needs a player to show: a title that took another id released it.
                    trailerPlayerHolder.ensurePlayer()
                    startFullscreenTrailer(for: meta)
                    return
                }
                guard isBackgroundTrailerAllowed() else { return }
                // If delay is still counting down, the pending task will read `latestMeta`.
                if !trailerPlayerHolder.delayCompleted && trailerTask != nil {
                    return
                }
                let mode = TrailerSettings.sourceMode()
                let hasNewAddonStreams = !(meta.trailerStreams?.isEmpty ?? true)
                    && (mode == .auto || mode == .directOnly)
                    && trailerPlayerHolder.activeSource?.providerKind != .addonTrailerStreams
                if !isTrailerPlaying || hasNewAddonStreams {
                    scheduleBackgroundTrailer(for: meta, skipDelay: true)
                }
            }
            .onChange(of: trailerSourceRaw) { _, _ in
                stopBackgroundTrailer(manual: false)
                scheduleBackgroundTrailer(for: meta)
            }
            .onChange(of: trailerLanguageRaw) { _, _ in
                stopBackgroundTrailer(manual: false)
                scheduleBackgroundTrailer(for: meta)
            }
            .onChange(of: backgroundTrailersEnabled) { _, enabled in
                if !enabled {
                    stopBackgroundTrailer(manual: false)
                } else {
                    scheduleBackgroundTrailer(for: meta)
                }
            }
            .onChange(of: trailersEnabled) { _, enabled in
                if !enabled {
                    stopBackgroundTrailer(manual: false)
                } else {
                    scheduleBackgroundTrailer(for: meta)
                }
            }
            .onChange(of: trailerDelay) { _, _ in
                if isTrailerPlaying || trailerTask != nil {
                    stopBackgroundTrailer(manual: false)
                    scheduleBackgroundTrailer(for: meta)
                }
            }
            .onChange(of: trailerSound) { _, soundEnabled in
                guard trailerPlayerHolder.player != nil else { return }
                let effectiveSound = isFullscreenTrailerPresented ? true : soundEnabled
                trailerPlayerHolder.setSoundEnabled(effectiveSound, activateAudioSession: effectiveSound)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    cancelFocusRestoration()
                    trailerPlayerHolder.pause()
                } else if isTrailerPlaying {
                    trailerPlayerHolder.play()
                }
            }
            .onChange(of: isFullscreenTrailerPresented) { _, presented in
                if presented { cancelFocusRestoration() }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification).receive(on: RunLoop.main)
            ) { notification in
                guard let item = notification.object as? AVPlayerItem,
                      let currentItem = trailerPlayerHolder.currentItem,
                      item === currentItem else {
                    return
                }
                stopBackgroundTrailer(manual: false)
                // Fullscreen may find its player emptied already, and not know that its trailer ended.
                if isFullscreenTrailerPresented { dismissFullscreenTrailer() }
            }
            // Opening the stream picker disables this content, and on the way
            // back tvOS re-places focus geometrically — which is how leaving an
            // episode's picker landed you on the season pills. Capture the
            // episode on the way out, and while that capture stands every other
            // control here is unfocusable, so the engine can only put focus back
            // where it was.
            .onChange(of: isScrolledDown) { _, _ in
                updateTrailerParkingForScroll()
            }
            .onChange(of: isTrailerPlaying) { _, _ in
                updateTrailerParkingForScroll()
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled {
                    cancelFocusRestoration()
                    restoreGeneration &+= 1
                    restoreEpisodeKey = currentEpisodeFocus
                    stopBackgroundTrailer(manual: false)
                } else {
                    refreshProgressAfterReturn()
                    if let target = restoreEpisodeKey {
                        restoreEpisodeFocus(to: target, generation: restoreGeneration)
                    }
                }
            }
            // Marking an episode watched clears its progress across three
            // stores, and the remote provider's optimistic layer is cleared one
            // hop later — so every one of them has to be able to invalidate this
            // view, not just the mark itself.
            .onReceive(NotificationCenter.default.publisher(for: WatchedStore.changedNotification).receive(on: RunLoop.main)) { _ in
                progressRevision &+= 1
            }
            // Settings → Integrations → AniList: the viewer's entries of this title, for the
            // watched episodes and the AniList button.
            .onReceive(NotificationCenter.default.publisher(for: AniListAccount.changedNotification).receive(on: RunLoop.main)) { _ in
                progressRevision &+= 1
            }
            .task(id: meta.id) {
                await AniListAccount.refreshStates(for: meta)
            }
            .modifier(TvDetailsAniListMenus(
                meta: meta,
                episode: playTarget.episode,
                target: $aniListTarget,
                showingMenu: $showingAniListMenu,
                showingScore: $showingAniListScore
            ))
            .modifier(TvDetailsMALMenus(
                title: aniListTarget?.label ?? meta.name,
                entryID: aniListTarget?.entryID,
                malEntry: aniListTarget?.malID,
                malID: $malID,
                status: $malStatus,
                showingMenu: $showingMALMenu,
                showingScore: $showingMALScore
            ).concat(kitsuMenus(meta)).concat(ratingMenus(meta)))
            .onReceive(NotificationCenter.default.publisher(for: TraktSettingsStore.libraryChangedNotification).receive(on: RunLoop.main)) { _ in
                progressRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: TraktAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
                progressRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: ContinueWatchingStore.changedNotification).receive(on: RunLoop.main)) { _ in
                progressRevision &+= 1
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: TraktSettingsStore.continueWatchingChangedNotification
                ).receive(on: RunLoop.main)
            ) { _ in
                progressRevision &+= 1
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: AddonRatingsService.ratingOrderChangedNotification
                ).receive(on: RunLoop.main)
            ) { _ in
                progressRevision &+= 1
            }
            #if os(tvOS)
            .onChange(of: initialPlayRequestID, initial: true) { _, requestID in
                guard let requestID,
                      consumedInitialPlayRequestID != requestID else { return }
                consumedInitialPlayRequestID = requestID
                onInitialPlayRequestConsumed?(requestID)
                // Opened to play one episode, not the next one to watch.
                if let episode = initialFocusEpisode?.pick(from: uiState.meta?.videos ?? []) {
                    cancelFocusRestoration()
                    stopBackgroundTrailer(manual: false)
                    onEpisodeSelected(episode)
                } else {
                    handlePlayClick(playTarget: playTarget)
                }
            }
            #endif
        } else {
            EmptyView()
        }
    }

    private func detailsSection(for target: DetailsFocusTarget) -> TvDetailsFocusSection {
        switch target.kind {
        case .moreLikeThis, .collection: return .related
        case .cast: return .cast
        case .network: return .network
        case .production: return .production
        }
    }

    private func isFocusTargetSectionEnabled(_ target: DetailsFocusTarget) -> Bool {
        activeDetailsSections.contains { section in
            switch (target.kind, section) {
            case (.moreLikeThis, .related), (.collection, .related), (.cast, .cast), (.network, .network), (.production, .production):
                return true
            default:
                return false
            }
        }
    }

    private func focusTargetItemIsAvailable(_ target: DetailsFocusTarget) -> Bool {
        switch target.kind {
        case .moreLikeThis:
            return uiState.moreLikeThis.contains(where: { $0.id == target.itemID })
        case .collection:
            return uiState.collection?.items.contains(where: { $0.id == target.itemID }) ?? false
        case .cast:
            return resolvedFocusItemID(for: target) != nil
        case .network:
            return displayedNetworks.contains(where: { $0.id == target.itemID })
        case .production:
            return displayedProductionCompanies.contains(where: { $0.id == target.itemID })
        }
    }

    private func focusRequestItemID(for kind: DetailsFocusTargetKind) -> String? {
        guard let target = focusRestoreAttemptTarget, target.kind == kind else { return nil }
        return resolvedFocusItemID(for: target)
    }

    private func resolvedFocusItemID(for target: DetailsFocusTarget) -> String? {
        switch target.kind {
        case .moreLikeThis:
            return uiState.moreLikeThis.contains(where: { $0.id == target.itemID }) ? target.itemID : nil
        case .collection:
            return (uiState.collection?.items.contains(where: { $0.id == target.itemID }) ?? false) ? target.itemID : nil
        case .cast:
            let availablePeople = uiState.people.isEmpty ? displayedCastPeople : uiState.people
            if let exactMatch = availablePeople.first(where: { $0.id == target.itemID }) {
                return exactMatch.id
            }
            guard let initialFocusPersonName else { return nil }
            let normalizedName = normalizedPersonName(initialFocusPersonName)
            guard !normalizedName.isEmpty else { return nil }
            return availablePeople.first(where: {
                normalizedPersonName($0.name) == normalizedName
            })?.id
        case .network:
            return displayedNetworks.contains(where: { $0.id == target.itemID }) ? target.itemID : nil
        case .production:
            return displayedProductionCompanies.contains(where: { $0.id == target.itemID }) ? target.itemID : nil
        }
    }

    private func normalizedPersonName(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private func focusedItemID(for kind: DetailsFocusTargetKind) -> String? {
        switch kind {
        case .moreLikeThis: return relatedCardFocus
        case .collection: return collectionCardFocus
        case .cast: return castCardFocus
        case .network: return networkCardFocus
        case .production: return productionCardFocus
        }
    }

    private func setFocusedItemID(_ itemID: String?, for kind: DetailsFocusTargetKind) {
        switch kind {
        case .moreLikeThis: relatedCardFocus = itemID
        case .collection: collectionCardFocus = itemID
        case .cast: castCardFocus = itemID
        case .network: networkCardFocus = itemID
        case .production: productionCardFocus = itemID
        }
    }

    private func beginFocusRestoration(_ target: DetailsFocusTarget, using scrollProxy: ScrollViewProxy) {
        guard initialFocusTarget == target else { return }
        buildLowerSections(upTo: .max)
        if focusRestoreTarget != target {
            if focusRestoreTarget != nil {
                cancelFocusRestoration()
            }
            focusRestoreGeneration &+= 1
            focusRestoreTarget = target
            focusRestoreAttemptTarget = nil
            focusRestoreSectionIsMounted = mountedFocusTargetKinds.contains(target.kind)
        }

        calendarFocusPending = false
        restoreGeneration &+= 1
        restoreEpisodeKey = nil

        guard isFocusTargetSectionEnabled(target) else {
            cancelFocusRestoration()
            requestFocusRestoreFallbackPlayFocus()
            return
        }
        restoreFocusWhenAvailable(using: scrollProxy)
    }

    private func scrollID(for section: TvDetailsFocusSection) -> String {
        switch section {
        case .actions: return TvDetailsScrollID.topSection
        case .episodes: return TvDetailsScrollID.episodesSection
        case .parentalGuide: return TvDetailsScrollID.parentalGuideSection
        case .cast: return TvDetailsScrollID.castSection
        case .related: return TvDetailsScrollID.moreLikeThisSection
        case .network: return TvDetailsScrollID.networkSection
        case .production: return TvDetailsScrollID.productionSection
        case .comments: return TvDetailsScrollID.commentsSection
        }
    }

    private func restoreFocusWhenAvailable(using scrollProxy: ScrollViewProxy) {
        guard let target = focusRestoreTarget else { return }
        guard isEnabled else {
            cancelFocusRestoration()
            return
        }
        guard isFocusTargetSectionEnabled(target) else {
            cancelFocusRestoration()
            requestFocusRestoreFallbackPlayFocus()
            return
        }
        guard focusTargetItemIsAvailable(target) else {
            focusedDetailsSection = .actions
            requestFocusRestoreFallbackPlayFocus(for: target)
            return
        }

        let section = detailsSection(for: target)
        focusedDetailsSection = section
        moveDetails(to: section, animated: false)
        if focusRestoreSectionIsMounted {
            scheduleFocusRestore(using: scrollProxy)
        }
    }

    private func scheduleFocusRestore(using scrollProxy: ScrollViewProxy) {
        guard let target = focusRestoreTarget,
              focusRestoreSectionIsMounted,
              isEnabled,
              isFocusTargetSectionEnabled(target),
              focusTargetItemIsAvailable(target) else { return }
        let section = detailsSection(for: target)
        focusedDetailsSection = section
        guard isDetailsFocusReachable(section) else { return }

        focusRestoreGeneration &+= 1
        let generation = focusRestoreGeneration
        focusRestoreAttemptTarget = target
        for delay in [0.08, 0.24, 0.42] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard focusRestoreGeneration == generation,
                      focusRestoreTarget == target,
                      focusRestoreSectionIsMounted,
                      isEnabled,
                      focusedDetailsSection == section,
                      isDetailsFocusReachable(section),
                      let focusedItemID = resolvedFocusItemID(for: target) else { return }
                setFocusedItemID(focusedItemID, for: target.kind)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            guard focusRestoreGeneration == generation,
                  focusRestoreTarget == target else { return }
            cancelFocusRestoration()
            focusedDetailsSection = .actions
            requestFocusRestoreFallbackPlayFocus()
        }
    }

    private func finishFocusRestoration(
        _ target: DetailsFocusTarget,
        focusedItemID focusedCardID: String,
        using scrollProxy: ScrollViewProxy
    ) {
        guard focusRestoreTarget == target else { return }
        focusRestoreGeneration &+= 1
        let generation = focusRestoreGeneration
        let section = detailsSection(for: target)
        if target.kind == .cast {
            restoredCastFocusGeneration &+= 1
            restoredCastFocusTarget = target
            restoredCastFocusItemID = focusedCardID
        }
        focusRestoreTarget = nil
        focusRestoreAttemptTarget = nil
        onFocusRequestFinished?(target)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard focusRestoreGeneration == generation,
                  focusRestoreSectionIsMounted,
                  isEnabled,
                  focusedDetailsSection == section,
                  focusedItemID(for: target.kind) == focusedCardID else { return }
            moveDetails(to: section, animated: false)
        }
    }

    private func cancelFocusRestoration() {
        detailsFocusMoveGeneration &+= 1
        focusRestoreGeneration &+= 1
        guard let target = focusRestoreTarget else { return }
        focusRestoreTarget = nil
        focusRestoreAttemptTarget = nil
        focusRestoreSectionIsMounted = false
        let requestedItemID = resolvedFocusItemID(for: target) ?? target.itemID
        if focusedItemID(for: target.kind) == requestedItemID {
            setFocusedItemID(nil, for: target.kind)
        }
        onFocusRequestFinished?(target)
    }

    private func requestFocusRestoreFallbackPlayFocus(for target: DetailsFocusTarget? = nil) {
        focusedDetailsSection = .actions
        let generation = detailsFocusMoveGeneration
        DispatchQueue.main.async {
            guard detailsFocusMoveGeneration == generation else { return }
            if let target {
                guard focusRestoreTarget == target else { return }
            } else {
                guard focusRestoreTarget == nil else { return }
            }
            isSettingFocusRestoreFallback = true
            actionFocus = .play
            DispatchQueue.main.async {
                isSettingFocusRestoreFallback = false
            }
        }
    }

    private func setFocusRestoreSectionMounted(
        for kind: DetailsFocusTargetKind,
        mounted: Bool,
        using scrollProxy: ScrollViewProxy
    ) {
        if mounted {
            mountedFocusTargetKinds.insert(kind)
        } else {
            mountedFocusTargetKinds.remove(kind)
        }
        guard focusRestoreTarget?.kind == kind else { return }
        focusRestoreSectionIsMounted = mounted
        if mounted {
            restoreFocusWhenAvailable(using: scrollProxy)
        }
    }

    private func focusRestoreItemDidFocus(
        _ focusedTarget: DetailsFocusTarget,
        using scrollProxy: ScrollViewProxy
    ) {
        guard let target = focusRestoreTarget,
              target.kind == focusedTarget.kind,
              resolvedFocusItemID(for: target) == focusedTarget.itemID else { return }
        finishFocusRestoration(target, focusedItemID: focusedTarget.itemID, using: scrollProxy)
    }

    private func reconcileRestoredCastFocus() {
        guard let target = restoredCastFocusTarget,
              let previousItemID = restoredCastFocusItemID,
              let currentItemID = resolvedFocusItemID(for: target),
              currentItemID != previousItemID else { return }
        let generation = restoredCastFocusGeneration
        DispatchQueue.main.async {
            guard restoredCastFocusGeneration == generation,
                  restoredCastFocusTarget == target,
                  restoredCastFocusItemID == previousItemID,
                  resolvedFocusItemID(for: target) == currentItemID else { return }
            castCardFocus = currentItemID
            restoredCastFocusItemID = currentItemID
        }
    }

    private func clearRestoredCastFocusHandoff() {
        restoredCastFocusGeneration &+= 1
        restoredCastFocusTarget = nil
        restoredCastFocusItemID = nil
    }

    /// The card of the episode the calendar asked for, when the title lists it.
    private func calendarEpisodeFocusKey(in episodes: [NuvioVideo]) -> String? {
        initialFocusEpisode
            .flatMap { $0.pick(from: episodes) }
            .map { TvEpisodeFocus.card($0.id) }
    }

    private func focusCalendarEpisode(_ key: String) {
        focusedDetailsSection = .episodes
        restoreGeneration &+= 1
        restoreEpisodeKey = key
        pendingDirectEpisodeScroll = true
        restoreEpisodeFocus(to: key, generation: restoreGeneration)
    }

    private func restoreEpisodeFocus(to target: String, generation: Int) {
        for delay in [0.12, 0.45] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if restoreGeneration == generation, restoreEpisodeKey == target {
                    setEpisodeFocus(target)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if restoreGeneration == generation, restoreEpisodeKey == target {
                restoreEpisodeKey = nil
            }
        }
    }

    /// Cancel a scroll-first handoff when a newly focused episode control
    /// indicates that the user changed direction.
    private func buildLowerSections(upTo count: Int) {
        guard builtLowerSectionCount < count else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { builtLowerSectionCount = count }
    }

    /// Moves Details to the top of the section focus went to (to the very top for the actions),
    /// by Core Animation: tvOS doesn't scroll Details (`TVScrollLock`), whose scroll for focus
    /// went frame by frame on the main thread and stuttered while the main thread built what
    /// focus brought. tvOS still moves focus to a section off screen. A section not laid out yet
    /// (metadata still loading, the main thread held up) is moved to once its place is known
    /// (`TVScrollTops`); Details' scroll view not on screen yet (just after it opened), tried
    /// again while focus stays in the section.
    private func moveDetails(to section: TvDetailsFocusSection, animated: Bool = true, attempt: Int = 0) {
        let key: String
        if section == .actions {
            key = "actions"
        } else if let below = Self.lowerSection(for: section) {
            key = below.scrollTopKey
        } else {
            return
        }
        let moved = detailsSectionTops.move(to: key, margin: 0, toTop: section == .actions, animated: animated)
        guard !moved,
              detailsSectionTops.scrollView == nil,
              attempt < 40 else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            guard focusedDetailsSection == section else { return }
            moveDetails(to: section, animated: animated, attempt: attempt + 1)
        }
    }

    /// Play asked for again while focus is nowhere as Details opens: the first ask can find Play
    /// not focusable yet, and nothing had focus until tvOS put it on Trailer by itself most of a
    /// second later. Every 100 ms for up to four seconds (a title opened for the first time took
    /// 1.8 s), while focus stays out of the sections.
    private func keepAskingForPlay(attempt: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard openingPlayFocusPending else { return }
            guard focusedDetailsSection == .actions, attempt < 40 else {
                openingPlayFocusPending = false
                return
            }
            if actionFocus == nil { actionFocus = .play }
            keepAskingForPlay(attempt: attempt + 1)
        }
    }

    /// Focus coming to the actions first as Details opens goes to Play: anywhere else (Trailer)
    /// was tvOS's own pick, as a press from nowhere goes where the screen prefers.
    private func settleOpeningPlayFocus(_ focus: DetailsActionFocus?) {
        guard openingPlayFocusPending, let focus else { return }
        openingPlayFocusPending = false
        guard focus != .play else { return }
        actionFocus = .play
    }

    /// The section below the one focus moved into, built now if it isn't yet.
    private func buildSectionBelow(_ section: TvDetailsFocusSection) {
        guard builtLowerSectionCount != .max else { return }
        let order = detailsFocusOrder
        guard let index = order.firstIndex(of: section), index + 1 < order.count,
              let below = Self.lowerSection(for: order[index + 1]),
              let position = activeLowerSections.firstIndex(of: below) else { return }
        buildLowerSections(upTo: position + 1)
    }

    private static func lowerSection(for section: TvDetailsFocusSection) -> TvDetailsLowerSection? {
        switch section {
        case .actions: return nil
        case .episodes: return .configured(.episodes)
        case .parentalGuide: return .parentalGuide
        case .cast: return .configured(.cast)
        case .related: return .configured(.related)
        case .network: return .configured(.network)
        case .production: return .configured(.production)
        case .comments: return .configured(.comments)
        }
    }

    /// Until focus has not moved for `lowerSectionsFocusRest`.
    private func waitForFocusToRest() async {
        while TvDetailsFocusActivity.timeSinceLastMove < Self.lowerSectionsFocusRest {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if Task.isCancelled { return }
        }
    }

    /// Until focus has landed in the action row (at most `lowerSectionsLatest` after opening),
    /// then `lowerSectionsAfterFocus` more, past its animation.
    private func waitForActionFocusToSettle() async {
        let start = DispatchTime.now().uptimeNanoseconds
        while actionFocus == nil,
              DispatchTime.now().uptimeNanoseconds - start < Self.lowerSectionsLatest {
            try? await Task.sleep(nanoseconds: 30_000_000)
            if Task.isCancelled { return }
        }
        guard actionFocus != nil else { return }
        try? await Task.sleep(nanoseconds: Self.lowerSectionsAfterFocus)
    }



    private func cancelPendingFocusHandoff() {
        guard pendingPlayFocusGeneration != nil else { return }
        pendingPlayFocusGeneration = nil
        detailsFocusMoveGeneration &+= 1
    }

    /// Route the season strip back to the primary action explicitly. tvOS has
    /// no spatial candidate above later season pills because Play sits at the
    /// far-left edge, so geometry alone can leave focus stuck on Season 2/3.
    private func focusPlayFromEpisodes() {
        detailsFocusMoveGeneration &+= 1
        let generation = detailsFocusMoveGeneration
        pendingPlayFocusGeneration = nil
        focusedDetailsSection = .actions
        actionFocus = .play

        // tvOS may reassert its spatial choice on the next run-loop turn.
        DispatchQueue.main.async {
            guard detailsFocusMoveGeneration == generation else { return }
            if actionFocus != .play {
                actionFocus = .play
            }
        }
    }

    /// Episodes enter the next section through its heading, matching the
    /// Settings-style focus graph instead of jumping over it to a person card.
    private func focusCastHeaderFromEpisodes() {
        guard hasCastOrTrailer else { return }
        detailsFocusMoveGeneration &+= 1
        let generation = detailsFocusMoveGeneration
        pendingPlayFocusGeneration = nil
        castHeaderFocus = .creatorAndCast

        DispatchQueue.main.async {
            guard detailsFocusMoveGeneration == generation else { return }
            castHeaderFocus = .creatorAndCast
        }
    }

    private func focusParentalGuideFromEpisodes() {
        guard hasParentalGuide, let firstID = uiState.parentalGuide.first?.id else { return }
        detailsFocusMoveGeneration &+= 1
        let generation = detailsFocusMoveGeneration
        pendingPlayFocusGeneration = nil
        focusedDetailsSection = .parentalGuide
        parentalGuideFocus = firstID

        DispatchQueue.main.async {
            guard detailsFocusMoveGeneration == generation else { return }
            parentalGuideFocus = firstID
        }
    }

    private func handleMoveUpFromEpisodes() {
        guard let currentIndex = detailsFocusOrder.firstIndex(of: .episodes), currentIndex > 0 else {
            focusPlayFromEpisodes()
            return
        }
        let targetSection = detailsFocusOrder[currentIndex - 1]
        switch targetSection {
        case .actions:
            focusPlayFromEpisodes()
        case .parentalGuide:
            focusParentalGuideFromEpisodes()
        case .cast:
            focusCastHeaderFromEpisodes()
        default:
            detailsFocusMoveGeneration &+= 1
            pendingPlayFocusGeneration = nil
            focusedDetailsSection = targetSection
        }
    }

    private func handleMoveDownFromEpisodes() {
        guard let currentIndex = detailsFocusOrder.firstIndex(of: .episodes),
              currentIndex + 1 < detailsFocusOrder.count else {
            return
        }
        let targetSection = detailsFocusOrder[currentIndex + 1]
        switch targetSection {
        case .parentalGuide:
            focusParentalGuideFromEpisodes()
        case .cast:
            focusCastHeaderFromEpisodes()
        case .actions:
            focusPlayFromEpisodes()
        default:
            detailsFocusMoveGeneration &+= 1
            pendingPlayFocusGeneration = nil
            focusedDetailsSection = targetSection
        }
    }

    /// The tab of the AniList entry the screen was opened with, unless there is progress to
    /// resume, which picks its own episode.
    private func aniListTabFocus(for meta: NuvioMeta) -> DetailsEpisodeFocus? {
        guard let openedID,
              openedID.caseInsensitiveCompare(meta.id) != .orderedSame,
              let season = AniListTitleIndex.season(ofEntry: openedID, inMeta: meta.id),
              season > 1,
              currentContinueWatchingItem(for: meta) == nil else { return nil }
        return DetailsEpisodeFocus(metaID: meta.id, season: season, episode: 1)
    }

    private func relatedRowsAreEmpty(meta: NuvioMeta?) -> Bool {
        uiState.moreLikeThis.isEmpty
            && (uiState.collection?.items.isEmpty ?? true)
            && AniListTitleIndex.related(metaID: meta?.id ?? "").isEmpty
    }

    private func relatedTitlesRow(
        title: String,
        items: [RelatedTitle],
        scrollProxy: ScrollViewProxy,
        restoresFocusKind: DetailsFocusTargetKind? = nil,
        externalFocus: FocusState<String?>.Binding? = nil
    ) -> some View {
        let restoreTarget = restoresFocusKind != nil && focusRestoreAttemptTarget?.kind == restoresFocusKind
            ? focusRestoreAttemptTarget
            : nil
        return TvDetailsRelatedRow(
            title: title,
            items: items,
            entryLocked: focusedDetailsSection != .related,
            focusRequestID: restoreTarget?.itemID,
            externalFocus: externalFocus,
            onMounted: restoresFocusKind != nil ? {
                setFocusRestoreSectionMounted(for: restoresFocusKind!, mounted: true, using: scrollProxy)
            } : nil,
            onUnmounted: restoresFocusKind != nil ? {
                setFocusRestoreSectionMounted(for: restoresFocusKind!, mounted: false, using: scrollProxy)
            } : nil,
            onItemFocus: restoresFocusKind != nil ? { item in
                focusRestoreItemDidFocus(
                    DetailsFocusTarget(kind: restoresFocusKind!, itemID: item.id),
                    using: scrollProxy
                )
            } : nil,
            onSelect: { item in
                stopBackgroundTrailer(manual: false)
                let resolvedCardId: String = {
                    if item.id.hasPrefix("tt") { return item.id }
                    if let cachedImdb = CinemetaCatalogRepository.cachedMetadata(for: item.id)?.imdbId, cachedImdb.hasPrefix("tt") {
                        return cachedImdb
                    }
                    if item.id.hasPrefix("tmdb:"),
                       let tmdbNum = Int(item.id.dropFirst(5)),
                       let cachedImdb = CinemetaCatalogRepository.cachedImdb(forTmdbId: tmdbNum, type: item.type) {
                        return cachedImdb
                    }
                    return item.id
                }()
                var metaToCache = item.asMeta
                if resolvedCardId.hasPrefix("tt") {
                    metaToCache = metaToCache.withImdbId(resolvedCardId)
                }
                CinemetaCatalogRepository.cacheCatalogMetadata(metaToCache)
                if let restoresFocusKind {
                    cancelFocusRestoration()
                    onOpenTitle?(
                        resolvedCardId,
                        item.type,
                        DetailsFocusTarget(kind: restoresFocusKind, itemID: item.id),
                        items,
                        uiState.people,
                        uiState.companies,
                        uiState.simklRatings,
                        uiState.collection
                    )
                } else {
                    onOpenTitle?(resolvedCardId, item.type, nil, nil, uiState.people, uiState.companies, uiState.simklRatings, uiState.collection)
                }
            },
            onBack: handleDetailsBack,
            onFocus: {
                guard focusRestoreAttemptTarget == nil
                    || focusRestoreAttemptTarget?.kind == .moreLikeThis
                    || focusRestoreAttemptTarget?.kind == .collection else { return }
                if focusedDetailsSection != .related {
                    focusedDetailsSection = .related
                }
            }
        )
    }

    private var hasCastOrTrailer: Bool {
        !displayedCastPeople.isEmpty
    }

    private var displayedCastPeople: [TmdbPersonMetadata] {
        DetailsCastPeopleBuilder.resolve(people: uiState.people, meta: uiState.meta)
    }

    private var displayedNetworks: [MetaCompany] {
        uiState.companies.filter { $0.kind == .network && $0.tmdbId != nil }
    }

    private var displayedProductionCompanies: [MetaCompany] {
        uiState.companies.filter { $0.kind == .production && $0.tmdbId != nil }
    }

    /// Settings has one destination pane; Details has a vertical chain of
    /// sections. Keep only the current section and its immediate neighbors in
    /// the focus graph so tvOS cannot skip Cast and land two rows away.
    private var detailsFocusOrder: [TvDetailsFocusSection] {
        var order: [TvDetailsFocusSection] = [.actions]
        for lowerSection in activeLowerSections {
            switch lowerSection {
            case .parentalGuide:
                if hasParentalGuide {
                    order.append(.parentalGuide)
                }
            case .configured(let section):
                switch section {
                case .episodes:
                    if let meta = uiState.meta, !(meta.videos ?? []).isEmpty {
                        order.append(.episodes)
                    }
                case .cast:
                    if hasCastOrTrailer {
                        order.append(.cast)
                    }
                case .related:
                    if !relatedRowsAreEmpty(meta: uiState.meta) {
                        order.append(.related)
                    }
                case .network:
                    if uiState.companies.contains(where: { $0.kind == .network && $0.tmdbId != nil }) {
                        order.append(.network)
                    }
                case .production:
                    if uiState.companies.contains(where: { $0.kind == .production && $0.tmdbId != nil }) {
                        order.append(.production)
                    }
                case .comments:
                    if hasCommentRows {
                        order.append(.comments)
                    }
                }
            }
        }
        return order
    }

    private func isDetailsFocusReachable(_ section: TvDetailsFocusSection) -> Bool {
        guard let currentIndex = detailsFocusOrder.firstIndex(of: focusedDetailsSection),
              let sectionIndex = detailsFocusOrder.firstIndex(of: section) else {
            return true
        }
        return abs(sectionIndex - currentIndex) <= 1
    }

    // Give series more horizontal room so the episode cards aren't cramped.
    private func detailsWidth(_ proxy: GeometryProxy, hasEpisodes: Bool, showsPoster: Bool) -> CGFloat {
        if TVAppHome.isActive(homeLayout) {
            return showsPoster
                ? min(proxy.size.width, 1_864)
                : (hasEpisodes ? proxy.size.width : min(proxy.size.width * 0.64, 1180))
        }
        if showsPoster {
            return min(proxy.size.width - 80, 1_864)
        }
        return hasEpisodes ? min(proxy.size.width - 96, 2200) : min(proxy.size.width * 0.64, 1180)
    }

    /// A non-blank poster address for the Details screen's poster card.
    private func posterURLString(for meta: NuvioMeta) -> String? {
        guard let poster = meta.posterUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !poster.isEmpty,
              URL(string: poster) != nil else { return nil }
        return poster
    }

    private func currentContinueWatchingItem(
        for meta: NuvioMeta
    ) -> ContinueWatchingItem? {
        if RemoteTrackingState.isProgressSourceAuthenticated {
            return TraktProgressService.currentContinueWatchingItem(for: meta)
        }
        return ContinueWatchingStore.item(for: meta) ?? ContinueWatchingStore.item(for: meta.id)
    }

    private func refreshProgressAfterReturn() {
        guard !reentryProgressRefreshPending else { return }
        reentryProgressRefreshPending = true
        progressRevision &+= 1
        DispatchQueue.main.async {
            reentryProgressRefreshPending = false
        }
    }

}

private enum TvDetailsScrollTiming {
    static let duration = 0.3
}

/// Keeps a Details section as it was while `key` stays the same. A move between sections
/// changes which section owns focus, and that rebuilt every section of Details (the poster
/// cards of More Like This, the cast...) just as the scroll began; now only the two sections
/// whose lock changed redraw. The key holds what a section shows and its lock; its actions
/// read Details' state when they run, so a kept section still acts on the current screen.
private struct TvDetailsSectionSnapshot<Key: Equatable, Content: View>: View, Equatable {
    let key: Key
    let content: Content

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }

    var body: some View { content }
}

extension View {
    fileprivate func detailsSnapshot<Key: Equatable>(_ key: Key) -> some View {
        TvDetailsSectionSnapshot(key: key, content: self).equatable()
    }
}

private struct TvDetailsRowSnapshotKey<Content: Equatable>: Equatable {
    let content: Content
    let entryLocked: Bool
}

/// One card of a Details row, kept as it was while it shows the same thing at the same place.
/// A row redraws when its lock switches (focus comes into it or leaves it) and when it scrolls;
/// that used to rebuild every card in it, just as the move began. Now only the lock, outside
/// the card, changes. `style` holds the settings the row hands the card.
private struct TvDetailsCardSnapshotKey<Item: Equatable>: Equatable {
    let item: Item
    let index: Int
    var style: String = ""
}

private struct TvDetailsCastSnapshot: Equatable {
    let metaID: String
    let cast: [String]?
    let director: [String]?
    let writer: [String]?
    let people: [TmdbPersonMetadata]
    /// The card a focus restore is aiming at. Part of the key so the row redraws when the
    /// restore ends; otherwise its other cards stay disabled after Back from a person's page.
    let focusRequestID: String?
}

private struct TvDetailsEpisodesSnapshotKey: Equatable {
    let meta: NuvioMeta
    let revision: TvDetailsEpisodePresentationRevision
    let continueItem: ContinueWatchingItem?
    let choosingWatchPartyEpisode: Bool
    let restoreEpisodeKey: String?
    let entryLocked: Bool
    let hasManualPlay: Bool
    let episodeFocusRequest: TvEpisodeFocusRequest?
}

private struct TvDetailsSeasonSnapshot: Equatable {
    let seasons: [Int]
    let selectedSeason: Int
    let locked: Bool
}

/// Holds Details' background trailer player and metadata across view updates.
final class TvDetailsTrailerPlayerHolder: TrailerPlayerHolder, @unchecked Sendable {
    var latestMeta: NuvioMeta?
    var delayCompleted = false
    var activeSource: TrailerPlaybackSource?
    var diagnosticObserver: TrailerAVPlayerDiagnosticObserver?
    /// The last fullscreen lookup found no trailer or took too long, or the trailer found doesn't play.
    @Published private(set) var isTrailerUnavailable = false

    /// Runs the fullscreen trailer's `lookup`, given up after `timeout`: one that never
    /// returns would leave the loading message up.
    @MainActor
    func findTrailer(
        timeout: TimeInterval = 15,
        lookup: @escaping () async -> TrailerPlaybackSource?
    ) async -> TrailerPlaybackSource? {
        isTrailerUnavailable = false
        let (answers, answer) = AsyncStream.makeStream(of: TrailerPlaybackSource?.self)
        let search = Task { answer.yield(await lookup()) }
        let limit = Task {
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            answer.yield(nil)
        }
        defer {
            search.cancel()
            limit.cancel()
        }
        let source = await answers.first { _ in true } ?? nil
        // Cancelled: another lookup took over, or the screen closed.
        guard !Task.isCancelled else { return nil }
        isTrailerUnavailable = source == nil
        return source
    }

    /// Follows a found trailer's `item` until it can play. One without a valid address (nil), that
    /// fails, or that isn't ready after `timeout` is unavailable. A slow one keeps loading, and plays
    /// if it gets ready.
    @MainActor
    func watchLoading(of item: AVPlayerItem?, timeout: TimeInterval = 15) async {
        guard let item else {
            isTrailerUnavailable = true
            return
        }
        isTrailerUnavailable = false
        let (changes, change) = AsyncStream.makeStream(of: AVPlayerItem.Status.self)
        let observer = item.observe(\.status, options: [.initial, .new]) { item, _ in change.yield(item.status) }
        let limit = Task {
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            change.yield(.failed)
        }
        defer {
            observer.invalidate()
            limit.cancel()
        }
        for await change in changes where change != .unknown {
            // Cancelled: another trailer took over, or the screen closed.
            guard !Task.isCancelled else { return }
            let status = item.status
            isTrailerUnavailable = status != .readyToPlay
            // Still unknown: the limit passed, and the item may yet get ready.
            guard status == .unknown else { return }
        }
    }
}

/// When focus last moved anywhere, for Details' lower sections (built while it rests).
@MainActor
private enum TvDetailsFocusActivity {
    private static var observer: NSObjectProtocol?
    private static var lastMoveAt: CFTimeInterval = 0

    static func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIFocusSystem.didUpdateNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { lastMoveAt = CACurrentMediaTime() }
        }
    }

    static var timeSinceLastMove: CFTimeInterval {
        CACurrentMediaTime() - lastMoveAt
    }
}



private enum TvDetailsScrollID {
    static let topSection = "tv-details-top-section"
    static let parentalGuideSection = "tv-details-parental-guide-section"
    static let castSection = "tv-details-cast-section"
    static let episodesSection = "tv-details-episodes-section"
    static let moreLikeThisSection = "tv-details-more-like-this"
    static let productionSection = "tv-details-production"
    static let networkSection = "tv-details-network"
    static let commentsSection = "tv-details-comments"
}

private struct TvDetailsScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct TvDetailsScrolledBackdropDimmer: View {
    var isScrolledDown: Bool = false
    @AppStorage(SettingsKey.detailsBackgroundMode) private var backgroundMode = DetailsBackgroundMode.cinematic

    /// The dimming is for the blurred backdrop. The plain backgrounds of
    /// Background Mode → Normal and Dominant Color are shown as they are.
    private var dimsBackdrop: Bool {
        backgroundMode != DetailsBackgroundMode.normal && backgroundMode != DetailsBackgroundMode.dominantColor
    }

    var body: some View {
        ZStack {
            Color.black
                .opacity(isScrolledDown && dimsBackdrop ? 0.45 : 0)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            TvDetailsScrollTransitionShadow(progress: isScrolledDown ? 1 : 0)
        }
        .animation(.easeInOut(duration: 0.35), value: isScrolledDown)
    }
}

private struct TvDetailsScrollTransitionShadow: View {
    let progress: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [
                    .black.opacity(0.34 * progress),
                    .black.opacity(0.12 * progress),
                    .clear
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 72)

            Spacer(minLength: 0)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct TvDetailsBackdrop: View {
    let meta: NuvioMeta
    var blurRadius: CGFloat = 0
    var player: AVPlayer? = nil
    var currentItem: AVPlayerItem? = nil
    var isTrailerVisible: Bool = false
    var onTrailerLayerAvailable: ((AVPlayerLayer) -> Void)? = nil
    var onTrailerReadyForDisplay: (() -> Void)? = nil
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.detailsBackgroundMode) private var backgroundMode = DetailsBackgroundMode.cinematic
    /// The backdrop's main colour, worked out only for Background Mode → Dominant Color.
    @State private var dominantColor: Color?

    @State private var backdropImage: UIImage?
    /// Where `backdropImage` came from. The details open with the card's picture (an AniList
    /// card's poster) and switch to the title's background moments later; the blurred copy is
    /// made from, and kept under, the picture shown, never the one still loading.
    @State private var backdropImageURL: URL?
    /// The backdrop blurred once, faded in over the sharp one instead of blurring it live (a
    /// full-screen blur worked out again on every frame).
    @State private var blurredBackdrop: UIImage?
    @Environment(\.colorSchemeContrast) private var contrast

    private var targetArtworkURL: URL? {
        for candidate in [meta.backgroundUrl, meta.landscapePosterUrl, meta.posterUrl] {
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty, let url = URL(string: trimmed) {
                return url
            }
        }
        return nil
    }

    init(
        meta: NuvioMeta,
        blurRadius: CGFloat = 0,
        player: AVPlayer? = nil,
        currentItem: AVPlayerItem? = nil,
        isTrailerVisible: Bool = false,
        onTrailerLayerAvailable: ((AVPlayerLayer) -> Void)? = nil,
        onTrailerReadyForDisplay: (() -> Void)? = nil
    ) {
        self.meta = meta
        self.blurRadius = blurRadius
        self.player = player
        self.currentItem = currentItem
        self.isTrailerVisible = isTrailerVisible
        self.onTrailerLayerAvailable = onTrailerLayerAvailable
        self.onTrailerReadyForDisplay = onTrailerReadyForDisplay

        var cachedInitial: UIImage? = nil
        var cachedInitialURL: URL? = nil
        for candidate in [meta.backgroundUrl, meta.landscapePosterUrl, meta.posterUrl] {
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty, let url = URL(string: trimmed) {
                if let cached = BackdropImageCache.shared.cachedImage(for: url) {
                    cachedInitial = cached
                    cachedInitialURL = url
                    break
                }
            }
        }
        _backdropImage = State(initialValue: cachedInitial)
        _backdropImageURL = State(initialValue: cachedInitialURL)
    }

    var body: some View {
        let backdropColor = Color.nuvioBackground(amoled: amoled, body: bodyColor)

        ZStack {
            if let backdropImage {
                // One sharp image throughout (switching between two versions of it when the
                // blurred copy arrived could flash as Details opened); live blur only until the
                // blurred copy is ready. Each is drawn in the screen's frame, so a picture of
                // another shape (a poster) can't make the backdrop taller and push the picture
                // below the screen.
                Self.screenFilling(backdropImage)
                    .blur(radius: blurredBackdrop != nil ? 0 : blurRadius, opaque: true)
                    .animation(.easeInOut(duration: 0.35), value: blurRadius)
                    .ignoresSafeArea()
                if let blurredBackdrop {
                    Self.screenFilling(blurredBackdrop)
                        .opacity(blurRadius > 0 ? 1 : 0)
                        .animation(.easeInOut(duration: 0.35), value: blurRadius)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            } else {
                backdropColor.ignoresSafeArea()
            }

            if let player {
                TrailerPlayerSurface(
                    player: player,
                    currentItem: currentItem,
                    sharesPlayer: true,
                    onLayerAvailable: onTrailerLayerAvailable
                ) {
                    onTrailerReadyForDisplay?()
                }
                .scaleEffect(1.35)
                .blur(radius: blurRadius, opaque: true)
                .opacity(isTrailerVisible ? 1 : 0)
                .animation(.easeInOut(duration: 0.35), value: isTrailerVisible)
                .animation(.easeInOut(duration: 0.35), value: blurRadius)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }

            GeometryReader { proxy in
                LinearGradient(
                    stops: BackdropScrim.leadingStops(backdropColor, contrast: contrast),
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: proxy.size.width * BackdropScrim.widthShare(contrast: contrast), height: proxy.size.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            // Settings → Detail Page → Background Mode. Cinematic keeps the
            // blurred backdrop above. The other two cover it with a plain
            // colour once the page is scrolled, which is when the blur shows.
            if let scrolledFill = scrolledFillColor(appBackground: backdropColor) {
                scrolledFill
                    .opacity(blurRadius > 0 ? 1 : 0)
                    .animation(.easeInOut(duration: 0.35), value: blurRadius)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .task(id: targetArtworkURL) {
            guard let url = targetArtworkURL else {
                backdropImage = nil
                backdropImageURL = nil
                return
            }
            if let cached = BackdropImageCache.shared.cachedImage(for: url) {
                backdropImage = cached
                backdropImageURL = url
            } else if let loaded = await BackdropImageCache.shared.image(for: url) {
                guard !Task.isCancelled else { return }
                backdropImage = loaded
                backdropImageURL = url
            }
        }
        // Keyed by the picture shown: blurring when the target changed, while the earlier
        // picture was still shown, kept the poster's blur under the background's address.
        .task(id: backdropImageURL) {
            guard let url = backdropImageURL, let backdropImage else {
                if blurredBackdrop != nil { blurredBackdrop = nil }
                return
            }
            // Live blur meanwhile, not the earlier picture's blurred copy.
            blurredBackdrop = nil
            let blurred = await TvDetailsBlurredBackdrop.image(for: url, from: backdropImage)
            guard !Task.isCancelled else { return }
            blurredBackdrop = blurred
        }
        .task(id: DominantColorRequest(url: backdropImageURL, isWanted: backgroundMode == DetailsBackgroundMode.dominantColor)) {
            guard backgroundMode == DetailsBackgroundMode.dominantColor,
                  let url = backdropImageURL, let backdropImage else {
                if dominantColor != nil { dominantColor = nil }
                return
            }
            let color = await TvDetailsDominantColor.color(for: url, from: backdropImage)
            guard !Task.isCancelled else { return }
            dominantColor = color
        }
        .ignoresSafeArea()
    }

    private struct DominantColorRequest: Equatable {
        let url: URL?
        let isWanted: Bool
    }

    /// The colour behind the scrolled page, or nil for the blurred backdrop.
    private func scrolledFillColor(appBackground: Color) -> Color? {
        switch backgroundMode {
        case DetailsBackgroundMode.normal:
            return appBackground
        case DetailsBackgroundMode.dominantColor:
            // AMOLED Mode keeps its black background.
            return amoled ? appBackground : (dominantColor ?? appBackground)
        default:
            return nil
        }
    }

    /// `image` filling the frame it is given, top first, without setting that frame's size.
    private static func screenFilling(_ image: UIImage) -> some View {
        Color.clear
            .overlay(alignment: .top) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
            .clipped()
    }
}

/// Settings → Detail Page → Background Mode. Cinematic is what the Apple TV
/// has always drawn, so it is the default here.
enum DetailsBackgroundMode {
    static let normal = "Normal"
    static let cinematic = "Cinematic"
    static let dominantColor = "Dominant Color"
    static let options = [normal, cinematic, dominantColor]
}

/// The main colour of a Details backdrop, darkened so the page's white text
/// stays readable over it. Worked out once per picture, off the main thread,
/// from the picture already loaded.
enum TvDetailsDominantColor {
    private final class Box {
        let color: Color
        init(_ color: Color) { self.color = color }
    }

    private static let cache: NSCache<NSURL, Box> = {
        let cache = NSCache<NSURL, Box>()
        cache.countLimit = 24
        return cache
    }()
    private static let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])

    static func color(for url: URL, from image: UIImage) async -> Color? {
        if let cached = cache.object(forKey: url as NSURL) { return cached.color }
        let color = await Task.detached(priority: .userInitiated) {
            TvDetailsDominantColor.average(of: image)
        }.value
        if let color { cache.setObject(Box(color), forKey: url as NSURL) }
        return color
    }

    static func average(of image: UIImage) -> Color? {
        guard let cgImage = image.cgImage, cgImage.width > 0, cgImage.height > 0 else { return nil }
        let input = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIAreaAverage") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: input.extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            output,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        let average = UIColor(
            red: CGFloat(pixel[0]) / 255,
            green: CGFloat(pixel[1]) / 255,
            blue: CGFloat(pixel[2]) / 255,
            alpha: 1
        )
        guard average.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return nil
        }
        // Dark enough for white text, with enough colour left to tell titles apart.
        return Color(hue: Double(hue), saturation: Double(min(saturation * 1.15, 0.85)), brightness: Double(min(brightness, 0.26)))
    }
}

/// The Details backdrop blurred once, small (the blur leaves no detail to keep), off the main
/// thread, as the live blur would draw it at 22 points over a 1920-point-wide screen.
enum TvDetailsBlurredBackdrop {
    static let radius: CGFloat = 22
    private static let pixelWidth: CGFloat = 640
    private static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 12
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { _ in
            cache.removeAllObjects()
        }
        return cache
    }()
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func image(for url: URL, from image: UIImage) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        let blurred = await Task.detached(priority: .userInitiated) {
            TvDetailsBlurredBackdrop.render(image)
        }.value
        if let blurred { cache.setObject(blurred, forKey: url as NSURL) }
        return blurred
    }

    static func render(_ image: UIImage, screenWidth: CGFloat = 1920) -> UIImage? {
        guard let cgImage = image.cgImage, cgImage.width > 0, cgImage.height > 0 else { return nil }
        let scale = min(1, pixelWidth / CGFloat(cgImage.width))
        let input = CIImage(cgImage: cgImage).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let extent = input.extent.integral
        // The image is shown filling the screen's width, so a point there is this many pixels here.
        let pixelsPerPoint = extent.width / screenWidth
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius * pixelsPerPoint, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: extent),
              let rendered = context.createCGImage(output, from: extent) else { return nil }
        return UIImage(cgImage: rendered)
    }
}

/// Settings → Layout → Details Page → Show Poster. A portrait poster card at the
/// trailing edge of the hero; it does not take focus.
struct TvDetailsPoster: View {
    let urlString: String
    let title: String

    @Environment(\.cardAppearance) private var cardAppearance

    private let width: CGFloat = 460
    private var height: CGFloat { width * 1.5 }

    static func cornerRadius(for rawValue: String?) -> CGFloat {
        AppCardStyle.cornerRadius(for: rawValue)
    }

    private var cornerRadius: CGFloat {
        Self.cornerRadius(for: cardAppearance.cardCornerRadius)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        CachedPosterArtwork(
            urlString: urlString,
            width: width,
            height: height,
            placeholder: { placeholder }
        )
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay {
            shape
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.55), radius: 22, y: 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(.isImage)
    }

    private var placeholder: some View {
        ZStack {
            Color.white.opacity(0.07)
            Image(systemName: "photo")
                .font(.system(size: 42, weight: .regular))
                .foregroundColor(.white.opacity(0.28))
        }
    }
}

struct TvDetailsLogo: View {
    let meta: NuvioMeta
    var alignment: Alignment = .leading
    var width: CGFloat = 560
    var height: CGFloat = 162
    var isTVApp: Bool = false

    @State private var loadedLogo: UIImage?
    @State private var loadedLogoURL: URL?

    private var logoURL: URL? {
        meta.logoUrl.flatMap { URL(string: $0) }
    }

    /// The cache is read here too, so a logo Home has already decoded is in the first frame.
    private var logo: UIImage? {
        guard let logoURL else { return nil }
        return loadedLogoURL == logoURL ? loadedLogo : BackdropImageCache.shared.cachedImage(for: logoURL)
    }

    var body: some View {
        Group {
            if let logo {
                if let nameBelow = AniListMetaBuilder.nameUnderLogo(meta, inDetails: true) {
                    // The season's own name under the series' logo.
                    VStack(alignment: alignment == .center ? .center : .leading, spacing: 8) {
                        Image(uiImage: logo)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: isTVApp ? 76 : 84, alignment: alignment)
                        Text(nameBelow)
                            .font(.appFont(size: isTVApp ? 22 : 26, weight: .semibold))
                            .foregroundColor(.white.opacity(0.92))
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                            .fixedSize(horizontal: false, vertical: true)
                            .shadow(color: .black.opacity(0.65), radius: 10, y: 4)
                            .multilineTextAlignment(alignment == .center ? .center : .leading)
                    }
                    .frame(maxWidth: width, alignment: alignment)
                } else {
                    Image(uiImage: logo)
                        .resizable()
                        .scaledToFit()
                }
            } else {
                titleFallback
            }
        }
        .frame(width: width, height: height, alignment: alignment)
        .task(id: logoURL) {
            // No minimum size: a simple logo can be a very small file.
            guard let logoURL,
                  let loaded = await BackdropImageCache.shared.image(for: logoURL, minimumBytes: 0),
                  !Task.isCancelled else { return }
            loadedLogo = loaded
            loadedLogoURL = logoURL
        }
    }

    private var titleFallback: some View {
        Text(meta.name)
            .font(.appFont(size: isTVApp ? 48 : max(30, (58 * height / 162).rounded()), weight: .bold))
            .foregroundColor(.white)
            .lineLimit(2)
            .minimumScaleFactor(0.74)
            .shadow(color: .black.opacity(0.65), radius: 14, y: 6)
            .multilineTextAlignment(alignment == .center ? .center : .leading)
            .frame(maxWidth: width, alignment: alignment)
    }
}

/// Identifies the action-row buttons so focus can be driven programmatically
/// (tvOS doesn't auto-focus the primary button when the details content swaps in
/// after the async load — see `TvDetailsContent`).
private enum DetailsActionFocus: Hashable {
    case play, shuffle, party, watchlist, watched, rate, anilist, mal, kitsu, trailer
}

private enum DetailsCastHeaderFocus: Hashable {
    case creatorAndCast, trailer
}

private struct TvDetailsActionRow: View {
    let isInWatchlist: Bool
    let isWatched: Bool
    var playTitle: String = L10n.string("action_play", fallback: "Play")
    var playHint: String = L10n.string("details_play_hint", fallback: "Starts playback or opens stream sources")
    let onPlayClick: () -> Void
    var onPlayLongPress: (() -> Void)? = nil
    /// Series only: plays a random episode, and Up Next stays random.
    var onShuffleClick: (() -> Void)? = nil
    /// The series is playing in shuffle: the button turns it off.
    var isShuffleOn = false
    var onHostWatchParty: (() -> Void)? = nil
    let onWatchlistClick: () -> Void
    let onWatchedClick: () -> Void
    var rateTitle: String = L10n.string("details_rate", fallback: "Rate")
    var rateAccessibilityLabel: String = L10n.string("details_rate", fallback: "Rate")
    var hasUserRating: Bool = false
    var onRateClick: (() -> Void)? = nil
    /// Settings → Integrations → AniList: the viewer's list status of this title ("Watching 5/12").
    var aniListTitle: String? = nil
    var onAniListClick: (() -> Void)? = nil
    /// Settings → Anime Integrations → MyAnimeList: the viewer's MAL status ("Watching 5/12").
    var malTitle: String? = nil
    var onMALClick: (() -> Void)? = nil
    /// Settings → Anime Integrations → Kitsu: the viewer's Kitsu status.
    var kitsuTitle: String? = nil
    var onKitsuClick: (() -> Void)? = nil
    let onTrailerClick: () -> Void
    var onBack: (() -> Void)? = nil
    var focus: FocusState<DetailsActionFocus?>.Binding
    let entryLocked: Bool
    let onFocus: () -> Void

    /// Moving focus shrinks one button to its icon and widens the next to show its title.
    static let focusAnimation: Animation = .easeOut(duration: 0.2)

    @AppStorage(SettingsKey.homeLayout) private var homeLayout = "Modern"
    @AppStorage(SettingsKey.detailsFocusedButtonTitle) private var focusedButtonTitle = DetailsActionButtonLook.focusedButtonTitleByDefault

    private var isTVApp: Bool { TVAppHome.isActive(homeLayout) }

    var body: some View {
        // TV App skips `GlassEffectContainer` (matching the hero slideshow) so moving focus
        // across 6–10 buttons doesn't re-morph every button's live glass shader together.
        OptionalGlassControlsContainer(enabled: !isTVApp, spacing: 12) {
            HStack(spacing: 26) {
                TvDetailsActionButton(
                    title: playTitle,
                    systemName: "play.fill",
                    accessibilityLabel: playTitle,
                    accessibilityHint: playHint,
                    isPrimary: true,
                    isTVApp: isTVApp,
                    focus: focus,
                    tag: .play,
                    action: onPlayClick,
                    onFocus: onFocus,
                    longPressAction: onPlayLongPress,
                    onBack: onBack
                )

                if let onShuffleClick {
                    TvDetailsActionButton(
                        title: isShuffleOn
                            ? L10n.string("details_shuffle_on", fallback: "Shuffle On")
                            : L10n.string("details_shuffle", fallback: "Shuffle"),
                        systemName: isShuffleOn ? "shuffle.circle.fill" : "shuffle",
                        accessibilityLabel: isShuffleOn
                            ? L10n.string("details_shuffle_on", fallback: "Shuffle On")
                            : L10n.string("details_shuffle", fallback: "Shuffle"),
                        accessibilityHint: isShuffleOn
                            ? L10n.string("details_shuffle_on_hint", fallback: "Turns shuffle off for this series")
                            : L10n.string("details_shuffle_hint", fallback: "Plays a random episode, then keeps Up Next random"),
                        isPrimary: false,
                        isTVApp: isTVApp,
                        focus: focus,
                        tag: .shuffle,
                        action: onShuffleClick,
                        onFocus: onFocus,
                        onBack: onBack
                    )
                    .disabled(entryLocked)
                }

                if let onHostWatchParty {
                    TvDetailsActionButton(
                        title: L10n.string("nav_watch_party", fallback: "Watch Party"),
                        systemName: "person.2.fill",
                        accessibilityLabel: "Create Watch Party",
                        accessibilityHint: "Host a private room for this title",
                        isPrimary: false,
                        isTVApp: isTVApp,
                        focus: focus,
                        tag: .party,
                        action: onHostWatchParty,
                        onFocus: onFocus,
                        onBack: onBack
                    )
                    .disabled(entryLocked)
                }

                TvDetailsActionButton(
                    title: isInWatchlist
                        ? L10n.string("details_in_library", fallback: "In library")
                        : L10n.string("details_add_to_library", fallback: "Add to library"),
                    systemName: isInWatchlist ? "checkmark" : "plus",
                    accessibilityLabel: isInWatchlist
                        ? L10n.string("details_in_library", fallback: "In library")
                        : L10n.string("details_add_to_library", fallback: "Add to library"),
                    accessibilityHint: isInWatchlist
                        ? L10n.string("details_remove_from_library_hint", fallback: "Removes this title from your library")
                        : L10n.string("details_add_to_library_hint", fallback: "Adds this title to your library"),
                    isPrimary: false,
                    isTVApp: isTVApp,
                    focus: focus,
                    tag: .watchlist,
                    action: onWatchlistClick,
                    onFocus: onFocus,
                    onBack: onBack
                )
                .disabled(entryLocked)

                if let onRateClick {
                    TvDetailsActionButton(
                        title: rateTitle,
                        systemName: hasUserRating ? "star.fill" : "star",
                        iconColor: hasUserRating ? Color(red: 0.98, green: 0.78, blue: 0.14) : nil,
                        focusedIconColor: hasUserRating ? Color(red: 0.78, green: 0.48, blue: 0.0) : nil,
                        accessibilityLabel: rateAccessibilityLabel,
                        accessibilityHint: L10n.string("details_rate_hint", fallback: "Rate this title on your connected trackers"),
                        isPrimary: false,
                        isWide: hasUserRating && !isTVApp,
                        isTVApp: isTVApp,
                        focus: focus,
                        tag: .rate,
                        action: onRateClick,
                        onFocus: onFocus,
                        onBack: onBack
                    )
                    .disabled(entryLocked)
                }

                if let onAniListClick {
                    TvDetailsActionButton(
                        title: aniListTitle,
                        systemName: "a.circle.fill",
                        iconURL: URL(string: AniListMetaBuilder.ratingIcon),
                        accessibilityLabel: aniListTitle.map { "AniList: \($0)" } ?? "AniList",
                        accessibilityHint: "Changes this title on your AniList list",
                        isPrimary: false,
                        isWide: true,
                        isTVApp: isTVApp,
                        focus: focus,
                        tag: .anilist,
                        action: onAniListClick,
                        onFocus: onFocus,
                        onBack: onBack
                    )
                    .disabled(entryLocked)
                }

                if let onMALClick {
                    TvDetailsActionButton(
                        title: malTitle,
                        systemName: "m.circle.fill",
                        iconAsset: MALEpisodeRatings.assetName,
                        accessibilityLabel: malTitle.map { "MyAnimeList: \($0)" } ?? "MyAnimeList",
                        accessibilityHint: "Changes this title on your MyAnimeList list",
                        isPrimary: false,
                        isWide: true,
                        isTVApp: isTVApp,
                        focus: focus,
                        tag: .mal,
                        action: onMALClick,
                        onFocus: onFocus,
                        onBack: onBack
                    )
                    .disabled(entryLocked)
                }

                if let onKitsuClick {
                    TvDetailsActionButton(
                        title: kitsuTitle,
                        systemName: "k.circle.fill",
                        iconAsset: "rating_kitsu",
                        accessibilityLabel: kitsuTitle.map { "Kitsu: \($0)" } ?? "Kitsu",
                        accessibilityHint: "Changes this title in your Kitsu library",
                        isPrimary: false,
                        isWide: true,
                        isTVApp: isTVApp,
                        focus: focus,
                        tag: .kitsu,
                        action: onKitsuClick,
                        onFocus: onFocus,
                        onBack: onBack
                    )
                    .disabled(entryLocked)
                }

                TvDetailsActionButton(
                    title: isWatched
                        ? L10n.string("details_mark_as_unwatched", fallback: "Mark as unwatched")
                        : L10n.string("details_mark_as_watched", fallback: "Mark as watched"),
                    systemName: isWatched ? "eye.fill" : "eye.slash.fill",
                    accessibilityLabel: isWatched
                        ? L10n.string("details_watched", fallback: "Watched")
                        : L10n.string("details_not_watched", fallback: "Not watched"),
                    accessibilityHint: isWatched
                        ? L10n.string("details_mark_unwatched_hint", fallback: "Marks this title as unwatched")
                        : L10n.string("details_mark_watched_hint", fallback: "Marks this title as watched"),
                    isPrimary: false,
                    isTVApp: isTVApp,
                    focus: focus,
                    tag: .watched,
                    action: onWatchedClick,
                    onFocus: onFocus,
                    onBack: onBack
                )
                .disabled(entryLocked)

                TvDetailsActionButton(
                    title: L10n.string("details_trailer", fallback: "Trailer"),
                    systemName: "play.rectangle.fill",
                    accessibilityLabel: L10n.string("details_trailer", fallback: "Trailer"),
                    accessibilityHint: L10n.string("details_trailer_hint", fallback: "Plays the trailer when available"),
                    isPrimary: false,
                    isTVApp: isTVApp,
                    focus: focus,
                    tag: .trailer,
                    action: onTrailerClick,
                    onFocus: onFocus,
                    onBack: onBack
                )
                .disabled(entryLocked)
            }
            // As wide as its buttons: in a film's narrower column, AniList's and MAL's wide buttons
            // were squeezed to an icon and "A…". The row may reach past the column's edge instead.
            .fixedSize(horizontal: true, vertical: false)
        }
        .animation(focusedButtonTitle && !TVAppHome.isActive(homeLayout) ? Self.focusAnimation : nil, value: focus.wrappedValue)
        .focusSection()
        .onExitCommand {
            onBack?()
        }
    }
}

/// Settings → Integrations → AniList: finds which AniList entry the play target is, and the
/// menus of the AniList button (list status, score, favourite). Kept out of the details body so
/// the compiler checks it on its own.
private struct TvDetailsAniListMenus: ViewModifier {
    let meta: NuvioMeta
    let episode: NuvioVideo?
    @Binding var target: AniListScrobbler.Target?
    @Binding var showingMenu: Bool
    @Binding var showingScore: Bool

    func body(content: Content) -> some View {
        content
            .task(id: "\(meta.id)|\(episode?.id ?? "")|\(AniListAccount.login?.viewerID ?? 0)|\(MALAccount.login?.userName ?? "")|\(KitsuAccount.login?.userName ?? "")") {
                target = await Self.findTarget(meta: meta, episode: episode)
                if AniListAccount.isLoggedIn, let target, target.hasAniListEntry, !AniListAccount.hasAsked(target.entryID) {
                    await AniListAccount.refreshStates(ids: [target.entryID])
                }
            }
            .confirmationDialog(dialogTitle, isPresented: $showingMenu, titleVisibility: .visible) {
                menuButtons
            } message: {
                Text(dialogMessage)
            }
            .confirmationDialog("Score on AniList", isPresented: $showingScore, titleVisibility: .visible) {
                scoreButtons
            }
    }

    @ViewBuilder
    private var menuButtons: some View {
        if let target {
            let current = AniListAccount.entry(for: target.entryID)?.status
            ForEach(AniListAccount.statuses, id: \.self) { status in
                Button(AniListAccount.statusLabel(status) + (current == status ? " ✓" : "")) {
                    Task { await AniListAccount.setStatus(status, entryID: target.entryID) }
                }
            }
            Button(L10n.string("details_anime_score", fallback: "Score…")) { showingScore = true }
            Button(AniListAccount.mediaState(for: target.entryID)?.isFavourite == true
                ? L10n.string("details_anime_remove_favourite", fallback: "Remove from Favourites")
                : L10n.string("details_anime_add_favourite", fallback: "Add to Favourites")) {
                Task { await AniListAccount.toggleFavourite(entryID: target.entryID) }
            }
            if current != nil {
                Button(L10n.string("details_anime_remove_list", fallback: "Remove from List"), role: .destructive) {
                    Task { await AniListAccount.remove(entryID: target.entryID) }
                }
            }
        }
    }

    @ViewBuilder
    private var scoreButtons: some View {
        if let target {
            ForEach(Array(stride(from: 10, through: 1, by: -1)), id: \.self) { score in
                Button("\(score)/10") {
                    Task { await AniListAccount.setScore(score * 10, entryID: target.entryID) }
                }
            }
            Button(L10n.string("details_anime_remove_score", fallback: "Remove Score"), role: .destructive) {
                Task { await AniListAccount.setScore(0, entryID: target.entryID) }
            }
        }
    }

    /// Which AniList entry the menu changes: the tab of an AniList series, or the entry a
    /// Cinemeta episode was found to be ("Kono Subarashii Sekai ni Shukufuku wo! 2 E5").
    private var dialogTitle: String {
        guard let target else { return "AniList" }
        if AniListMetaBuilder.isAniListID(meta.id) {
            let season = meta.videos?.first(where: { AniListMetaBuilder.aniListID(from: $0.id) == target.entryID })?.season
            let tab = season.flatMap { AniListTitleIndex.tabTitle(metaID: meta.id, season: $0) }
            return "AniList: \(meta.name)" + (tab.map { " · \($0)" } ?? "")
        }
        return "AniList: \(target.label)"
    }

    private var dialogMessage: String {
        guard let target else { return "" }
        guard let entry = AniListAccount.entry(for: target.entryID) else { return L10n.string("details_anime_not_on_list", fallback: "Not on your list yet") }
        return AniListAccount.describe(entry)
    }

    /// The AniList entry and episode of the play target: an AniList title's own, a Cinemeta
    /// anime's as AniList knows it, an AniList series' first entry before any episode.
    private static func findTarget(meta: NuvioMeta, episode: NuvioVideo?) async -> AniListScrobbler.Target? {
        guard AniListAccount.isLoggedIn || MALAccount.isLoggedIn || KitsuAccount.isLoggedIn else { return nil }
        if let found = await AniListScrobbler.target(meta: meta, video: episode, season: episode?.season, episode: episode?.episode) {
            return found
        }
        if AniListMetaBuilder.isAniListID(meta.id), let first = AniListAccount.entryIDs(of: meta).first {
            return AniListScrobbler.Target(entryID: first, episode: 0, label: meta.name)
        }
        // A MyAnimeList or Kitsu series before any episode: its first entry.
        if let own = AnimeSource.entry(from: meta.id), own.source != .anilist, own.source.opensTitles {
            let first = meta.videos?.lazy.compactMap({ video -> Int? in
                guard let found = AnimeSource.entry(from: video.id), found.source == own.source else { return nil }
                return found.id
            }).first ?? own.id
            let maps = AniListOfflineMaps.shared
            let aniList: Int?
            if own.source == .mal {
                aniList = await maps.aniListID(mal: first)
            } else {
                aniList = await maps.aniListID(kitsu: first)
            }
            var offline: AniListOfflineMaps.Entry?
            if let aniList { offline = await maps.entry(aniListID: aniList) }
            return AniListScrobbler.Target(
                entryID: aniList ?? 0,
                episode: 0,
                label: meta.name,
                malID: own.source == .mal ? first : offline?.mal,
                kitsuID: own.source == .kitsu ? first : offline?.kitsu
            )
        }
        return nil
    }
}

/// Details' Kitsu button: the viewer's status of this title in their Kitsu library, and its score.
private struct TvDetailsKitsuMenus: ViewModifier {
    let title: String
    let entryID: Int?
    /// A Kitsu title's own entry.
    var kitsuEntry: Int? = nil
    @Binding var kitsuID: Int?
    @Binding var entry: KitsuAccount.Entry?
    @Binding var showingMenu: Bool
    @Binding var showingScore: Bool
    @State private var revision = 0

    func body(content: Content) -> some View {
        content
            .task(id: "\(entryID ?? 0)|\(kitsuEntry ?? 0)|\(KitsuAccount.login?.userName ?? "")|\(revision)") {
                var found = kitsuEntry
                if found == nil, let entryID, entryID > 0 {
                    found = await AniListOfflineMaps.shared.entry(aniListID: entryID)?.kitsu
                }
                guard KitsuAccount.isLoggedIn, let kitsu = found else {
                    kitsuID = nil
                    entry = nil
                    return
                }
                kitsuID = kitsu
                entry = await KitsuAccount.entry(kitsu: kitsu)
            }
            .onReceive(NotificationCenter.default.publisher(for: KitsuAccount.changedNotification).receive(on: RunLoop.main)) { _ in
                revision &+= 1
            }
            .confirmationDialog("Kitsu: \(title)", isPresented: $showingMenu, titleVisibility: .visible) {
                menuButtons
            } message: {
                Text(message)
            }
            .confirmationDialog("Score on Kitsu", isPresented: $showingScore, titleVisibility: .visible) {
                scoreButtons
            }
    }

    @ViewBuilder
    private var menuButtons: some View {
        if let kitsuID {
            let current = entry?.status
            ForEach(KitsuAccount.statuses, id: \.self) { value in
                Button(KitsuAccount.statusLabel(value) + (current == value ? " ✓" : "")) {
                    let known = entry
                    Task { await KitsuAccount.setStatus(value, kitsu: kitsuID, current: known) }
                }
            }
            Button(L10n.string("details_anime_score", fallback: "Score…")) { showingScore = true }
            if current != nil {
                Button(L10n.string("details_anime_remove_list", fallback: "Remove from List"), role: .destructive) {
                    Task { await KitsuAccount.remove(kitsu: kitsuID) }
                }
            }
        }
    }

    @ViewBuilder
    private var scoreButtons: some View {
        if let kitsuID {
            let score = (entry?.rating ?? 0) / 2
            ForEach(Array(stride(from: 10, through: 1, by: -1)), id: \.self) { value in
                Button("\(value)/10" + (score == value ? " ✓" : "")) {
                    let known = entry
                    Task { await KitsuAccount.setScore(value, kitsu: kitsuID, current: known) }
                }
            }
            Button(L10n.string("details_anime_remove_score", fallback: "Remove Score"), role: .destructive) {
                let known = entry
                Task { await KitsuAccount.setScore(0, kitsu: kitsuID, current: known) }
            }
        }
    }

    private var message: String {
        guard let entry, let current = entry.status else { return L10n.string("details_anime_not_on_list", fallback: "Not on your list yet") }
        var parts = [KitsuAccount.statusLabel(current)]
        parts.append(entry.episodes > 0
            ? L10n.format("details_anime_episodes_progress", fallback: "%1$d/%2$d episodes", entry.progress, entry.episodes)
            : L10n.format("details_anime_episodes_count", fallback: "%d episodes", entry.progress))
        if let rating = entry.rating, rating > 0 {
            parts.append(L10n.format("details_anime_score_format", fallback: "Score %d/10", rating / 2))
        }
        return parts.joined(separator: " · ")
    }
}

/// The MAL button's menus: status, score, remove; for the MAL entry of the AniList entry the
/// AniList button works on.
private struct TvDetailsMALMenus: ViewModifier {
    let title: String
    let entryID: Int?
    /// A MyAnimeList title's own MAL entry.
    var malEntry: Int? = nil
    @Binding var malID: Int?
    @Binding var status: MALAccount.ListStatus?
    @Binding var showingMenu: Bool
    @Binding var showingScore: Bool
    @State private var revision = 0

    func body(content: Content) -> some View {
        content
            .task(id: "\(entryID ?? 0)|\(malEntry ?? 0)|\(MALAccount.login?.userName ?? "")|\(revision)") {
                var found = malEntry
                if found == nil, let entryID, entryID > 0 {
                    found = await MALEpisodeRatings.malID(aniListID: entryID)
                }
                guard MALAccount.isLoggedIn, let mal = found else {
                    malID = nil
                    status = nil
                    return
                }
                malID = mal
                status = await MALAccount.listStatus(mal: mal)
            }
            .onReceive(NotificationCenter.default.publisher(for: MALAccount.changedNotification).receive(on: RunLoop.main)) { _ in
                revision &+= 1
            }
            .confirmationDialog("MyAnimeList: \(title)", isPresented: $showingMenu, titleVisibility: .visible) {
                menuButtons
            } message: {
                Text(message)
            }
            .confirmationDialog("Score on MyAnimeList", isPresented: $showingScore, titleVisibility: .visible) {
                scoreButtons
            }
    }

    @ViewBuilder
    private var menuButtons: some View {
        if let malID {
            let current = status?.status
            ForEach(MALAccount.statuses, id: \.self) { value in
                Button(MALAccount.statusLabel(value) + (current == value ? " ✓" : "")) {
                    let known = status
                    Task { await MALAccount.setStatus(value, mal: malID, current: known) }
                }
            }
            Button(L10n.string("details_anime_score", fallback: "Score…")) { showingScore = true }
            if current != nil {
                Button(L10n.string("details_anime_remove_list", fallback: "Remove from List"), role: .destructive) {
                    Task { await MALAccount.remove(mal: malID) }
                }
            }
        }
    }

    @ViewBuilder
    private var scoreButtons: some View {
        if let malID {
            ForEach(Array(stride(from: 10, through: 1, by: -1)), id: \.self) { score in
                Button("\(score)/10" + (status?.score == score ? " ✓" : "")) {
                    Task { await MALAccount.setScore(score, mal: malID) }
                }
            }
            Button(L10n.string("details_anime_remove_score", fallback: "Remove Score"), role: .destructive) {
                Task { await MALAccount.setScore(0, mal: malID) }
            }
        }
    }

    private var message: String {
        guard let status, let current = status.status else { return L10n.string("details_anime_not_on_list", fallback: "Not on your list yet") }
        var parts = [MALAccount.statusLabel(current)]
        parts.append(status.episodes > 0
            ? L10n.format("details_anime_episodes_progress", fallback: "%1$d/%2$d episodes", status.watched, status.episodes)
            : L10n.format("details_anime_episodes_count", fallback: "%d episodes", status.watched))
        if status.score > 0 { parts.append(L10n.format("details_anime_score_format", fallback: "Score %d/10", status.score)) }
        return parts.joined(separator: " · ")
    }
}

/// Unified Rating button dialogs: resolves all logged-in trackers supporting this title,
/// lets the user pick a tracker when multiple are connected, then submits a 1–10 rating.
private struct TvDetailsRatingMenus: ViewModifier {
    let meta: NuvioMeta
    let aniListTarget: AniListScrobbler.Target?
    let malID: Int?
    let malStatus: MALAccount.ListStatus?
    let kitsuID: Int?
    let kitsuEntry: KitsuAccount.Entry?
    @Binding var availableTrackers: [RatingTracker]
    @Binding var trackerRatings: [RatingTracker: Int]
    @Binding var showingTrackerDialog: Bool
    @Binding var showingValueDialog: Bool
    @Binding var activeTracker: RatingTracker?

    private struct RecentRatingWrite {
        let metaID: String
        let rating: Int?
        let expiresAt: Date
    }

    @State private var pendingTracker: RatingTracker?
    @State private var resolvedLibraryMeta: NuvioMeta?
    @State private var refreshRevision = 0
    @State private var recentWrites: [RatingTracker: RecentRatingWrite] = [:]
    @State private var ratingErrorMessage: String?

    private var taskID: String {
        [
            meta.id,
            meta.imdbId ?? "",
            meta.tmdbId.map(String.init) ?? "",
            String(aniListTarget?.entryID ?? 0),
            String(malID ?? 0),
            String(malStatus?.score ?? -1),
            String(kitsuID ?? 0),
            String(kitsuEntry?.rating ?? -1),
            String(TraktAuthStore.isAuthenticated),
            String(SimklRuntimeSession.authenticatedState() != nil),
            String(MdbListRuntimeSession.isAuthenticated()),
            String(WeTrakrRuntimeSession.isAuthenticated()),
            String(AniListAccount.isLoggedIn),
            String(MALAccount.isLoggedIn),
            String(KitsuAccount.isLoggedIn),
            String(refreshRevision)
        ].joined(separator: "|")
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: meta.id) { _, _ in
                recentWrites = [:]
            }
            .task(id: taskID) {
                let libraryMeta = await AniListService.libraryMeta(for: meta)
                guard !Task.isCancelled else { return }
                resolvedLibraryMeta = libraryMeta
                let trackers = TrackerRatingsService.availableTrackers(
                    meta: meta,
                    libraryMeta: libraryMeta,
                    aniListEntryID: aniListTarget?.entryID,
                    malID: malID,
                    kitsuID: kitsuID
                )
                availableTrackers = trackers
                guard !trackers.isEmpty else {
                    trackerRatings = [:]
                    return
                }
                var fetched = await TrackerRatingsService.fetchRatings(
                    trackers: trackers,
                    meta: meta,
                    libraryMeta: libraryMeta,
                    aniListEntryID: aniListTarget?.entryID,
                    malID: malID,
                    kitsuID: kitsuID,
                    malStatus: malStatus,
                    kitsuEntry: kitsuEntry
                )
                guard !Task.isCancelled else { return }
                let now = Date()
                for (tracker, write) in recentWrites {
                    guard write.metaID == meta.id, write.expiresAt > now else {
                        recentWrites.removeValue(forKey: tracker)
                        continue
                    }
                    if fetched[tracker] == write.rating {
                        recentWrites.removeValue(forKey: tracker)
                    } else if let rated = write.rating {
                        fetched[tracker] = rated
                    } else {
                        fetched.removeValue(forKey: tracker)
                    }
                }
                trackerRatings = fetched
            }
            .onReceive(NotificationCenter.default.publisher(for: TraktAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
                refreshRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: TraktRatingsService.changedNotification).receive(on: RunLoop.main)) { _ in
                refreshRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: SimklAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
                refreshRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: SimklRatingsService.changedNotification).receive(on: RunLoop.main)) { _ in
                refreshRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: MdbListAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
                refreshRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: MdbListRatingsService.changedNotification).receive(on: RunLoop.main)) { _ in
                refreshRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: WeTrakrAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
                refreshRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: WeTrakrRatingsService.changedNotification).receive(on: RunLoop.main)) { _ in
                refreshRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: AniListAccount.changedNotification).receive(on: RunLoop.main)) { _ in
                refreshRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: MALAccount.changedNotification).receive(on: RunLoop.main)) { _ in
                refreshRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: KitsuAccount.changedNotification).receive(on: RunLoop.main)) { _ in
                refreshRevision &+= 1
            }
            .confirmationDialog(
                L10n.format("details_rate_title", fallback: "Rate %@", meta.name),
                isPresented: $showingTrackerDialog,
                titleVisibility: .visible
            ) {
                ForEach(availableTrackers) { tracker in
                    Button(TrackerRatingsService.trackerRowLabel(for: tracker, rating: trackerRatings[tracker])) {
                        pendingTracker = tracker
                    }
                }
            }
            .onChange(of: showingTrackerDialog) { _, isPresented in
                guard !isPresented, let chosen = pendingTracker else { return }
                pendingTracker = nil
                activeTracker = chosen
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    guard activeTracker == chosen else { return }
                    showingValueDialog = true
                }
            }
            .confirmationDialog(
                valueDialogTitle,
                isPresented: $showingValueDialog,
                titleVisibility: .visible
            ) {
                ratingValueButtons
            }
            .alert(
                L10n.string("details_rating_error_title", fallback: "Rating Failed"),
                isPresented: Binding(
                    get: { ratingErrorMessage != nil },
                    set: { if !$0 { ratingErrorMessage = nil } }
                )
            ) {
                Button(L10n.string("action_ok", fallback: "OK"), role: .cancel) {
                    ratingErrorMessage = nil
                }
            } message: {
                Text(ratingErrorMessage ?? "")
            }
    }

    private var valueDialogTitle: String {
        guard let activeTracker else {
            return L10n.format("details_rate_title", fallback: "Rate %@", meta.name)
        }
        return L10n.format("details_rate_on_tracker", fallback: "Rate %1$@ on %2$@", meta.name, activeTracker.displayName)
    }

    @ViewBuilder
    private var ratingValueButtons: some View {
        let current = activeTracker.flatMap { trackerRatings[$0] }
        ForEach(Array(stride(from: 10, through: 1, by: -1)), id: \.self) { rating in
            Button("\(rating)/10" + (current == rating ? " ✓" : "")) {
                submitRating(rating, for: activeTracker)
            }
        }
        if current != nil {
            Button(L10n.string("details_remove_rating", fallback: "Remove Rating"), role: .destructive) {
                submitRating(nil, for: activeTracker)
            }
        }
    }

    private func submitRating(_ rating: Int?, for tracker: RatingTracker?) {
        guard let tracker else { return }
        let previous = trackerRatings[tracker]
        let targetMeta = meta
        recentWrites[tracker] = RecentRatingWrite(
            metaID: targetMeta.id,
            rating: rating,
            expiresAt: Date().addingTimeInterval(15)
        )
        if let rating {
            trackerRatings[tracker] = rating
        } else {
            trackerRatings.removeValue(forKey: tracker)
        }
        Task { @MainActor in
            let outcome = await TrackerRatingsService.submitRating(
                rating,
                for: tracker,
                meta: targetMeta,
                libraryMeta: resolvedLibraryMeta,
                aniListEntryID: aniListTarget?.entryID,
                malID: malID,
                kitsuID: kitsuID,
                kitsuEntry: kitsuEntry
            )
            guard !outcome.succeeded, meta.id == targetMeta.id else { return }
            recentWrites.removeValue(forKey: tracker)
            if let previous {
                trackerRatings[tracker] = previous
            } else {
                trackerRatings.removeValue(forKey: tracker)
            }
            if let message = outcome.errorMessage, !message.isEmpty {
                ratingErrorMessage = message
            }
        }
    }
}

private struct TvPlayActionButtonStyle: ButtonStyle {
    let onHold: (() -> Void)?
    @Binding var didTriggerHold: Bool

    @State private var holdTask: Task<Void, Never>? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            #if os(tvOS)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            #else
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            #endif
            .animation(.easeInOut(duration: 0.2), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, isPressed in
                holdTask?.cancel()
                holdTask = nil
                if isPressed {
                    guard let onHold else { return }
                    holdTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        guard !Task.isCancelled else { return }
                        didTriggerHold = true
                        onHold()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            didTriggerHold = false
                        }
                    }
                }
            }
    }
}

/// A service's icon on a Details action button, in its own colours; `systemName` until it loads.
private struct TvDetailsServiceIcon: View {
    let url: URL?
    var assetName: String? = nil
    let systemName: String
    let size: CGFloat
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let assetName {
                Image(assetName)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            } else if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            } else {
                Image(systemName: systemName)
                    .font(.system(size: size * 0.82, weight: .bold))
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            guard let url else { return }
            image = await PosterArtworkCache.shared.image(for: url, maxPixelSize: 160)
        }
    }
}

private struct TvDetailsActionButton: View {
    let title: String?
    let systemName: String
    /// A service's own icon in place of the symbol (AniList), the symbol until it has loaded.
    var iconURL: URL? = nil
    /// The same from the app's own images (MyAnimeList).
    var iconAsset: String? = nil
    var iconColor: Color? = nil
    var focusedIconColor: Color? = nil
    let accessibilityLabel: String
    var accessibilityHint: String? = nil
    let isPrimary: Bool
    /// Shows its title even when not focused: a list status such as "Watching 5/12".
    var isWide: Bool = false
    var isTVApp: Bool = false
    var focus: FocusState<DetailsActionFocus?>.Binding
    let tag: DetailsActionFocus
    let action: () -> Void
    let onFocus: () -> Void
    var longPressAction: (() -> Void)? = nil
    var onBack: (() -> Void)? = nil

    @AppStorage(SettingsKey.detailsFocusedButtonTitle) private var focusedButtonTitle = DetailsActionButtonLook.focusedButtonTitleByDefault
    @State private var didTriggerHold = false
    private var tvAppKind: TVAppHeroButtonLook.Kind { isPrimary ? .main : .round }
    private var isFocused: Bool { focus.wrappedValue == tag }

    private var showsTitle: Bool {
        DetailsActionButtonLook.showsTitle(
            hasTitle: title != nil,
            isPrimary: isPrimary,
            isWide: isWide,
            isFocused: isFocused,
            rowHasFocus: focus.wrappedValue != nil,
            // TV App keeps Play and wide status buttons labeled and leaves icon buttons round.
            focusedButtonTitle: isTVApp ? false : focusedButtonTitle
        )
    }

    private var isFilled: Bool {
        isTVApp
            ? isFocused
            : DetailsActionButtonLook.isFilled(isPrimary: isPrimary, isFocused: isFocused, focusedButtonTitle: focusedButtonTitle)
    }

    var body: some View {
        let side: CGFloat = isTVApp ? TVAppHeroButtonLook.side : 98
        let mainMinWidth: CGFloat = isTVApp ? TVAppHeroButtonLook.mainMinWidth : 228
        let symbolSize: CGFloat = isTVApp
            ? TVAppHeroButtonLook.glyphSize(tvAppKind)
            : (isPrimary ? 30 : 36)
        let titleFontSize: CGFloat = isTVApp ? 28 : 32
        let titleFontWeight: Font.Weight = isTVApp ? .semibold : .medium
        let iconSpacing: CGFloat = showsTitle ? (isTVApp ? 12 : 16) : 0
        let horizontalPadding: CGFloat = showsTitle
            ? (isPrimary ? (isTVApp ? 30 : 44) : (isTVApp ? 24 : 32))
            : 0
        Button(action: {
            if didTriggerHold {
                didTriggerHold = false
                return
            }
            action()
        }) {
            HStack(spacing: iconSpacing) {
                if iconURL != nil || iconAsset != nil {
                    TvDetailsServiceIcon(url: iconURL, assetName: iconAsset, systemName: systemName, size: isTVApp ? 32 : 44)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: systemName)
                        .font(.system(size: symbolSize, weight: .bold))
                        .foregroundColor((isFilled ? focusedIconColor : iconColor) ?? foregroundColor)
                        .accessibilityHidden(true)
                }

                if let title, !isTVApp || showsTitle {
                    // On non-TV App layouts keep the hidden title mounted so it widens and fades
                    // with the capsule. On TV App icon buttons stay fixed circles, so skip it.
                    Text(title)
                        .font(.appFont(size: titleFontSize, weight: titleFontWeight))
                        .lineLimit(1)
                        // A shown title is never cut short ("Watching 5/12", never "A…").
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(width: showsTitle ? nil : 0, alignment: .leading)
                        .opacity(showsTitle ? 1 : 0)
                        .accessibilityHidden(true)
                }
            }
            .foregroundColor(foregroundColor)
            .animation(
                isTVApp ? .linear(duration: TVAppHeroButtonLook.glyphColourDuration) : nil,
                value: isFilled
            )
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: showsTitle && isPrimary ? mainMinWidth : side, maxWidth: showsTitle ? nil : side, minHeight: side)
            .frame(height: side)
            // TV App's resting glass is nearly black so it doesn't lighten the backdrop.
            .background(Color.black.opacity(isTVApp && !isFilled ? 0.5 : 0), in: Capsule())
            // While the button grows or shrinks, its title stays inside it.
            .clipShape(Capsule())
            // Only the focused button is white, so the white button is always where focus is.
            // TV App fills the main button with light grey and the round ones with white.
            .modifier(TvDetailsActionBackground(
                filled: isFilled,
                fill: isTVApp && isPrimary ? Color(white: 0.9) : .white
            ))
            .overlay {
                if isTVApp {
                    Capsule()
                        .strokeBorder(Color.white.opacity(isFilled ? 0 : 0.1), lineWidth: 1.5)
                }
            }
            .shadow(
                color: .black.opacity(isFocused ? 0.35 : 0),
                radius: isTVApp ? 18 : (isFocused ? 18 : 0),
                y: isTVApp ? 8 : (isFocused ? 8 : 0)
            )
            .animation(
                isTVApp ? .easeOut(duration: TVAppHeroButtonLook.fillDuration(isFilled: isFilled)) : nil,
                value: isFilled
            )
        }
        .buttonStyle(TvPlayActionButtonStyle(onHold: longPressAction, didTriggerHold: $didTriggerHold))
        .focused(focus, equals: tag)
        .focusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? (isTVApp ? TVAppHeroButtonLook.focusScale(tvAppKind) : 1.08) : 1)
        // TV App uses the hero buttons' spring in / slow ease out; other layouts keep the row timing.
        .animation(
            isTVApp
                ? TVAppHeroButtonLook.moveAnimation(isFocused: isFocused)
                : (focusedButtonTitle ? TvDetailsActionRow.focusAnimation : .easeOut(duration: 0.14)),
            value: isFocused
        )
        .onChange(of: isFocused) { _, focused in
            if focused { onFocus() }
            didTriggerHold = false
        }
        .onExitCommand {
            onBack?()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .modifier(OptionalAccessibilityHint(hint: accessibilityHint))
    }

    private var foregroundColor: Color {
        isFilled ? .black : .white
    }
}

/// When a Details action button shows its title and is white.
enum DetailsActionButtonLook {
    /// Settings → Details Page → Focused Button Title starts on.
    static let focusedButtonTitleByDefault = true

    /// With Settings → Details Page → Focused Button Title on, the focused button shows its
    /// title and the others only their icon, and while focus is elsewhere on the page Play
    /// shows its title ("Next S3 E8"). Off, Play shows its title and the others their icon.
    /// AniList, MyAnimeList and Kitsu (`isWide`) always show their list status.
    static func showsTitle(
        hasTitle: Bool,
        isPrimary: Bool,
        isWide: Bool,
        isFocused: Bool,
        rowHasFocus: Bool,
        focusedButtonTitle: Bool
    ) -> Bool {
        guard hasTitle else { return false }
        guard focusedButtonTitle else { return isPrimary || isWide }
        return isFocused || isWide || (isPrimary && !rowHasFocus)
    }

    /// On, only the focused button is white, so the white button is always where focus is.
    /// Off, Play is white too.
    static func isFilled(isPrimary: Bool, isFocused: Bool, focusedButtonTitle: Bool) -> Bool {
        focusedButtonTitle ? isFocused : (isPrimary || isFocused)
    }

    /// TV App defaults the Details action buttons below the title/info block (matching its hero
    /// slideshow); other layouts default them above unless the user explicitly chooses otherwise.
    static func actionsBelowInfo(storedValue: Bool?, homeLayout: String) -> Bool {
        storedValue ?? TVAppHome.isActive(homeLayout)
    }
}

/// The action button's capsule. It stays the same view whether filled or not, so moving focus
/// resizes and recolours it. `TvDetailsGlassBackground` builds the two looks as different views,
/// and those fade into each other at their old and new sizes while the row moves.
struct TvDetailsActionBackground: ViewModifier {
    let filled: Bool
    /// False leaves the button bare until it is filled, like TV App's next-title chevron.
    var glassAtRest = true
    /// The colour of the filled button. TV App's main hero button is light grey.
    var fill: Color = .white

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            // Filled, the white covers the glass, so the glass is turned off. `.identity` draws
            // no glass and keeps this the same view.
            content
                .background(fill.opacity(filled ? 1 : 0), in: Capsule())
                .glassEffect(filled || !glassAtRest ? Glass.identity : Glass.regular.interactive(), in: Capsule())
        } else if glassAtRest {
            content
                .background(fill.opacity(filled ? 1 : 0), in: Capsule())
                .background(.ultraThinMaterial, in: Capsule())
                .background(Color.black.opacity(filled ? 0 : 0.30), in: Capsule())
        } else {
            // A button keeps glassAtRest for its life, so this branch never swaps with the one
            // above on the same button.
            content
                .background(fill.opacity(filled ? 1 : 0), in: Capsule())
        }
    }
}

private struct OptionalAccessibilityHint: ViewModifier {
    let hint: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let hint, !hint.isEmpty {
            content.accessibilityHint(hint)
        } else {
            content
        }
    }
}

private struct OptionalGlassControlsContainer<Content: View>: View {
    let enabled: Bool
    var spacing: CGFloat = 28
    @ViewBuilder var content: Content

    var body: some View {
        if enabled {
            GlassControlsContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

private struct TvDetailsSummary: View {
    let meta: NuvioMeta
    /// The series' creators, from TMDB's "created by"; empty when unknown.
    var creators: [String] = []
    var simkl: SimklTitleRatings? = nil
    var isBackgroundTrailerPlaying: Bool = false
    var isTVApp: Bool = false
    var isSynopsisDisabled: Bool = false
    var onSynopsisFocus: (() -> Void)? = nil
    var onSynopsisSelect: ((String) -> Void)? = nil
    var onSynopsisBack: (() -> Void)? = nil
    @State private var isSynopsisFocused = false
    @Environment(\.colorSchemeContrast) private var contrast

    private var textOpacity: Double {
        if isBackgroundTrailerPlaying && !isSynopsisFocused {
            return 0.85
        }
        return 1.0
    }

    var body: some View {
        let separator = isTVApp ? " · " : "  •  "
        VStack(alignment: .leading, spacing: 0) {
            if let creatorLine {
                Text(creatorLine)
                    .font(.appFont(size: isTVApp ? 22 : 28, weight: .regular))
                    .foregroundColor(.white.opacity(contrast.secondaryTextOpacity(0.65)))
                    .padding(.bottom, isTVApp ? 14 : 24)
            }

            if !externalRatingBadges.isEmpty {
                TvDetailsRatingsRow(badges: externalRatingBadges, isTVApp: isTVApp)
                    .padding(.bottom, isTVApp ? 16 : 28)
            }

            if let description = DetailsSynopsis.normalizedText(meta.description) {
                TvDetailsSynopsis(
                    description: description,
                    maxWidth: isTVApp ? 720 : 960,
                    isTVApp: isTVApp,
                    isDisabled: isSynopsisDisabled,
                    onFocusChange: { isSynopsisFocused = $0 },
                    onFocus: onSynopsisFocus,
                    onSelect: onSynopsisSelect,
                    onBack: onSynopsisBack
                )
                .padding(.bottom, isTVApp ? 16 : 24)
            }

            if !primaryMetaItems.isEmpty || certificationLabel != nil || statusLabel != nil || !secondaryMetaItems.isEmpty {
                VStack(alignment: .leading, spacing: isTVApp ? 10 : 16) {
                    if !primaryMetaItems.isEmpty {
                        Text(primaryMetaItems.joined(separator: separator))
                            .font(.appFont(size: isTVApp ? 24 : 27, weight: .medium))
                            .foregroundColor(.white.opacity(contrast.secondaryTextOpacity(isTVApp ? 0.92 : 0.60)))
                            .lineLimit(2)
                    }

                    if certificationLabel != nil || statusLabel != nil || !secondaryMetaItems.isEmpty {
                        HStack(spacing: isTVApp ? 10 : 14) {
                            if certificationLabel != nil || statusLabel != nil {
                                HStack(spacing: isTVApp ? 8 : 10) {
                                    if let certificationLabel {
                                        Text(certificationLabel)
                                            .font(.appFont(size: isTVApp ? 16 : 22, weight: .semibold))
                                            .foregroundColor(.white.opacity(isTVApp ? 0.95 : 0.88))
                                    }

                                    if certificationLabel != nil && statusLabel != nil {
                                        Rectangle()
                                            .fill(Color.white.opacity(0.35))
                                            .frame(width: 1.5, height: isTVApp ? 14 : 18)
                                    }

                                    if let statusLabel {
                                        Text(statusLabel)
                                            .font(.appFont(size: isTVApp ? 16 : 22, weight: .semibold))
                                            .foregroundColor(.white.opacity(isTVApp ? 0.95 : 0.88))
                                    }
                                }
                                .padding(.horizontal, isTVApp ? 6 : 14)
                                .padding(.vertical, isTVApp ? 2 : 6)
                                .overlay(
                                    RoundedRectangle(cornerRadius: isTVApp ? 4 : 9, style: .continuous)
                                        .stroke(Color.white.opacity(isTVApp ? 0.8 : 0.45), lineWidth: 1.5)
                                )
                            }

                            if !secondaryMetaItems.isEmpty {
                                Text(((certificationLabel != nil || statusLabel != nil) ? (isTVApp ? "· " : "•  ") : "") + secondaryMetaItems.joined(separator: separator))
                                    .font(.appFont(size: 24, weight: .medium))
                                    .foregroundColor(.white.opacity(isTVApp ? 0.92 : 0.88))
                                    .lineLimit(1)
                            }

                            CatalogQualityHeroBadgeView(
                                meta: meta,
                                fontSize: isTVApp ? 16 : 22,
                                horizontalPadding: isTVApp ? 6 : 14,
                                verticalPadding: isTVApp ? 2 : 6,
                                cornerRadius: isTVApp ? 4 : 9,
                                textOpacity: isTVApp ? 0.95 : 0.88,
                                borderOpacity: isTVApp ? 0.8 : 0.45
                            )
                        }
                    }
                }
            }
        }
        .opacity(textOpacity)
        .animation(.easeInOut(duration: 0.35), value: textOpacity)
    }

    private var creatorLine: String? {
        DetailsCreditLine.text(for: meta, creators: creators)
    }

    private var certificationLabel: String? {
        guard let cert = meta.certification?.trimmingCharacters(in: .whitespacesAndNewlines), !cert.isEmpty else {
            return nil
        }
        return cert
    }

    /// Series status badge ("ENDED" / "ONGOING"); nil for movies.
    private var statusLabel: String? { meta.statusBadgeLabel }

    private var primaryMetaItems: [String] {
        var items = Array((meta.genres ?? []).prefix(3))
        // Series show the year range ("2026–"); movies show the full release date.
        if meta.isSeries {
            if let info = meta.releaseInfo, !info.isEmpty {
                items.append(info)
            } else if let year = meta.year {
                items.append(String(year))
            }
        } else if let date = releaseDisplay {
            items.append(date)
        } else if let year = meta.year {
            items.append(String(year))
        }
        return items
    }

    private var secondaryMetaItems: [String] {
        var items: [String] = []
        if let runtime = NuvioRuntimeDisplay.formatted(meta.runtime) {
            items.append(runtime)
        }
        if let country = normalizedCountry(meta.country) {
            items.append(country)
        }
        if let language = normalizedLanguage(meta.language) {
            items.append(language)
        }
        return items
    }

    private func normalizedCountry(_ raw: String?) -> String? {
        DetailsCountryLabel.text(for: raw)
    }

    private func normalizedLanguage(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count == 2 || trimmed.count == 3 {
            return trimmed.uppercased()
        }
        return trimmed.prefix(2).uppercased()
    }

    private var releaseDisplay: String? {
        NuvioDateDisplay.formattedDate(meta.released ?? meta.releaseInfo)
    }

    private var externalRatingBadges: [TvRatingBadge] {
        TvRatingBadge.badges(from: AddonRatingsService.detailsDisplayRatings(for: meta))
    }
}

private struct TvDetailsRatingsRow: View {
    let badges: [TvRatingBadge]
    var isTVApp: Bool = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: isTVApp ? 18 : 26) {
                ForEach(badges) { badge in
                    HStack(spacing: isTVApp ? 6 : 9) {
                        TvRatingIcon(visual: badge.visual, height: isTVApp ? 22 : 38)

                        Text(badge.formattedValue)
                            .font(.appFont(size: isTVApp ? 19 : 28, weight: .semibold))
                            .foregroundColor(.white.opacity(isTVApp ? 0.85 : 0.62))
                    }
                }
            }
        }
        .frame(maxWidth: 950, alignment: .leading)
    }
}

private struct TvDetailsParentalGuideSection: View {
    let warnings: [PlayerContentWarning]
    var maxRowWidth: CGFloat? = nil
    let entryLocked: Bool
    var externalFocus: FocusState<String?>.Binding? = nil
    var onBack: (() -> Void)? = nil
    let onFocus: () -> Void

    @State private var rememberedIndex = 0

    private var entryIndex: Int {
        warnings.indices.contains(rememberedIndex) ? rememberedIndex : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(L10n.string("details_parental_guide", fallback: "Parental Guide"))
                .font(.system(size: 34, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))

            TvDetailsParentalGuideLayout(
                horizontalSpacing: 14,
                verticalSpacing: 12,
                maxRowWidth: maxRowWidth
            ) {
                ForEach(Array(warnings.enumerated()), id: \.element.id) { index, warning in
                    TvDetailsParentalGuidePill(
                        warning: warning,
                        externalFocus: externalFocus,
                        onFocus: {
                            if rememberedIndex != index { rememberedIndex = index }
                            onFocus()
                        },
                        onBack: onBack
                    )
                    .disabled(entryLocked && index != entryIndex)
                }
            }
            .padding(.vertical, 6)
        }
        .focusSection()
        .onExitCommand {
            onBack?()
        }
    }
}

private struct TvDetailsParentalGuidePill: View {
    let warning: PlayerContentWarning
    var externalFocus: FocusState<String?>.Binding? = nil
    let onFocus: () -> Void
    var onBack: (() -> Void)? = nil

    @FocusState private var isFocused: Bool
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false

    private var showsFocusedAppearance: Bool {
        isFocused || externalFocus?.wrappedValue == warning.id
    }

    var body: some View {
        Button(action: {}) {
            HStack(spacing: 10) {
                Circle()
                    .fill(severityColor)
                    .frame(width: 11, height: 11)

                Text(warning.localizedCategoryLabel)
                    .font(.appFont(size: 22, weight: .semibold))
                    .foregroundColor(.white.opacity(showsFocusedAppearance ? 1 : 0.92))
                    .lineLimit(1)

                Text(warning.localizedSeverityLabel)
                    .font(.appFont(size: 22, weight: .regular))
                    .foregroundColor(.white.opacity(showsFocusedAppearance ? 0.80 : 0.60))
                    .lineLimit(1)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(
                Capsule()
                    .fill(Color.white.opacity(showsFocusedAppearance ? 0.20 : 0.11))
            )
            .overlay(
                Capsule()
                    .stroke(
                        showsFocusedAppearance ? AppFocusOutline.color : Color.white.opacity(0.14),
                        lineWidth: showsFocusedAppearance
                            ? (focusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width)
                            : 1
                    )
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: warning.id))
        .focusEffectDisabledIfAvailable()
        .scaleEffect(showsFocusedAppearance ? 1.04 : 1)
        .animation(.easeOut(duration: 0.14), value: showsFocusedAppearance)
        .onChange(of: showsFocusedAppearance) { _, focused in
            if focused { onFocus() }
        }
        .onExitCommand {
            onBack?()
        }
    }

    private var severityColor: Color {
        switch warning.severityLevel {
        case .severe:
            return Color(red: 0.94, green: 0.28, blue: 0.28)
        case .moderate:
            return Color(red: 0.97, green: 0.58, blue: 0.16)
        case .mild:
            return Color(red: 0.95, green: 0.80, blue: 0.22)
        case nil:
            return Color.white.opacity(0.45)
        }
    }
}

private struct TvDetailsParentalGuideLayout: Layout {
    var horizontalSpacing: CGFloat = 12
    var verticalSpacing: CGFloat = 10
    var maxRowWidth: CGFloat? = nil

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = maxRowWidth ?? proposal.width ?? .greatestFiniteMagnitude
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + horizontalSpacing + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            let originX = currentX == 0 ? 0 : currentX + horizontalSpacing
            currentX = originX + size.width
            rowHeight = max(rowHeight, size.height)
            totalWidth = max(totalWidth, currentX)
        }

        return CGSize(
            width: min(totalWidth, maxWidth),
            height: currentY + rowHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let maxWidth = maxRowWidth ?? (bounds.width > 0 ? bounds.width : .greatestFiniteMagnitude)
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + horizontalSpacing + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            let originX = currentX == 0 ? 0 : currentX + horizontalSpacing
            subview.place(
                at: CGPoint(x: bounds.minX + originX, y: bounds.minY + currentY),
                proposal: ProposedViewSize(size)
            )
            currentX = originX + size.width
            rowHeight = max(rowHeight, size.height)
        }
    }
}

enum DetailsCastWindow {
    static let beforeCount = 8
    static let afterCount = 12
    static let initialAfterCount = 3
    static let stepCount = 3

    static func materializedRange(
        totalCount: Int,
        scrollIndex: Int,
        builtAfter: Int
    ) -> Range<Int> {
        guard totalCount > 0 else { return 0..<0 }
        let clampedScroll = min(max(scrollIndex, 0), totalCount - 1)
        let lower = max(0, clampedScroll - beforeCount)
        let upper = min(totalCount, clampedScroll + max(0, builtAfter) + 1)
        return lower..<upper
    }
}

enum DetailsCastPeopleBuilder {
    static func resolve(people: [TmdbPersonMetadata], meta: NuvioMeta?) -> [TmdbPersonMetadata] {
        if !people.isEmpty {
            return people
        }
        guard let meta else { return [] }
        let names = !(meta.cast ?? []).isEmpty
            ? (meta.cast ?? [])
            : ((meta.director ?? []) + (meta.writer ?? []))
        return names.map {
            TmdbPersonMetadata(name: $0, role: nil, profileURL: nil, tmdbId: nil)
        }
    }
}

enum DetailsCastHeaderLabel {
    static func localizationKey(for type: String) -> String {
        let normalized = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["movie", "movies", "film", "films"].contains(normalized) { return "details_director_and_cast" }
        if NuvioMeta.isSeriesType(normalized) { return "details_creator_and_cast" }
        return "details_cast_and_crew"
    }

    static func title(for type: String) -> String {
        switch localizationKey(for: type) {
        case "details_director_and_cast": return L10n.string("details_director_and_cast", fallback: "Director and Cast")
        case "details_creator_and_cast": return L10n.string("details_creator_and_cast", fallback: "Creator and Cast")
        default: return L10n.string("details_cast_and_crew", fallback: "Cast & Crew")
        }
    }
}

private struct TvDetailsCastAndTrailer: View {
    var mediaType: String = ""
    let people: [TmdbPersonMetadata]
    var focusRequestID: String? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var onMounted: (() -> Void)? = nil
    var onUnmounted: (() -> Void)? = nil
    var onPersonFocus: ((TmdbPersonMetadata) -> Void)? = nil
    let onPersonClick: (TmdbPersonMetadata) -> Void
    let onTrailerClick: () -> Void
    var onBack: (() -> Void)? = nil
    var headerFocus: FocusState<DetailsCastHeaderFocus?>.Binding
    let entryLocked: Bool
    let onFocus: () -> Void

    /// The person under the row's title: moved there by Core Animation, as the other rows of
    /// Details. tvOS scrolled this row by itself before: the first person could be cut off at
    /// the screen's edge or out of it, and the row moved in steps of its own.
    @State private var scrollIndex = 0
    /// Keep a sliding window around `scrollIndex` materialized in `HStack` (rather than
    /// `LazyHStack`, which drops off-screen leading cards and breaks Left focus navigation)
    /// while building the initial cards a few at a time so entering Details stays smooth.
    @State private var builtAfter = DetailsCastWindow.initialAfterCount
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true

    private static let spacing: CGFloat = 58

    var body: some View {
        let items = displayPeople
        if !items.isEmpty {
            let window = DetailsCastWindow.materializedRange(
                totalCount: items.count,
                scrollIndex: scrollIndex,
                builtAfter: builtAfter
            )
            VStack(alignment: .leading, spacing: 28) {
                HStack(spacing: 18) {
                    TvDetailsSectionButton(
                        title: DetailsCastHeaderLabel.title(for: mediaType),
                        isSelected: false,
                        focus: headerFocus,
                        tag: .creatorAndCast,
                        onFocus: onFocus,
                        onBack: onBack
                    ) {}
                    .disabled(focusRequestID != nil)

                    Text("|")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundColor(.white.opacity(0.38))

                    TvDetailsSectionButton(
                        title: L10n.string("details_trailer", fallback: "Trailer"),
                        isSelected: false,
                        focus: headerFocus,
                        tag: .trailer,
                        onFocus: onFocus,
                        onBack: onBack,
                        action: onTrailerClick
                    )
                        .disabled(entryLocked || focusRequestID != nil)
                }

                TVCAStrip(index: scrollIndex, step: TvDetailsPersonCard.width + Self.spacing, animated: smoothFocus) {
                    HStack(alignment: .top, spacing: Self.spacing) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, person in
                            if window.contains(index)
                                || person.id == focusRequestID
                                || person.id == externalFocus?.wrappedValue {
                                TvDetailsPersonCard(
                                    person: person,
                                    externalFocus: externalFocus,
                                    onSelect: { onPersonClick(person) },
                                    onFocus: {
                                        if scrollIndex != index { scrollIndex = index }
                                        if builtAfter < DetailsCastWindow.afterCount {
                                            builtAfter = DetailsCastWindow.afterCount
                                        }
                                        onFocus()
                                        onPersonFocus?(person)
                                    },
                                    onBack: onBack
                                )
                                .detailsSnapshot(TvDetailsCardSnapshotKey(item: person, index: index))
                                .disabled(focusRequestID.map { $0 != person.id } ?? entryLocked)
                            } else {
                                Color.clear
                                    .frame(width: TvDetailsPersonCard.width, height: 1)
                            }
                        }
                    }
                }
                .onAppear {
                    positionAtRequestedItem()
                    onMounted?()
                }
                .onChange(of: focusRequestID) { _, _ in
                    positionAtRequestedItem()
                }
                .onChange(of: people.map(\.id)) { _, _ in
                    positionAtRequestedItem()
                }
                .onDisappear {
                    onUnmounted?()
                }
            }
            .focusSection()
            .onExitCommand {
                onBack?()
            }
            .task(id: items.count) {
                let targetAfter = min(max(0, items.count - 1), DetailsCastWindow.afterCount)
                while builtAfter < targetAfter {
                    try? await Task.sleep(nanoseconds: 40_000_000)
                    guard !Task.isCancelled else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        builtAfter = min(targetAfter, builtAfter + DetailsCastWindow.stepCount)
                    }
                }
            }
        }
    }

    private var displayPeople: [TmdbPersonMetadata] {
        people
    }

    /// Back from a person's page: that person under the title, built, for focus to go back to.
    private func positionAtRequestedItem() {
        if let focusRequestID,
           let index = displayPeople.firstIndex(where: { $0.id == focusRequestID }) {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if scrollIndex != index { scrollIndex = index }
                if builtAfter < DetailsCastWindow.afterCount {
                    builtAfter = DetailsCastWindow.afterCount
                }
            }
        } else if !displayPeople.isEmpty, scrollIndex >= displayPeople.count {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                scrollIndex = displayPeople.count - 1
            }
        }
    }
}

private struct TvDetailsSectionButton: View {
    let title: String
    let isSelected: Bool
    var focus: FocusState<DetailsCastHeaderFocus?>.Binding
    let tag: DetailsCastHeaderFocus
    let onFocus: () -> Void
    var onBack: (() -> Void)? = nil
    let action: () -> Void

    /// The heading's own focus. Read from Details' header focus binding, it noticed gaining
    /// focus only when the cast section was redrawn, so the section had to redraw on every move
    /// between its headings; a section kept as it was left the heading unaware. The binding
    /// still follows (and restores) focus, see `.focused(focus, …)`.
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 36, weight: .semibold))
                .foregroundColor(.white.opacity(isFocused || isSelected ? 1 : 0.48))
                .padding(.horizontal, isSelected ? 0 : 4)
                .frame(height: 64)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .focused(focus, equals: tag)
        .focusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? 1.035 : 1)
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .onChange(of: isFocused) { _, focused in
            if focused {
                onFocus()
            }
        }
        .onExitCommand {
            onBack?()
        }
    }
}

// MARK: - More Like This / Production / Comments

private enum TvDetailsHorizontalStrip {
    static let verticalPadding: CGFloat = 28
}

private struct TvDetailsRelatedRow: View {
    let title: String
    let items: [RelatedTitle]
    let entryLocked: Bool
    var focusRequestID: String? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var onMounted: (() -> Void)? = nil
    var onUnmounted: (() -> Void)? = nil
    var onItemFocus: ((RelatedTitle) -> Void)? = nil
    let onSelect: (RelatedTitle) -> Void
    var onBack: (() -> Void)? = nil
    let onFocus: () -> Void

    @State private var scrollIndex = 0
    /// The row's posters come a few at a time, empty space of their size until then: built all
    /// at once (16 or more) as Details built this section, half a second after focus went into
    /// the episodes, they were a 90-150 ms frame. All of them once focus comes into the row.
    @State private var builtCount = Self.firstCards
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = "Modern"
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false

    private static let firstCards = 3
    private static let cardsPerStep = 3

    /// TV App's sizes are Home's only: this row keeps the Default sizes its step and strip assume.
    private var cardLayout: String { TVAppHome.isActive(homeLayout) ? "Modern" : homeLayout }
    private var cardWidth: CGFloat { homeLayout == "Compact" ? 170 : 210 }
    private var cardHeight: CGFloat { homeLayout == "Compact" ? 255 : 315 }
    private var spacing: CGFloat { homeLayout == "Compact" ? 22 : 28 }
    private var step: CGFloat { cardWidth + spacing }
    private var stripHeight: CGFloat {
        cardHeight + 36 + TvDetailsHorizontalStrip.verticalPadding * 2
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(title)
                .font(.system(size: 34, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))

            TVCAStrip(index: scrollIndex, step: step, animated: smoothFocus) {
                HStack(alignment: .bottom, spacing: spacing) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let buildsLater = index >= builtCount
                        PosterCard(
                            meta: item.asMeta,
                            customPosterScreen: .details,
                            onFocus: { _ in
                                if scrollIndex != index { scrollIndex = index }
                                if builtCount < items.count { builtCount = items.count }
                                onFocus()
                                onItemFocus?(item)
                            },
                            externalFocus: externalFocus,
                            externalFocusValue: item.id,
                            layoutMode: cardLayout,
                            showPosterLabels: posterLabels,
                            smoothFocusAnimations: smoothFocus,
                            focusHighlighterEnabled: focusHighlighter,
                            buildsLater: buildsLater
                        ) {
                            onSelect(item)
                        }
                        .detailsSnapshot(TvDetailsCardSnapshotKey(
                            item: item,
                            index: index,
                            style: "\(homeLayout)|\(posterLabels)|\(smoothFocus)|\(focusHighlighter)|\(buildsLater)"
                        ))
                        .disabled(
                            focusRequestID.map { $0 != item.id }
                                ?? (entryLocked && index != scrollIndex)
                        )
                    }
                }
                .padding(.vertical, TvDetailsHorizontalStrip.verticalPadding)
            }
            // Deliberately do not clip this strip to the text column. Like the
            // Home rows, posters keep drawing all the way to the screen edge.
            .frame(height: stripHeight, alignment: .leading)
        }
        .focusSection()
        .onExitCommand {
            onBack?()
        }
        .task {
            while builtCount < items.count {
                try? await Task.sleep(nanoseconds: 40_000_000)
                guard !Task.isCancelled else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    builtCount = min(items.count, builtCount + Self.cardsPerStep)
                }
            }
        }
        .onAppear {
            positionAtRequestedItem()
            onMounted?()
        }
        .onChange(of: focusRequestID) { _, _ in
            positionAtRequestedItem()
        }
        .onChange(of: items.map(\.id)) { _, _ in
            positionAtRequestedItem()
        }
        .onDisappear {
            onUnmounted?()
        }
    }

    private func positionAtRequestedItem() {
        guard let focusRequestID,
              let index = items.firstIndex(where: { $0.id == focusRequestID }) else { return }
        if scrollIndex != index { scrollIndex = index }
        // Focus goes back to that poster: it must be built.
        if builtCount <= index { builtCount = items.count }
    }
}

private struct TvDetailsProductionRow: View {
    let title: String
    let companies: [MetaCompany]
    let entryLocked: Bool
    var focusRequestID: String? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var onMounted: (() -> Void)? = nil
    var onUnmounted: (() -> Void)? = nil
    var onItemFocus: ((MetaCompany) -> Void)? = nil
    let onSelect: (MetaCompany) -> Void
    var onBack: (() -> Void)? = nil
    let onFocus: () -> Void

    @State private var scrollIndex = 0
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true

    private let cardWidth: CGFloat = 200
    private let cardHeight: CGFloat = 166
    private let spacing: CGFloat = 22
    private var step: CGFloat { cardWidth + spacing }
    private var stripHeight: CGFloat {
        cardHeight + TvDetailsHorizontalStrip.verticalPadding * 2
    }

    private var entryCompanyIndex: Int {
        if companies.indices.contains(scrollIndex),
           companies[scrollIndex].tmdbId != nil {
            return scrollIndex
        }
        return companies.firstIndex { $0.tmdbId != nil } ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(title)
                .font(.system(size: 34, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))

            TVCAStrip(index: scrollIndex, step: step, animated: smoothFocus) {
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(Array(companies.enumerated()), id: \.element.id) { index, company in
                        TvDetailsCompanyCard(
                            company: company,
                            externalFocus: externalFocus,
                            onSelect: { onSelect(company) },
                            onFocus: {
                                if scrollIndex != index { scrollIndex = index }
                                onFocus()
                                onItemFocus?(company)
                            },
                            onBack: onBack
                        )
                        .disabled(
                            focusRequestID.map { $0 != company.id }
                                ?? (entryLocked && index != entryCompanyIndex)
                        )
                    }
                }
                .padding(.vertical, TvDetailsHorizontalStrip.verticalPadding)
            }
            .frame(height: stripHeight, alignment: .leading)
        }
        .focusSection()
        .onExitCommand {
            onBack?()
        }
        .onAppear {
            positionAtRequestedCompany()
            onMounted?()
        }
        .onChange(of: focusRequestID) { _, _ in
            positionAtRequestedCompany()
        }
        .onChange(of: companies.map(\.id)) { _, _ in
            positionAtRequestedCompany()
        }
        .onDisappear {
            onUnmounted?()
        }
    }

    private func positionAtRequestedCompany() {
        guard let focusRequestID,
              let index = companies.firstIndex(where: { $0.id == focusRequestID }) else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollIndex = index
        }
    }
}

private struct TvDetailsCompanyCard: View {
    let company: MetaCompany
    var externalFocus: FocusState<String?>.Binding? = nil
    let onSelect: () -> Void
    let onFocus: () -> Void
    var onBack: (() -> Void)? = nil

    @FocusState private var isFocused: Bool
    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw
    @AppStorage(SettingsKey.liquidGlassCards) private var liquidGlassCards = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 14)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }

    private var showsFocusedAppearance: Bool {
        isFocused || externalFocus?.wrappedValue == company.id
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 14) {
                ZStack {
                    shape
                        .fill(Color.white.opacity(liquidGlassCards ? 0.90 : 1))
                    if let logo = company.logoURL, let url = URL(string: logo) {
                        AsyncImage(url: url) { phase in
                            if case .success(let image) = phase {
                                image
                                    .resizable()
                                    .scaledToFit()
                                    .padding(16)
                            } else {
                                Text(company.name)
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundColor(.black)
                                    .multilineTextAlignment(.center)
                                    .padding(12)
                            }
                        }
                    } else {
                        Text(company.name)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(.black)
                            .multilineTextAlignment(.center)
                            .padding(12)
                    }
                }
                .frame(width: 200, height: 100)
                .clipShape(shape)
                .modifier(
                    LiquidGlassCardModifier(
                        cornerRadius: cardCornerRadius,
                        isFocused: showsFocusedAppearance,
                        isEnabled: liquidGlassCards,
                        coveredByArtwork: true
                    )
                )
                .overlay(
                    shape.stroke(
                        showsFocusedAppearance ? AppFocusOutline.color : Color.clear,
                        lineWidth: showsFocusedAppearance ? (focusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width) : 0
                    )
                )
                .shadow(
                    color: Color.black.opacity(showsFocusedAppearance ? 0.55 : 0),
                    radius: showsFocusedAppearance ? 14 : 0,
                    y: showsFocusedAppearance ? 4 : 0
                )

                Text(company.name)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(2)
                    // Reserve room for the longest label so one-line names do
                    // not change the vertical position of neighboring cards.
                    .frame(width: 200, height: 52, alignment: .top)
                    .multilineTextAlignment(.center)
            }
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: company.id))
        .focusEffectDisabledIfAvailable()
        .scaleEffect(showsFocusedAppearance ? 1.05 : 1)
        .animation(.easeOut(duration: 0.14), value: showsFocusedAppearance)
        .onChange(of: showsFocusedAppearance) { _, focused in
            if focused { onFocus() }
        }
        .onExitCommand {
            onBack?()
        }
        .disabled(company.tmdbId == nil)
        .opacity(company.tmdbId == nil ? 0.55 : 1)
    }
}

private struct TvDetailsCommentsRow: View {
    let comments: [TraktCommentReview]
    /// The row's name and its source's logo; Trakt's comments as "Top Comments".
    var title: String? = nil
    var logo: UIImage? = nil
    var logoAsset: String? = nil
    let entryLocked: Bool
    let onSelect: (TraktCommentReview) -> Void
    var onBack: (() -> Void)? = nil
    let onFocus: () -> Void

    @State private var scrollIndex = 0
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true

    private let cardWidth: CGFloat = 420
    private let cardHeight: CGFloat = 240
    private let spacing: CGFloat = 22

    private var stripHeight: CGFloat {
        cardHeight + TvDetailsHorizontalStrip.verticalPadding * 2
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                if let logo {
                    Image(uiImage: logo)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else if let logoAsset {
                    Image(logoAsset)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 34)
                }
                Text(title ?? L10n.string("details_top_comments", fallback: "Top Comments"))
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
            }

            TVCAStrip(index: scrollIndex, step: cardWidth + spacing, animated: smoothFocus) {
                HStack(spacing: 22) {
                    ForEach(Array(comments.enumerated()), id: \.element.id) { index, comment in
                        TvDetailsCommentCard(
                            comment: comment,
                            onSelect: { onSelect(comment) },
                            onFocus: {
                                if scrollIndex != index { scrollIndex = index }
                                onFocus()
                            },
                            onBack: onBack
                        )
                        .detailsSnapshot(TvDetailsCardSnapshotKey(item: comment, index: index))
                        .disabled(entryLocked && index != scrollIndex)
                    }
                }
                .padding(.vertical, TvDetailsHorizontalStrip.verticalPadding)
            }
            // Keep comment cards edge-to-edge as well; the parent vertical
            // scroll view owns the viewport instead of this row clipping it.
            .frame(height: stripHeight, alignment: .leading)
        }
        .focusSection()
        .onExitCommand {
            onBack?()
        }
    }
}

private struct TvDetailsCommentCard: View {
    let comment: TraktCommentReview
    let onSelect: () -> Void
    let onFocus: () -> Void
    var onBack: (() -> Void)? = nil

    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Text(comment.author)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let score = comment.scoreText {
                        Text(score)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(.white.opacity(0.85))
                    }
                    if comment.likes > 0 {
                        Label("\(comment.likes)", systemImage: "heart.fill")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(.white.opacity(0.55))
                    }
                }

                Text(comment.spoiler ? L10n.string("details_spoiler_notice", fallback: "Spoiler — select to read") : (comment.summary ?? comment.comment))
                    .font(.system(size: 22, weight: .regular))
                    .foregroundColor(.white.opacity(comment.spoiler ? 0.45 : 0.82))
                    .lineLimit(5)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                let footer = [comment.displayDate, comment.tag].compactMap { $0 }.joined(separator: " · ")
                if !footer.isEmpty {
                    Text(footer)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(.white.opacity(0.4))
                        .lineLimit(1)
                }
            }
            .padding(24)
            .frame(width: 420, height: 240, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.white.opacity(isFocused ? 0.14 : 0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(
                        isFocused ? AppFocusOutline.color : Color.white.opacity(0.1),
                        lineWidth: isFocused ? AppFocusOutline.width : 1
                    )
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .focusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? 1.03 : 1)
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .onChange(of: isFocused) { _, focused in
            if focused { onFocus() }
        }
        .onExitCommand {
            onBack?()
        }
    }
}

/// A review in parts the remote can move through. tvOS scrolls a scroll view only to what takes
/// the focus, so a long review in one text showed what fit in the window and no more.
enum CommentReadingParts {
    /// Its paragraphs; a paragraph longer than `limit` characters is cut after sentences (a
    /// sentence longer than that, between words), so each part fits the window.
    static func split(_ text: String, limit: Int = 420) -> [String] {
        var parts: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let paragraph = line.trimmingCharacters(in: .whitespaces)
            guard !paragraph.isEmpty else { continue }
            guard paragraph.count > limit else {
                parts.append(paragraph)
                continue
            }
            var sentences: [String] = []
            paragraph.enumerateSubstrings(in: paragraph.startIndex..<paragraph.endIndex, options: .bySentences) { _, _, enclosing, _ in
                sentences.append(String(paragraph[enclosing]))
            }
            if sentences.isEmpty { sentences = [paragraph] }
            var current = ""
            for piece in sentences.flatMap({ $0.count > limit ? words($0, limit: limit) : [$0] }) {
                if !current.isEmpty, current.count + piece.count > limit {
                    parts.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                }
                current += piece
            }
            let last = current.trimmingCharacters(in: .whitespaces)
            if !last.isEmpty { parts.append(last) }
        }
        return parts
    }

    private static func words(_ sentence: String, limit: Int) -> [String] {
        var pieces: [String] = []
        var current = ""
        for word in sentence.split(separator: " ") {
            if !current.isEmpty, current.count + word.count + 1 > limit {
                pieces.append(current + " ")
                current = ""
            }
            current += current.isEmpty ? String(word) : " " + word
        }
        if !current.isEmpty { pieces.append(current + (sentence.hasSuffix(" ") ? " " : "")) }
        return pieces
    }
}

private struct CommentDetailOverlay: View {
    let comment: TraktCommentReview
    let onDismiss: () -> Void

    private enum Focus: Hashable {
        case close
        case part(Int)
    }

    @FocusState private var focus: Focus?
    private let parts: [String]

    init(comment: TraktCommentReview, onDismiss: @escaping () -> Void) {
        self.comment = comment
        self.onDismiss = onDismiss
        parts = CommentReadingParts.split(comment.comment)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.72).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(comment.author)
                            .font(.system(size: 36, weight: .bold))
                            .foregroundColor(.white)
                        let line = [comment.scoreText, comment.tag, comment.displayDate].compactMap { $0 }.joined(separator: " · ")
                        if !line.isEmpty {
                            Text(line)
                                .font(.system(size: 24, weight: .medium))
                                .foregroundColor(.white.opacity(0.5))
                        }
                    }
                    Spacer()
                    Button(action: onDismiss) {
                        Text(L10n.string("action_close", fallback: "Close"))
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(focus == .close ? .black : .white)
                            .padding(.horizontal, 26)
                            .frame(height: 54)
                            .modifier(
                                TvDetailsGlassBackground(
                                    filled: focus == .close,
                                    shape: Capsule()
                                )
                            )
                    }
                        .buttonStyle(PosterCardButtonStyle())
                        .focused($focus, equals: .close)
                }

                // Each part takes the focus in turn, so Down reads on and the text scrolls.
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                            Text(part)
                                .font(.system(size: 28, weight: .regular))
                                .foregroundColor(.white.opacity(0.92))
                                .lineSpacing(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(Color.white.opacity(focus == .part(index) ? 0.08 : 0))
                                )
                                .focusable()
                                .focused($focus, equals: .part(index))
                                .focusEffectDisabledIfAvailable()
                        }
                    }
                    .padding(.horizontal, -14)
                }

                if comment.likes > 0 {
                    Label(L10n.format("details_likes_count", fallback: "%d likes", comment.likes), systemImage: "heart.fill")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                }
            }
            .padding(48)
            .frame(maxWidth: 1100, maxHeight: 620)
            .modifier(
                TvStreamGlass(
                    shape: AppPanelStyle.shape(),
                    tint: nil
                )
            )
            .overlay(
                AppPanelStyle.shape()
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            )
        }
        .onAppear { focus = parts.isEmpty ? .close : .part(0) }
        .onExitCommand(perform: onDismiss)
    }
}

private struct ExpandedSynopsis: Identifiable, Equatable {
    let id: String
    let title: String
    let text: String
}

private struct SynopsisTruncationKey: PreferenceKey {
    static let defaultValue: TvDetailsSynopsisMeasurement? = nil

    static func reduce(
        value: inout TvDetailsSynopsisMeasurement?,
        nextValue: () -> TvDetailsSynopsisMeasurement?
    ) {
        value = nextValue() ?? value
    }
}

private struct TvDetailsSynopsisMeasurement: Equatable {
    let signature: String
    let isTruncated: Bool
}

struct TvDetailsSynopsis: View {
    let description: String
    let maxWidth: CGFloat
    var isTVApp: Bool = false
    var isDisabled: Bool = false
    var onFocusChange: ((Bool) -> Void)? = nil
    var onFocus: (() -> Void)? = nil
    var onSelect: ((String) -> Void)? = nil
    var onBack: (() -> Void)? = nil

    @FocusState private var isFocused: Bool
    @State private var measurement: TvDetailsSynopsisMeasurement?

    private var fontSize: CGFloat { isTVApp ? 24 : 30 }
    private var lineSpacing: CGFloat { isTVApp ? 2 : 8 }
    private var signature: String { "\(isTVApp)|\(AppFontManager.shared.revision)|\(description)" }

    private var isTruncated: Bool {
        if let measurement, measurement.signature == signature {
            return measurement.isTruncated
        }
        return DetailsSynopsis.isTruncated(
            description,
            maxWidth: maxWidth,
            fontSize: fontSize
        )
    }

    private var baseText: some View {
        Text(description)
            .font(.appFont(size: fontSize, weight: .regular))
            .lineSpacing(lineSpacing)
    }

    private var textColor: Color {
        if isTVApp {
            return .white.opacity(isFocused ? 0.95 : 0.75)
        }
        return .white
    }

    @ViewBuilder
    private var measuredSynopsisText: some View {
        baseText
            .foregroundColor(textColor)
            .multilineTextAlignment(.leading)
            .lineLimit(DetailsSynopsis.maxLines)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .background {
                GeometryReader { clampedGeo in
                    let clampedHeight = clampedGeo.size.height
                    let clampedWidth = clampedGeo.size.width
                    baseText
                        .multilineTextAlignment(.leading)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: clampedWidth, alignment: .leading)
                        .hidden()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .background {
                            GeometryReader { fullGeo in
                                let truncated = fullGeo.size.height > clampedHeight + 1
                                Color.clear.preference(
                                    key: SynopsisTruncationKey.self,
                                    value: clampedWidth > 1
                                        ? TvDetailsSynopsisMeasurement(
                                            signature: signature,
                                            isTruncated: truncated
                                        )
                                        : nil
                                )
                            }
                        }
                }
            }
    }

    var body: some View {
        Group {
            if isTruncated, let onSelect {
                Button {
                    onSelect(description)
                } label: {
                    VStack(alignment: .leading, spacing: isTVApp ? 4 : 6) {
                        measuredSynopsisText
                        HStack(spacing: isTVApp ? 4 : 5) {
                            Text(L10n.string("addon_setup_browser_more", fallback: "More"))
                            Image(systemName: "chevron.forward")
                                .font(.system(size: isTVApp ? 13 : 15, weight: .semibold))
                        }
                        .font(.appFont(size: isTVApp ? 16 : 19, weight: .medium))
                        .foregroundColor(.white.opacity(isFocused ? 0.92 : 0.48))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(maxWidth: maxWidth + 28, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.white.opacity(isFocused ? 0.11 : 0))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.white.opacity(isFocused ? 0.18 : 0), lineWidth: 1)
                    )
                    .padding(.horizontal, -14)
                    .padding(.vertical, -8)
                    .animation(.easeOut(duration: 0.16), value: isFocused)
                }
                .buttonStyle(PosterCardButtonStyle())
                .focused($isFocused)
                .focusEffectDisabledIfAvailable()
                .disabled(isDisabled)
                .accessibilityLabel(description)
                .accessibilityHint(L10n.string("addon_setup_browser_more", fallback: "More"))
                .onChange(of: isFocused) { _, focused in
                    onFocusChange?(focused)
                    if focused { onFocus?() }
                }
                .onExitCommand {
                    onBack?()
                }
            } else {
                measuredSynopsisText
            }
        }
        .onPreferenceChange(SynopsisTruncationKey.self) { next in
            guard let next, measurement != next else { return }
            measurement = next
        }
        .onChange(of: isTruncated) { _, truncated in
            if !truncated && isFocused {
                isFocused = false
                onFocusChange?(false)
            }
        }
    }
}

private struct SynopsisDetailOverlay: View {
    let title: String
    let text: String
    let onDismiss: () -> Void

    private enum Focus: Hashable {
        case close
        case part(Int)
    }

    @FocusState private var focus: Focus?
    private let parts: [String]

    init(title: String, text: String, onDismiss: @escaping () -> Void) {
        self.title = title
        self.text = text
        self.onDismiss = onDismiss
        parts = CommentReadingParts.split(text)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.72).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 24) {
                    Text(title)
                        .font(.system(size: 36, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                    Spacer()
                    Button(action: onDismiss) {
                        Text(L10n.string("action_close", fallback: "Close"))
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(focus == .close ? .black : .white)
                            .padding(.horizontal, 26)
                            .frame(height: 54)
                            .modifier(
                                TvDetailsGlassBackground(
                                    filled: focus == .close,
                                    shape: Capsule()
                                )
                            )
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focused($focus, equals: .close)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                            let isPartFocused = parts.count > 1 && focus == .part(index)
                            Text(part)
                                .font(.system(size: 28, weight: .regular))
                                .foregroundColor(.white.opacity(0.92))
                                .lineSpacing(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(Color.white.opacity(isPartFocused ? 0.08 : 0))
                                )
                                .focusable(parts.count > 1)
                                .focused($focus, equals: .part(index))
                                .focusEffectDisabledIfAvailable()
                        }
                    }
                    .padding(.horizontal, -14)
                }
            }
            .padding(48)
            .frame(maxWidth: 1100, maxHeight: 620)
            .modifier(
                TvStreamGlass(
                    shape: AppPanelStyle.shape(),
                    tint: nil
                )
            )
            .overlay(
                AppPanelStyle.shape()
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            )
        }
        .onAppear { focus = parts.count > 1 ? .part(0) : .close }
        .onExitCommand(perform: onDismiss)
    }
}

private enum TvDetailsTrailerControlFocus: Hashable {
    case timeline
    case pip
    case subtitles
    case audio
    case wake
}

private struct TrailerMediaOption: Identifiable, Equatable {
    let id: String
    let title: String
    let isSelected: Bool
    let option: AVMediaSelectionOption?
    /// A YouTube caption track, drawn by the overlay rather than AVPlayer.
    var captionURL: String? = nil
}

/// A YouTube caption line over the fullscreen trailer.
private struct TrailerCaptionText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 44, weight: .semibold))
            .foregroundColor(.white)
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .shadow(color: .black.opacity(0.85), radius: 3, x: 0, y: 1)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 160)
    }
}

private struct TrailerSubtitleMenuButton: View, Equatable {
    let noneOption: TrailerMediaOption
    let options: [TrailerMediaOption]
    let isFocused: Bool
    let onSelect: (TrailerMediaOption) -> Void

    static func == (lhs: TrailerSubtitleMenuButton, rhs: TrailerSubtitleMenuButton) -> Bool {
        lhs.isFocused == rhs.isFocused
            && lhs.noneOption == rhs.noneOption
            && lhs.options == rhs.options
    }

    var body: some View {
        Menu {
            Button {
                onSelect(noneOption)
            } label: {
                HStack {
                    Text(noneOption.title)
                    Spacer()
                    if noneOption.isSelected {
                        Image(systemName: "checkmark")
                    }
                }
            }

            ForEach(options) { option in
                Button {
                    onSelect(option)
                } label: {
                    HStack {
                        Text(option.title)
                        Spacer()
                        if option.isSelected {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "captions.bubble")
                .font(.system(size: 28, weight: .semibold))
                .foregroundColor(isFocused ? .black : .white)
                .frame(width: 70, height: 70)
                .modifier(PlayerGlassCircleButtonBackground(filled: isFocused))
                .frame(width: 70, height: 70)
                .clipShape(Circle())
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .nuvioFocusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? 1.06 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .id("trailer_subtitles_button")
    }
}

private struct TrailerAudioMenuButton: View, Equatable {
    let options: [TrailerMediaOption]
    let isFocused: Bool
    let onSelect: (TrailerMediaOption) -> Void

    static func == (lhs: TrailerAudioMenuButton, rhs: TrailerAudioMenuButton) -> Bool {
        lhs.isFocused == rhs.isFocused
            && lhs.options == rhs.options
    }

    var body: some View {
        Menu {
            if options.isEmpty {
                Button {} label: {
                    HStack {
                        Text(L10n.string("player_default_audio", fallback: "Default Audio"))
                        Spacer()
                        Image(systemName: "checkmark")
                    }
                }
            } else {
                ForEach(options) { option in
                    Button {
                        onSelect(option)
                    } label: {
                        HStack {
                            Text(option.title)
                            Spacer()
                            if option.isSelected {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "waveform")
                .font(.system(size: 28, weight: .semibold))
                .foregroundColor(isFocused ? .black : .white)
                .frame(width: 70, height: 70)
                .modifier(PlayerGlassCircleButtonBackground(filled: isFocused))
                .frame(width: 70, height: 70)
                .clipShape(Circle())
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .nuvioFocusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? 1.06 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .id("trailer_audio_button")
    }
}

struct AVPlayerFullscreenOverlay: View {
    let player: AVPlayer
    let title: String
    let year: Int?
    let isLive: Bool
    let isReady: Bool
    /// No trailer was found, or it doesn't play: says so in place of the loading message.
    let isUnavailable: Bool
    let liveProgrammes: [IPTVProgramme]
    let liveStartedAt: Date?
    /// The trailer's YouTube caption tracks, offered beside the stream's own subtitles.
    let captions: [NuvioSubtitle]
    let onTrailerReady: () -> Void
    let onDismiss: () -> Void

    init(
        player: AVPlayer,
        title: String,
        year: Int?,
        isLive: Bool,
        isReady: Bool,
        isUnavailable: Bool = false,
        liveProgrammes: [IPTVProgramme] = [],
        liveStartedAt: Date? = nil,
        captions: [NuvioSubtitle] = [],
        onTrailerReady: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.player = player
        self.title = title
        self.year = year
        self.isLive = isLive
        self.isReady = isReady
        self.isUnavailable = isUnavailable
        self.liveProgrammes = liveProgrammes
        self.liveStartedAt = liveStartedAt
        self.captions = captions
        self.onTrailerReady = onTrailerReady
        self.onDismiss = onDismiss
    }

    @FocusState private var focusedControl: TvDetailsTrailerControlFocus?
    @StateObject private var liveClock = PlaybackClock()
    @StateObject private var liveSceneViewModel = SceneViewModel(
        coordinator: SceneCoordinator(frameProvider: LiveOverlayNoopSceneFrameProvider())
    )
    @State private var fallbackLiveStartedAt = Date()
    @State private var showLiveInfoPanel = false
    @State private var isPlaying = true
    @State private var isSurfaceReady = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var buffered: Double = 0
    @State private var pendingSeekDelta: Double = 0
    @State private var showControls = true
    @State private var controlsAutoHideSuspended = false
    @State private var pipController: AVPictureInPictureController? = nil
    @State private var audibleGroup: AVMediaSelectionGroup? = nil
    @State private var legibleGroup: AVMediaSelectionGroup? = nil
    @State private var selectedAudioId: String? = nil
    @State private var selectedSubtitleId: String? = nil
    @State private var captionCues: [TrailerCaptionCue] = []
    @State private var captionLoadTask: Task<Void, Never>? = nil
    @State private var controlsHideTask: Task<Void, Never>? = nil
    @State private var seekDebounceTask: Task<Void, Never>? = nil
    @State private var mediaSelectionLoadTask: Task<Void, Never>? = nil
    @State private var liveTelemetryTask: Task<Void, Never>? = nil
    @State private var timeObserverToken: Any? = nil

    static func loadingMessage(isUnavailable: Bool) -> String {
        isUnavailable
            ? L10n.string("trailer_unavailable", fallback: "No trailer available")
            : L10n.string("trailer_loading", fallback: "Loading trailer...")
    }

    private var isSceneEnabled: Bool {
        (ProfileSettings.current.object(forKey: SettingsKey.sceneFeatureEnabled) as? Bool)
            ?? (UserDefaults.standard.object(forKey: SettingsKey.sceneFeatureEnabled) as? Bool)
            ?? true
    }

    private var transportFocusOrder: [TvDetailsTrailerControlFocus] {
        guard isLive else { return [.subtitles, .audio] }
        return (pipController != nil ? [.pip] : []) + [.subtitles, .audio]
    }

    private func isTransportButtonFocusable(_ key: TvDetailsTrailerControlFocus) -> Bool {
        if isLive {
            return transportFocusOrder.contains(key)
        }
        if focusedControl == .timeline {
            return key == (transportFocusOrder.first ?? .subtitles)
        }
        return true
    }

    private var primaryControlFocus: TvDetailsTrailerControlFocus {
        isLive ? (transportFocusOrder.first ?? .subtitles) : .timeline
    }

    private var isPlaybackActive: Bool {
        player.timeControlStatus == .playing
            || (isLive && player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
            || player.rate > 0
    }

    private var targetPosition: Double {
        let position = currentTime + pendingSeekDelta
        return min(max(position, 0), max(duration, 0))
    }

    private var progress: CGFloat {
        let d = max(duration, 0.001)
        return CGFloat(min(max(targetPosition / d, 0), 1))
    }

    private var isTimelineFocused: Bool {
        focusedControl == .timeline || isSeekingOrScrubbing
    }

    private var isSeekingOrScrubbing: Bool {
        pendingSeekDelta != 0
    }

    var body: some View {
        ZStack {
            // 1. Black background
            Color.black.ignoresSafeArea()

            // 2. Keep trailer PiP behavior; live uses its detachable inline AVPlayerLayer surface.
            Group {
                if isLive {
                    IPTVVideoSurface(
                        player: player,
                        videoGravity: .resizeAspect,
                        onLayerAvailable: { layer in
                            guard AVPictureInPictureController.isPictureInPictureSupported(),
                                  pipController?.playerLayer !== layer else { return }
                            pipController = AVPictureInPictureController(playerLayer: layer)
                        }
                    ) {
                        withAnimation(.easeOut(duration: 0.2)) {
                            isSurfaceReady = true
                        }
                        onTrailerReady()
                    }
                } else {
                    TrailerPlayerSurface(
                        player: player,
                        videoGravity: .resizeAspect,
                        sharesPlayer: true,
                        onLayerAvailable: { layer in
                            guard AVPictureInPictureController.isPictureInPictureSupported(),
                                  pipController?.playerLayer !== layer else { return }
                            pipController = AVPictureInPictureController(playerLayer: layer)
                        }
                    ) {
                        withAnimation(.easeOut(duration: 0.2)) {
                            isSurfaceReady = true
                        }
                        onTrailerReady()
                    }
                }
            }
            .ignoresSafeArea()
            .zIndex(0)

            PlayerBottomFade()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .opacity(showControls || showLiveInfoPanel ? 1 : 0)
                .animation(.easeInOut(duration: 0.2), value: showControls || showLiveInfoPanel)
                .zIndex(1)

            if let caption = TrailerCaptions.text(at: currentTime, in: captionCues) {
                TrailerCaptionText(text: caption)
                    .padding(.bottom, showControls ? 250 : 90)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.2), value: showControls)
                    .zIndex(2)
            }

            // 3. Loading Indicator if preparing
            // A trailer taken over while it loads counts as ready: it is asked to play already.
            if isUnavailable || (!isReady && !isSurfaceReady) {
                VStack(spacing: 18) {
                    if !isUnavailable {
                        ProgressView()
                            .scaleEffect(1.4)
                            .tint(.white)
                    }
                    Text(Self.loadingMessage(isUnavailable: isUnavailable))
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                }
                .padding(32)
                .modifier(TvDetailsGlassBackground(filled: false, shape: AppPanelStyle.shape(AppPanelStyle.compactCornerRadius)))
                .transition(.opacity)
                .zIndex(4)
            }

            // 4. Remote wake surface when chrome is hidden
            if !showControls && !showLiveInfoPanel {
                Button {
                    revealControls()
                } label: {
                    Color.clear
                }
                .buttonStyle(PosterCardButtonStyle())
                .focused($focusedControl, equals: .wake)
                .nuvioFocusEffectDisabledIfAvailable()
                .onExitCommand(perform: onDismiss)
                .onPlayPauseCommand(perform: togglePlayPause)
                .onMoveCommand { direction in
                    if isLive, direction == .down, isSceneEnabled {
                        openLiveInfoPanel()
                    } else {
                        revealControls()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .zIndex(2)
            }

            // 5. Aether-style Player Controls Overlay
            GlassControlsContainer {
                VStack {
                    Spacer(minLength: 0)
                    bottomControls
                        .environment(\.playerControlsVisible, showControls && !showLiveInfoPanel)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onExitCommand(perform: handleControlsExit)
            }
            .opacity(showControls && !showLiveInfoPanel ? 1 : 0)
            .allowsHitTesting(showControls && !showLiveInfoPanel)
            .disabled(!showControls || showLiveInfoPanel)
            .accessibilityHidden(!showControls || showLiveInfoPanel)
            .animation(.easeInOut(duration: 0.2), value: showControls)
            .animation(.easeInOut(duration: 0.2), value: showLiveInfoPanel)
            .zIndex(3)

            // 6. Live IPTV Info Menu (ScenePanelView with InSight & Watch Party disabled)
            if isLive && showLiveInfoPanel {
                ScenePanelView(
                    viewModel: liveSceneViewModel,
                    onDismiss: closeLiveInfoPanel
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(5)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showLiveInfoPanel)
        .onAppear {
            setupTimeObserver()
            loadMediaSelectionGroups()
            isPlaying = isPlaybackActive
            if isReady || isPlaying || (player.currentTime().seconds > 0.05 && !player.currentTime().seconds.isNaN) {
                isSurfaceReady = true
                onTrailerReady()
            }
            showControls = true
            scheduleControlsHide(after: 5.0)
            DispatchQueue.main.async {
                focusedControl = primaryControlFocus
            }
        }
        .onChange(of: isPlaying) { _, playing in
            if playing && showControls && !controlsAutoHideSuspended {
                scheduleControlsHide(after: focusedControl == .timeline ? 5.0 : 10.0)
            }
        }
        .onChange(of: isSurfaceReady) { _, ready in
            if ready && showControls && isPlaying && !controlsAutoHideSuspended {
                scheduleControlsHide(after: focusedControl == .timeline ? 5.0 : 10.0)
            }
        }
        .onChange(of: showControls) { _, visible in
            guard isLive, !showLiveInfoPanel else { return }
            DispatchQueue.main.async {
                guard !showLiveInfoPanel else { return }
                if visible {
                    if focusedControl == .wake {
                        focusedControl = primaryControlFocus
                    }
                } else {
                    focusedControl = .wake
                }
            }
        }
        .onChange(of: focusedControl) { oldControl, newControl in
            if newControl == .timeline {
                controlsAutoHideSuspended = false
                scheduleControlsHide(after: 5.0)
            } else if newControl == .subtitles || newControl == .audio || newControl == .pip {
                controlsAutoHideSuspended = false
                scheduleControlsHide(after: 10.0)
            } else if newControl == .wake {
                controlsAutoHideSuspended = false
                controlsHideTask?.cancel()
            } else if newControl != nil {
                controlsAutoHideSuspended = false
                scheduleControlsHide(after: 10.0)
            } else {
                controlsAutoHideSuspended = true
                controlsHideTask?.cancel()
            }
        }
        .onChange(of: captions) { _, newCaptions in
            // Another trailer took over: its tracks replace the old ones.
            guard let selected = selectedSubtitleId, selected.hasPrefix("yt:"),
                  !newCaptions.contains(where: { Self.captionOptionID($0.url) == selected }) else { return }
            clearCaption()
            selectedSubtitleId = nil
        }
        .onDisappear {
            teardownTimeObserver()
            clearCaption()
            pipController = nil
        }
        .onExitCommand {
            if showLiveInfoPanel {
                closeLiveInfoPanel()
            } else if showControls {
                handleControlsExit()
            } else {
                onDismiss()
            }
        }
        .onPlayPauseCommand(perform: togglePlayPause)
        .onReceive(
            NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime).receive(on: RunLoop.main)
        ) { notification in
            guard !isLive,
                  let item = notification.object as? AVPlayerItem,
                  item == player.currentItem else {
                return
            }
            onDismiss()
        }
    }

    // MARK: - Playback title

    private var liveProgrammeSubtitle: String? {
        guard isLive,
              let current = IPTVChannelGuideLookup.currentProgramme(in: liveProgrammes, at: Date()),
              current.title.localizedCaseInsensitiveCompare(title) != .orderedSame else {
            return nil
        }
        return current.title
    }

    private var playbackTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isLive {
                if let subtitle = liveProgrammeSubtitle {
                    Text(subtitle)
                        .font(.system(size: 21, weight: .medium))
                        .foregroundColor(.white.opacity(0.76))
                        .lineLimit(1)
                }
            } else {
                HStack(spacing: 8) {
                    Text(L10n.string("details_trailer", fallback: "Trailer"))
                        .font(.system(size: 21, weight: .medium))
                        .foregroundColor(.white.opacity(0.76))

                    if let year {
                        Text("•")
                            .font(.system(size: 21, weight: .medium))
                            .foregroundColor(.white.opacity(0.48))
                        Text(String(year))
                            .font(.system(size: 21, weight: .medium))
                            .foregroundColor(.white.opacity(0.76))
                    }
                }
            }

            Text(title)
                .font(.system(size: 38, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)
        }
    }

    // MARK: - Bottom controls

    private var bottomControls: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .bottom, spacing: 24) {
                playbackTitle
                Spacer(minLength: 24)
                transportRow
            }
            if isLive {
                PlayerLiveTimelineBar(
                    clock: liveClock,
                    programmes: liveProgrammes,
                    startedAt: liveStartedAt ?? fallbackLiveStartedAt,
                    isActive: showControls
                )
            } else {
                timelineBar
            }
        }
        .padding(.horizontal, 60)
        .padding(.bottom, 54)
        .animation(.playerControls, value: isSeekingOrScrubbing)
    }

    private var transportRow: some View {
        HStack(spacing: 18) {
            if isLive, pipController != nil {
                glassIconButton(
                    size: 70,
                    iconSize: 28,
                    focusKey: .pip,
                    isFocused: focusedControl == .pip,
                    action: togglePictureInPicture
                ) {
                    Image(systemName: "pip.enter")
                }
                .accessibilityLabel(L10n.string("player_pip", fallback: "Picture in Picture"))
            }

            TrailerSubtitleMenuButton(
                noneOption: subtitleNoneOption,
                options: subtitleOptions,
                isFocused: focusedControl == .subtitles,
                onSelect: { opt in
                    selectSubtitleOption(opt)
                }
            )
            .equatable()
            .focused($focusedControl, equals: .subtitles)
            .disabled(!isTransportButtonFocusable(.subtitles))
            .onExitCommand(perform: handleControlsExit)
            .onMoveCommand { direction in
                handleMove(direction, from: .subtitles)
            }

            TrailerAudioMenuButton(
                options: audioOptions,
                isFocused: focusedControl == .audio,
                onSelect: { opt in
                    selectAudioOption(opt)
                }
            )
            .equatable()
            .focused($focusedControl, equals: .audio)
            .disabled(!isTransportButtonFocusable(.audio))
            .onExitCommand(perform: handleControlsExit)
            .onMoveCommand { direction in
                handleMove(direction, from: .audio)
            }
        }
        .onExitCommand(perform: handleControlsExit)
    }

    private func glassIconButton<Icon: View>(
        size: CGFloat,
        iconSize: CGFloat,
        focusKey: TvDetailsTrailerControlFocus,
        isFocused: Bool,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button {
            focusedControl = focusKey
            scheduleControlsHide(after: 10.0)
            action()
        } label: {
            icon()
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundColor(isFocused ? .black : .white)
                .frame(width: size, height: size)
                .modifier(PlayerGlassCircleButtonBackground(filled: isFocused))
                .frame(width: size, height: size)
                .clipShape(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedControl, equals: focusKey)
        .disabled(!isTransportButtonFocusable(focusKey))
        .nuvioFocusEffectDisabledIfAvailable()
        .onExitCommand(perform: handleControlsExit)
        .onMoveCommand { direction in
            handleMove(direction, from: focusKey)
        }
        .scaleEffect(isFocused ? 1.06 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isFocused)
    }

    // MARK: - Timeline bar

    private var timelineBar: some View {
        VStack(spacing: 10) {
            GeometryReader { geo in
                let w = geo.size.width
                let targetX = min(max(w * progress, 0), w)
                let trackHeight: CGFloat = 10
                let h: CGFloat = (isTimelineFocused || isSeekingOrScrubbing) ? trackHeight + 2 : trackHeight
                let needleHeight: CGFloat = 22
                let originalProgress = CGFloat(min(max(currentTime / max(duration, 0.001), 0), 1))
                let originalX = min(max(w * originalProgress, 0), w)
                let bottomOfTrack = geo.size.height / 2 + h / 2

                ZStack(alignment: .leading) {
                    PlayerProgressTrack(
                        played: Double(progress),
                        buffered: duration > 0 ? (buffered / duration) : 0,
                        height: trackHeight,
                        showThumb: false,
                        emphasized: isTimelineFocused || isSeekingOrScrubbing,
                        glassTrack: true
                    )

                    if isSeekingOrScrubbing {
                        // Ghost tick: original paused playback position flush within track
                        if abs(targetX - originalX) > 3 {
                            Rectangle()
                                .fill(Color.white)
                                .frame(width: 2, height: h)
                                .position(x: originalX, y: geo.size.height / 2)
                        }

                        // Active scrub needle
                        Rectangle()
                            .fill(Color.white)
                            .frame(width: 2, height: needleHeight)
                            .position(x: targetX, y: bottomOfTrack - needleHeight / 2)
                    }
                }
            }
            .frame(height: 16)

            if isSeekingOrScrubbing {
                GeometryReader { geo in
                    let w = geo.size.width
                    let targetX = min(max(w * progress, 60), w - 60)
                    HStack(spacing: 8) {
                        Text(PlayerTime.formatted(time: targetPosition))
                            .font(.system(size: 22, weight: .bold).monospacedDigit())
                            .foregroundColor(.white)

                        let isForward = pendingSeekDelta >= 0
                        Image(systemName: isForward ? "goforward.10" : "gobackward.10")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .position(x: targetX, y: 14)
                }
                .frame(height: 28)
            } else {
                GeometryReader { geo in
                    let elapsed = PlayerTime.formatted(time: targetPosition)
                    let remaining = "-" + PlayerTime.formatted(time: max(0, duration - targetPosition))
                    let elapsedHalfWidth = CGFloat(elapsed.count) * 6.5
                    let remainingWidth = CGFloat(remaining.count) * 13
                    let elapsedX = min(
                        max(geo.size.width * progress, elapsedHalfWidth),
                        max(elapsedHalfWidth, geo.size.width - elapsedHalfWidth - remainingWidth - 12)
                    )

                    ZStack {
                        HStack {
                            Spacer(minLength: 0)
                            Text(remaining)
                                .fixedSize()
                        }
                        Text(elapsed)
                            .fixedSize()
                            .position(x: elapsedX, y: 14)
                    }
                    .frame(width: geo.size.width, height: 28)
                }
                .frame(height: 28)
                .font(.system(size: 22, weight: .bold).monospacedDigit())
                .foregroundColor(.white.opacity(isTimelineFocused ? 0.82 : 0.54))
            }
        }
        .focusable(showControls)
        .focused($focusedControl, equals: .timeline)
        .nuvioFocusEffectDisabledIfAvailable()
        .onExitCommand(perform: handleControlsExit)
        .onTapGesture {
            if pendingSeekDelta != 0 {
                commitPendingSeek()
            } else {
                togglePlayPause()
            }
        }
        .onMoveCommand { direction in
            handleMove(direction, from: .timeline)
        }
        .animation(.easeOut(duration: 0.14), value: focusedControl)
        .animation(.easeOut(duration: 0.12), value: pendingSeekDelta)
    }

    // MARK: - Actions & Focus Navigation

    private func handleMove(_ direction: MoveCommandDirection, from origin: TvDetailsTrailerControlFocus) {
        scheduleControlsHide(after: origin == .timeline ? 5.0 : 10.0)
        switch direction {
        case .up:
            if !isLive && origin == .timeline {
                focusedControl = transportFocusOrder.first ?? .subtitles
            }
        case .down:
            if isLive {
                if isSceneEnabled {
                    openLiveInfoPanel()
                }
            } else if origin != .timeline {
                focusedControl = .timeline
            }
        case .left:
            if origin == .timeline {
                handleSeekStep(delta: -10)
            } else if let index = transportFocusOrder.firstIndex(of: origin), index > 0 {
                focusedControl = transportFocusOrder[index - 1]
            }
        case .right:
            if origin == .timeline {
                handleSeekStep(delta: 10)
            } else if let index = transportFocusOrder.firstIndex(of: origin), index < transportFocusOrder.count - 1 {
                focusedControl = transportFocusOrder[index + 1]
            }
        default:
            break
        }
    }

    private func handleSeekStep(delta: Double) {
        scheduleControlsHide(after: 5.0)
        let current = player.currentTime().seconds
        guard !current.isNaN, !current.isInfinite else { return }
        let baseTime = current + pendingSeekDelta
        let newTarget = min(max(baseTime + delta, 0), max(duration, 0))
        pendingSeekDelta = newTarget - current

        seekDebounceTask?.cancel()
        seekDebounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            if !Task.isCancelled {
                commitPendingSeek()
            }
        }
    }

    private func commitPendingSeek() {
        seekDebounceTask?.cancel()
        seekDebounceTask = nil
        guard pendingSeekDelta != 0 else { return }
        let current = player.currentTime().seconds
        guard !current.isNaN, !current.isInfinite else { return }
        let target = min(max(current + pendingSeekDelta, 0), max(duration, 0))
        pendingSeekDelta = 0
        currentTime = target
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private func togglePlayPause() {
        if !isLive {
            commitPendingSeek()
        }
        if isPlaybackActive {
            player.pause()
            isPlaying = false
            withAnimation(.easeInOut(duration: 0.2)) {
                showControls = true
            }
            if isLive {
                focusedControl = primaryControlFocus
            }
            controlsHideTask?.cancel()
        } else {
            player.play()
            isPlaying = true
            withAnimation(.easeInOut(duration: 0.2)) {
                showControls = true
            }
            if isLive {
                focusedControl = primaryControlFocus
            }
            scheduleControlsHide(after: focusedControl == .timeline ? 5.0 : 10.0)
        }
    }

    private func revealControls() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls = true
        }
        focusedControl = primaryControlFocus
        scheduleControlsHide(after: isLive ? 10.0 : 5.0)
    }

    private func togglePictureInPicture() {
        scheduleControlsHide(after: 10.0)
        guard let pipController else { return }
        if pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        } else {
            pipController.startPictureInPicture()
        }
    }

    private func loadMediaSelectionGroups() {
        guard let item = player.currentItem, mediaSelectionLoadTask == nil else { return }
        let asset = item.asset
        mediaSelectionLoadTask = Task { @MainActor in
            defer { mediaSelectionLoadTask = nil }
            let audible = try? await asset.loadMediaSelectionGroup(for: .audible)
            let legible = try? await asset.loadMediaSelectionGroup(for: .legible)
            guard !Task.isCancelled, player.currentItem === item else { return }
            self.audibleGroup = audible
            self.legibleGroup = legible
            if isLive, showControls,
               let currentControl = focusedControl,
               !transportFocusOrder.contains(currentControl) {
                focusedControl = primaryControlFocus
            }
        }
    }

    private var audioOptions: [TrailerMediaOption] {
        guard let group = audibleGroup, let item = player.currentItem else {
            return []
        }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        return group.options.map { opt in
            let name = opt.displayName.isEmpty ? (opt.locale?.localizedString(forIdentifier: opt.locale?.identifier ?? "") ?? "Audio") : opt.displayName
            let id = opt.displayName + (opt.locale?.identifier ?? "")
            let isSel = (selectedAudioId != nil) ? (selectedAudioId == id) : ((selected == opt) || (selected == nil && opt == group.defaultOption))
            return TrailerMediaOption(
                id: id,
                title: name,
                isSelected: isSel,
                option: opt
            )
        }
    }

    private var subtitleNoneOption: TrailerMediaOption {
        guard let group = legibleGroup, let item = player.currentItem else {
            let isSel = selectedSubtitleId == nil || selectedSubtitleId == "off"
            return TrailerMediaOption(id: "off", title: L10n.string("action_none", fallback: "None"), isSelected: isSel, option: nil)
        }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        let isSel = (selectedSubtitleId != nil) ? (selectedSubtitleId == "off") : (selected == nil)
        return TrailerMediaOption(id: "off", title: L10n.string("action_none", fallback: "None"), isSelected: isSel, option: nil)
    }

    private var subtitleOptions: [TrailerMediaOption] {
        streamSubtitleOptions + captionOptions
    }

    private var captionOptions: [TrailerMediaOption] {
        captions.map { caption in
            let id = Self.captionOptionID(caption.url)
            let title = [SubtitleLanguageDisplay.name(for: caption.language), caption.label, caption.source]
                .compactMap { $0 }
                .joined(separator: " · ")
            return TrailerMediaOption(
                id: id,
                title: title,
                isSelected: selectedSubtitleId == id,
                option: nil,
                captionURL: caption.url
            )
        }
    }

    private static func captionOptionID(_ url: String) -> String { "yt:" + url }

    private var streamSubtitleOptions: [TrailerMediaOption] {
        guard let group = legibleGroup, let item = player.currentItem else {
            return []
        }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        return group.options.map { opt in
            let name = opt.displayName.isEmpty ? (opt.locale?.localizedString(forIdentifier: opt.locale?.identifier ?? "") ?? "Subtitles") : opt.displayName
            let id = opt.displayName + (opt.locale?.identifier ?? "")
            let isSel = (selectedSubtitleId != nil) ? (selectedSubtitleId == id) : (selected == opt)
            return TrailerMediaOption(
                id: id,
                title: name,
                isSelected: isSel,
                option: opt
            )
        }
    }

    private func selectAudioOption(_ option: TrailerMediaOption) {
        guard let item = player.currentItem,
              let group = audibleGroup,
              let opt = option.option else { return }
        item.select(opt, in: group)
        selectedAudioId = option.id
        controlsAutoHideSuspended = false
        scheduleControlsHide(after: 10.0)
    }

    private func selectSubtitleOption(_ option: TrailerMediaOption) {
        let item = player.currentItem
        if let captionURL = option.captionURL {
            if let item, let group = legibleGroup {
                item.select(nil, in: group)
            }
            selectedSubtitleId = option.id
            loadCaption(captionURL)
        } else {
            clearCaption()
            if let opt = option.option {
                guard let item, let group = legibleGroup else { return }
                item.select(opt, in: group)
                selectedSubtitleId = option.id
            } else {
                if let item, let group = legibleGroup {
                    item.select(nil, in: group)
                }
                selectedSubtitleId = "off"
            }
        }
        controlsAutoHideSuspended = false
        scheduleControlsHide(after: 10.0)
    }

    /// Fetches the YouTube track and draws it; back to None when it can't be read.
    private func loadCaption(_ urlString: String) {
        clearCaption()
        guard let url = URL(string: urlString) else { return }
        let id = Self.captionOptionID(urlString)
        captionLoadTask = Task { @MainActor in
            let cues = await TrailerCaptions.load(from: url)
            guard !Task.isCancelled, selectedSubtitleId == id else { return }
            captionLoadTask = nil
            if cues.isEmpty {
                selectedSubtitleId = "off"
            } else {
                captionCues = cues
            }
        }
    }

    private func clearCaption() {
        captionLoadTask?.cancel()
        captionLoadTask = nil
        captionCues = []
    }

    private func handleControlsExit() {
        if !isLive && pendingSeekDelta != 0 {
            cancelPendingSeek()
            scheduleControlsHide(after: 5.0)
        } else {
            hideControls()
        }
    }

    private func cancelPendingSeek() {
        seekDebounceTask?.cancel()
        seekDebounceTask = nil
        pendingSeekDelta = 0
    }

    private func hideControls() {
        controlsHideTask?.cancel()
        controlsHideTask = nil
        controlsAutoHideSuspended = false
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls = false
        }
    }

    private func scheduleControlsHide(after seconds: Double = 5.0) {
        controlsHideTask?.cancel()
        guard !controlsAutoHideSuspended else { return }
        controlsHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, !controlsAutoHideSuspended, pendingSeekDelta == 0 else { return }
            let playing = isPlaybackActive
            if playing {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showControls = false
                }
            }
        }
    }

    private func setupTimeObserver() {
        let interval = CMTime(value: 1, timescale: 4)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak player] time in
            guard let player else { return }
            if isLive {
                if let item = player.currentItem,
                   let seekable = item.seekableTimeRanges.last?.timeRangeValue {
                    let start = seekable.start.seconds
                    let dur = seekable.duration.seconds
                    let cur = time.seconds
                    if start.isFinite, dur.isFinite, dur > 0, cur.isFinite {
                        let pos = min(max(cur - start, 0), dur)
                        let loadedEnd = item.loadedTimeRanges.last?.timeRangeValue.end.seconds ?? cur
                        let buf = loadedEnd.isFinite ? min(max(loadedEnd - start, pos), dur) : pos
                        MainActor.assumeIsolated {
                            if liveClock.livePosition != pos { liveClock.livePosition = pos }
                            if liveClock.liveDuration != dur { liveClock.liveDuration = dur }
                            if liveClock.liveBuffered != buf { liveClock.liveBuffered = buf }
                        }
                    }
                }
            } else {
                let sec = time.seconds
                if !sec.isNaN && !sec.isInfinite {
                    currentTime = sec
                    if sec > 0.05 {
                        if !isSurfaceReady {
                            withAnimation(.easeOut(duration: 0.2)) {
                                isSurfaceReady = true
                            }
                        }
                        onTrailerReady()
                    }
                }
                if let itemDuration = player.currentItem?.duration.seconds,
                   !itemDuration.isNaN && !itemDuration.isInfinite && itemDuration > 0 {
                    duration = itemDuration
                }
                if let timeRange = player.currentItem?.loadedTimeRanges.first?.timeRangeValue {
                    let buf = timeRange.start.seconds + timeRange.duration.seconds
                    if !buf.isNaN && !buf.isInfinite && buf >= 0 {
                        buffered = buf
                    }
                }
            }
            let playing = player.timeControlStatus == .playing
                || (isLive && player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
                || player.rate > 0
            if isPlaying != playing {
                isPlaying = playing
            }
            if playing && !isSurfaceReady {
                withAnimation(.easeOut(duration: 0.2)) {
                    isSurfaceReady = true
                }
                onTrailerReady()
            }
            if !isLive && (audibleGroup == nil || legibleGroup == nil) {
                loadMediaSelectionGroups()
            }
        }
    }

    private func openLiveInfoPanel() {
        guard isLive, isSceneEnabled else { return }
        controlsHideTask?.cancel()
        controlsHideTask = nil
        controlsAutoHideSuspended = true
        let initialInfo = immediateAVPlayerPlaybackInfo()
        liveSceneViewModel.setMetadata(
            title: title,
            year: nil,
            overview: nil,
            runtime: nil,
            nextEpisode: nil,
            playbackInfo: initialInfo,
            hasChapters: false,
            hasAutoSync: false,
            includeSceneTab: false
        )
        liveSceneViewModel.open()
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls = false
            showLiveInfoPanel = true
        }
        refreshLiveAVPlayerPlaybackInfo(base: initialInfo)
    }

    private func closeLiveInfoPanel() {
        liveTelemetryTask?.cancel()
        liveTelemetryTask = nil
        withAnimation(.easeInOut(duration: 0.2)) {
            showLiveInfoPanel = false
            controlsAutoHideSuspended = false
        }
        liveSceneViewModel.close()
        DispatchQueue.main.async {
            guard !showControls && !showLiveInfoPanel else { return }
            focusedControl = .wake
        }
    }

    private func immediateAVPlayerPlaybackInfo() -> ScenePlaybackInfo {
        let item = player.currentItem
        let accessEvent = item?.accessLog()?.events.last

        let resolution: String
        if let size = item?.presentationSize, size.width > 0, size.height > 0 {
            resolution = "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
        } else {
            resolution = "—"
        }

        let bitrateBps: Double = {
            if let indicated = accessEvent?.indicatedBitrate, indicated > 0 { return indicated }
            if let observed = accessEvent?.observedBitrate, observed > 0 { return observed }
            return 0
        }()
        let videoBitrate = bitrateBps > 0 ? Self.formatBitrate(bitrateBps) : "—"

        let container: String = {
            let ext = ((item?.asset as? AVURLAsset)?.url.pathExtension ?? "").lowercased()
            switch ext {
            case "m3u8", "m3u": return "HLS"
            case "ts", "m2ts": return "MPEG-TS"
            case "mp4", "m4v": return "MP4"
            default:
                return accessEvent != nil ? "HLS" : "Live Stream"
            }
        }()

        let audioLanguage: String = {
            if let group = audibleGroup,
               let selected = item?.currentMediaSelection.selectedMediaOption(in: group) ?? group.defaultOption {
                if !selected.displayName.isEmpty { return selected.displayName }
                if let id = selected.locale?.identifier,
                   let localized = selected.locale?.localizedString(forIdentifier: id), !localized.isEmpty {
                    return localized
                }
            }
            return "—"
        }()

        return ScenePlaybackInfo(
            engine: "AVPlayer",
            version: "tvOS \(UIDevice.current.systemVersion)",
            videoCodec: "—",
            resolution: resolution,
            frameRate: "—",
            dynamicRange: "SDR",
            videoBitrate: videoBitrate,
            container: container,
            videoDecoder: "VideoToolbox (Hardware)",
            audioCodec: "—",
            audioChannels: "—",
            audioLanguage: audioLanguage,
            audioBitrate: "—",
            audioSpatialFormat: "Standard",
            audioDecoder: "AVFoundation (Native)"
        )
    }

    private func refreshLiveAVPlayerPlaybackInfo(base: ScenePlaybackInfo) {
        liveTelemetryTask?.cancel()
        guard let item = player.currentItem else { return }
        let asset = item.asset
        liveTelemetryTask = Task { @MainActor in
            var info = base
            if let videoTracks = try? await asset.loadTracks(withMediaType: .video),
               let track = videoTracks.first {
                if let size = try? await track.load(.naturalSize),
                   size.width > 0, size.height > 0, info.resolution == "—" {
                    info.resolution = "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
                }
                if let fps = try? await track.load(.nominalFrameRate), fps.isFinite, fps > 0 {
                    let rounded = fps.rounded()
                    info.frameRate = abs(fps - rounded) < 0.05
                        ? "\(Int(rounded)) fps"
                        : String(format: "%.2f fps", fps)
                }
                if info.videoBitrate == "—",
                   let rate = try? await track.load(.estimatedDataRate), rate.isFinite, rate > 0 {
                    info.videoBitrate = Self.formatBitrate(Double(rate))
                }
                if let descs = try? await track.load(.formatDescriptions),
                   let desc = descs.first {
                    let subtype = CMFormatDescriptionGetMediaSubType(desc)
                    if let codec = Self.videoCodecName(for: subtype) {
                        info.videoCodec = codec
                    }
                    if let dynamicRange = Self.dynamicRangeName(for: desc) {
                        info.dynamicRange = dynamicRange
                    }
                }
            }

            if let audioTracks = try? await asset.loadTracks(withMediaType: .audio),
               let track = audioTracks.first {
                if let rate = try? await track.load(.estimatedDataRate), rate.isFinite, rate > 0 {
                    info.audioBitrate = Self.formatBitrate(Double(rate))
                }
                if info.audioLanguage == "—",
                   let lang = try? await track.load(.languageCode), !lang.isEmpty {
                    info.audioLanguage = Locale.current.localizedString(forLanguageCode: lang)?.capitalized ?? lang.uppercased()
                }
                if let descs = try? await track.load(.formatDescriptions),
                   let desc = descs.first {
                    let subtype = CMFormatDescriptionGetMediaSubType(desc)
                    if let codec = Self.audioCodecName(for: subtype) {
                        info.audioCodec = codec
                    }
                    if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                        info.audioChannels = Self.channelLayoutLabel(for: Int(asbd.mChannelsPerFrame))
                    }
                }
            }

            guard !Task.isCancelled, showLiveInfoPanel else { return }
            liveSceneViewModel.updatePlaybackInfo(info)
        }
    }

    private static func formatBitrate(_ bps: Double) -> String {
        if bps >= 1_000_000 {
            return String(format: "%.1f Mbps", bps / 1_000_000)
        }
        return "\(Int((bps / 1_000).rounded())) kbps"
    }

    private static func videoCodecName(for subtype: FourCharCode) -> String? {
        switch subtype {
        case kCMVideoCodecType_HEVC, kCMVideoCodecType_HEVCWithAlpha, 0x68657631, 0x68766331:
            return "HEVC"
        case kCMVideoCodecType_H264, 0x61766331, 0x61766333:
            return "H.264"
        case 0x61763031:
            return "AV1"
        case 0x76703039:
            return "VP9"
        case kCMVideoCodecType_MPEG2Video:
            return "MPEG-2"
        default:
            let chars = [
                Character(UnicodeScalar((subtype >> 24) & 0xff)!),
                Character(UnicodeScalar((subtype >> 16) & 0xff)!),
                Character(UnicodeScalar((subtype >> 8) & 0xff)!),
                Character(UnicodeScalar(subtype & 0xff)!)
            ]
            let raw = String(chars).trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? nil : raw.uppercased()
        }
    }

    private static func dynamicRangeName(for desc: CMFormatDescription) -> String? {
        guard let ext = CMFormatDescriptionGetExtensions(desc) as? [CFString: Any] else { return nil }
        if let transfer = ext[kCMFormatDescriptionExtension_TransferFunction] as? String {
            if transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) {
                return "HDR10"
            }
            if transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) {
                return "HLG"
            }
        }
        return "SDR"
    }

    private static func audioCodecName(for subtype: FourCharCode) -> String? {
        switch subtype {
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2:
            return "AAC"
        case kAudioFormatAC3:
            return "AC-3"
        case kAudioFormatEnhancedAC3:
            return "E-AC-3"
        case kAudioFormatOpus:
            return "Opus"
        case kAudioFormatFLAC:
            return "FLAC"
        case kAudioFormatMPEGLayer3:
            return "MP3"
        default:
            return nil
        }
    }

    private static func channelLayoutLabel(for channels: Int) -> String {
        switch channels {
        case 1: return "1.0 Mono"
        case 2: return "2.0 Stereo"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return channels > 0 ? "\(channels) ch" : "—"
        }
    }

    private func teardownTimeObserver() {
        controlsHideTask?.cancel()
        controlsHideTask = nil
        seekDebounceTask?.cancel()
        seekDebounceTask = nil
        mediaSelectionLoadTask?.cancel()
        mediaSelectionLoadTask = nil
        liveTelemetryTask?.cancel()
        liveTelemetryTask = nil
        if let timeObserverToken {
            player.removeTimeObserver(timeObserverToken)
            self.timeObserverToken = nil
        }
    }
}

@MainActor
private final class LiveOverlayNoopSceneFrameProvider: SceneFrameProviding {
    var isSupported: Bool { false }
    var capabilityMessage: String? { nil }
    func captureCurrentFrame(maxWidth: Int, context: SceneContext) async -> SceneFrame? { nil }
}

actor PersonProfileImageCache {
    static let shared = PersonProfileImageCache()
    private static let tracker = NSCacheMemoryTracker(maxCost: 20 * 1024 * 1024)

    static func telemetryMetrics() -> (count: Int, totalBytes: Int, maxCost: Int) {
        tracker.metrics()
    }

    private let cache = NSCache<NSURL, UIImage>()

    init() {
        cache.countLimit = 60
        cache.totalCostLimit = Self.tracker.maxCost
        cache.delegate = Self.tracker
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task {
                await PersonProfileImageCache.shared.purge()
            }
        }
        #endif
    }

    func purge() {
        cache.removeAllObjects()
        Self.tracker.reset()
    }

    func image(for url: NSURL) -> UIImage? {
        cache.object(forKey: url)
    }

    func insert(_ image: UIImage, for url: NSURL) {
        let cost = image.decodedByteCost
        cache.setObject(image, forKey: url, cost: cost)
        Self.tracker.recordInsertion(cost: cost)
    }
}

private struct TvDetailsPersonCard: View {
    let person: TmdbPersonMetadata
    var externalFocus: FocusState<String?>.Binding? = nil
    let onSelect: () -> Void
    let onFocus: () -> Void
    var onBack: (() -> Void)? = nil

    /// The card's width, also kept by the cast row for a card not built yet.
    static let width: CGFloat = 220

    /// Its own focus, as the company card's: bound only to Details' shared focus, the card
    /// didn't see its focus change, so it showed no focus and never told Details or the row,
    /// and Details went back to Play after a person's page.
    @FocusState private var isFocused: Bool
    @State private var profileImage: UIImage?
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false
    @Environment(\.cardAppearance) private var cardAppearance

    private var showsFocusedAppearance: Bool {
        isFocused || externalFocus?.wrappedValue == person.id
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 18) {
                Circle()
                    .frame(width: 188, height: 188)
                    .modifier(TvDetailsGlassBackground(filled: showsFocusedAppearance, shape: Circle()))
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(showsFocusedAppearance ? 0.0 : 0.22), lineWidth: 1)
                    )
                    .overlay {
                        if let profileImage {
                            Image(uiImage: profileImage)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 188, height: 188)
                                .clipShape(Circle())
                        } else {
                            Text(initials)
                                .font(.system(size: 44, weight: .medium))
                                .foregroundColor(showsFocusedAppearance ? .black : .white)
                        }
                    }
                    // Settings → Appearance → Card Depth Effect. Cast keeps its existing resting circle border on Subtle.
                    .modifier(
                        CardDepthEffect(
                            style: cardAppearance.cardDepth,
                            surface: .cast,
                            shape: Circle(),
                            isFocused: showsFocusedAppearance,
                            allowsLiquidGlassEdge: false
                        )
                    )
                    // The focus outline of the other cards (More Like This), round: a photo
                    // covers the filled circle, so focus showed only as the card's scale.
                    .overlay {
                        if showsFocusedAppearance {
                            Circle()
                                .stroke(
                                    AppFocusOutline.color,
                                    lineWidth: focusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width
                                )
                        }
                    }
                    .shadow(
                        color: Color.black.opacity(showsFocusedAppearance ? 0.55 : 0),
                        radius: showsFocusedAppearance ? 14 : 0,
                        y: showsFocusedAppearance ? 4 : 0
                    )

                MarqueeText(person.name, size: 24, weight: .medium,
                            color: showsFocusedAppearance ? .white : .white.opacity(0.74), isActive: showsFocusedAppearance, alignment: .center)
                    .frame(width: 210)

                if let role = person.displayRole {
                    Text(role)
                        .font(.system(size: 20, weight: .regular))
                        .foregroundColor(.white.opacity(showsFocusedAppearance ? 0.82 : 0.55))
                        .lineLimit(1)
                        .frame(width: 210)
                }
            }
            .frame(width: Self.width)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: person.id))
        .focusEffectDisabledIfAvailable()
        .scaleEffect(showsFocusedAppearance ? 1.08 : 1)
        .animation(.easeOut(duration: 0.14), value: showsFocusedAppearance)
        .onChange(of: showsFocusedAppearance) { _, focused in
            if focused {
                onFocus()
            }
        }
        .onExitCommand {
            onBack?()
        }
        .task(id: person.profileURL) {
            await loadProfileImage()
        }
    }

    private var initials: String {
        let words = person.name
            .split(separator: " ")
            .prefix(2)
            .compactMap { $0.first }
        let value = String(words).uppercased()
        return value.isEmpty ? "?" : value
    }

    private var profileURL: URL? {
        guard let profileURL = person.profileURL,
              !profileURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return URL(string: profileURL)
    }

    private func loadProfileImage() async {
        guard profileImage == nil, let url = profileURL else { return }
        let cacheKey = url as NSURL
        if let cached = await PersonProfileImageCache.shared.image(for: cacheKey) {
            profileImage = cached
            return
        }

        guard let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              !Task.isCancelled else {
            return
        }

        // Decoded off the main thread: a cast row's photos decoded there held Details up for
        // over a hundred milliseconds while it opened.
        let downsampledImage = await Task.detached(priority: .userInitiated) {
            Self.downsampledProfileImage(from: data, maxPixelSize: 376)
        }.value

        guard let image = downsampledImage, !Task.isCancelled else { return }
        await PersonProfileImageCache.shared.insert(image, for: cacheKey)
        profileImage = image
    }

    nonisolated private static func downsampledProfileImage(from data: Data, maxPixelSize: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
            return UIImage(data: data)
        }
        guard CGImageSourceGetCount(source) > 0, CGImageSourceGetType(source) != nil else {
            return UIImage(data: data)
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - Series episodes

private struct TvEpisodeGuideInput: Equatable {
    let metaID: String
    let videosCount: Int
    let firstVideoID: String?
    let lastVideoID: String?
    let videos: [NuvioVideo]

    init(metaID: String, videos: [NuvioVideo]) {
        self.metaID = metaID
        self.videosCount = videos.count
        self.firstVideoID = videos.first?.id
        self.lastVideoID = videos.last?.id
        self.videos = videos
    }

    static func == (lhs: TvEpisodeGuideInput, rhs: TvEpisodeGuideInput) -> Bool {
        guard lhs.metaID == rhs.metaID else { return false }
        guard lhs.videosCount == rhs.videosCount else { return false }
        guard lhs.firstVideoID == rhs.firstVideoID, lhs.lastVideoID == rhs.lastVideoID else { return false }
        if lhs.videos.withUnsafeBufferPointer({ l in rhs.videos.withUnsafeBufferPointer({ r in l.baseAddress == r.baseAddress }) }) {
            return true
        }
        return lhs.videos == rhs.videos
    }
}

private struct TvEpisodeLookupIdentity: Equatable {
    let metaID: String
    let imdbId: String?
    let tmdbId: Int?
    let canonicalType: String
}

/// Sorted once when the metadata episode list changes. Focus-driven Details
/// updates reuse both the ordered guide and its per-season slices.
private struct TvEpisodeGuide {
    let metaID: String
    let revision: Int
    let episodes: [NuvioVideo]
    let seasons: [Int]
    let episodesBySeason: [Int: [NuvioVideo]]
    let episodeIndexByIDBySeason: [Int: [String: Int]]
    let airedRegularEpisodes: [NuvioVideo]

    init(metaID: String, videos: [NuvioVideo], revision: Int) {
        self.metaID = metaID
        self.revision = revision

        let ordered = TvDetailsPlayTargetBuilder.orderedEpisodes(videos)
        var grouped: [Int: [NuvioVideo]] = [:]
        var orderedSeasons: [Int] = []
        for episode in ordered {
            if grouped[episode.season] == nil {
                orderedSeasons.append(episode.season)
            }
            grouped[episode.season, default: []].append(episode)
        }

        var groupedIndex: [Int: [String: Int]] = [:]
        for (season, seasonEps) in grouped {
            var indices: [String: Int] = [:]
            indices.reserveCapacity(seasonEps.count)
            for (offset, element) in seasonEps.enumerated() {
                indices[element.id] = offset
            }
            groupedIndex[season] = indices
        }

        episodes = ordered
        episodesBySeason = grouped
        episodeIndexByIDBySeason = groupedIndex
        seasons = orderedSeasons
        airedRegularEpisodes = CatalogWatchedPolicy.airedRegularEpisodes(ordered)
    }

    func defaultSeason() -> Int {
        seasons.first(where: { $0 > 0 }) ?? seasons.first ?? 1
    }

    func initialEpisode(
        continueItem: ContinueWatchingItem?,
        watchedKeys: Set<String>
    ) -> NuvioVideo? {
        TvDetailsInitialEpisodeResolver.resolve(
            episodes: episodes,
            continueItem: continueItem,
            watchedKeys: watchedKeys
        )
    }
}

enum TvDetailsInitialEpisodeResolver {
    static func resolve(
        episodes: [NuvioVideo],
        continueItem: ContinueWatchingItem?,
        watchedKeys: Set<String>
    ) -> NuvioVideo? {
        if let numbers = continueItem?.episodeNumbers,
           let progressEpisode = episodes.first(where: {
               $0.season == numbers.season && $0.episode == numbers.episode
           }) {
            return progressEpisode
        }

        guard let latestWatchedIndex = episodes.lastIndex(where: {
            watchedKeys.contains("\($0.season):\($0.episode)")
        }) else {
            return nil
        }

        if latestWatchedIndex + 1 < episodes.count,
           let nextEpisode = episodes[(latestWatchedIndex + 1)...].first(where: {
               !watchedKeys.contains("\($0.season):\($0.episode)")
           }) {
            return nextEpisode
        }
        return episodes[latestWatchedIndex]
    }
}

struct TvDetailsPlayTarget {
    let episode: NuvioVideo?
    let label: String
    let isPlayable: Bool
}

enum TvDetailsPlayTargetBuilder {
    static func orderedEpisodes(_ videos: [NuvioVideo]) -> [NuvioVideo] {
        videos.sorted {
            (seasonSortKey($0.season), $0.episode)
                < (seasonSortKey($1.season), $1.episode)
        }
    }

    static func makePlayTarget(
        episodes: [NuvioVideo],
        continueItem: ContinueWatchingItem?,
        watchedKeys: Set<String>
    ) -> TvDetailsPlayTarget {
        guard !episodes.isEmpty else {
            return TvDetailsPlayTarget(
                episode: nil,
                label: continueItem == nil
                    ? L10n.string("action_play", fallback: "Play")
                    : L10n.string("action_resume", fallback: "Resume"),
                isPlayable: true
            )
        }
        let seriesHasDatedEpisodes = EpisodeReleasePolicy.hasDatedEpisodes(in: episodes)

        if let continueItem,
           let numbers = continueItem.episodeNumbers,
           let target = episodes.first(where: { $0.season == numbers.season && $0.episode == numbers.episode }) {
            if continueItem.isUpNextEntry {
                let effectiveReleased = EpisodeReleasePolicy.firstValidRelease(
                    target.released,
                    continueItem.episodeVideo?.released,
                    continueItem.released
                )
                if !EpisodeReleasePolicy.hasAired(effectiveReleased, seriesHasDatedEpisodes: seriesHasDatedEpisodes) {
                    let label = EpisodeReleasePolicy.airDateText(for: effectiveReleased).map {
                        L10n.format("details_airs_date", fallback: "Airs %@", $0)
                    } ?? L10n.string("details_upcoming", fallback: "Upcoming")
                    return TvDetailsPlayTarget(episode: target, label: label, isPlayable: false)
                }
            }
            let verb = continueItem.isUpNextEntry
                ? L10n.string("details_next", fallback: "Next")
                : L10n.string("action_resume", fallback: "Resume")
            return TvDetailsPlayTarget(
                episode: target,
                label: "\(verb) \(AniListMetaBuilder.episodeCode(target))",
                isPlayable: true
            )
        }

        let watched = watchedKeys
        if !watched.isEmpty {
            let watchedPairs: [(season: Int, episode: Int)] = watched.compactMap { key in
                let parts = key.split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
                return (parts[0], parts[1])
            }
            if let latestWatched = watchedPairs.max(by: { ($0.season, $0.episode) < ($1.season, $1.episode) }),
               let next = episodes.first(where: {
                   $0.season > 0
                       && ($0.season, $0.episode) > (latestWatched.season, latestWatched.episode)
                       && !watched.contains("\($0.season):\($0.episode)")
               }) {
                let nextHasAired = EpisodeReleasePolicy.hasAired(next.released, seriesHasDatedEpisodes: seriesHasDatedEpisodes)
                let verb = nextHasAired
                    ? L10n.string("details_next", fallback: "Next")
                    : L10n.string("details_upcoming", fallback: "Upcoming")
                return TvDetailsPlayTarget(
                    episode: next,
                    label: "\(verb) \(AniListMetaBuilder.episodeCode(next))",
                    isPlayable: nextHasAired
                )
            }
            if let firstUnwatched = episodes.first(where: {
                $0.season > 0 && !watched.contains("\($0.season):\($0.episode)")
            }) {
                return TvDetailsPlayTarget(
                    episode: firstUnwatched,
                    label: "\(L10n.string("details_next", fallback: "Next")) \(AniListMetaBuilder.episodeCode(firstUnwatched))",
                    isPlayable: true
                )
            }
        }

        let first = episodes.first(where: { $0.season > 0 }) ?? episodes.first
        return TvDetailsPlayTarget(
            episode: first,
            label: first.map { "\(L10n.string("action_play", fallback: "Play")) \(AniListMetaBuilder.episodeCode($0))" }
                ?? L10n.string("action_play", fallback: "Play"),
            isPlayable: true
        )
    }

    private static func seasonSortKey(_ season: Int) -> Int {
        season <= 0 ? Int.max : season
    }
}

private struct TvDetailsEpisodeInitialState {
    let selectedSeason: Int
    let seasonEpisodes: [NuvioVideo]
    let seasonEpisodeIndexByID: [String: Int]
    let episodeScrollIndex: Int
    let watchedEpisodeKeys: Set<String>
    let episodeWatchCounts: [String: Int]
    let watchedSummary: WatchedEpisodeSummary?
    let seasonIsWatched: Bool
}

/// Separates Library-scoped episode indicators from the progress owner used to
/// select playback. Details can originate in a provider-filtered Library while
/// Continue Watching and the initial play target remain global.
struct TvDetailsEpisodeWatchedKeys {
    let display: Set<String>
    let playTarget: Set<String>

    init(meta: NuvioMeta, progressSnapshot: WatchedSnapshot, librarySnapshot: WatchedSnapshot?) {
        // Settings → Integrations → AniList: episodes as far as the viewer's AniList progress.
        // AniList progress, and episodes Plex has as watched.
        let aniList = AniListAccount.watchedEpisodeKeys(meta: meta).union(PlexWatched.watchedEpisodeKeys(meta: meta))
        playTarget = progressSnapshot.watchedEpisodeKeys(meta: meta).union(aniList)
        display = (librarySnapshot?.catalogWatchedEpisodeKeys(meta: meta) ?? playTarget).union(aniList)
    }
}

private struct TvDetailsEpisodePresentation {
    let guide: TvEpisodeGuide
    let continueItem: ContinueWatchingItem?
    let playTarget: TvDetailsPlayTarget
    let initialState: TvDetailsEpisodeInitialState
    let revision: TvDetailsEpisodePresentationRevision
}

private struct TvDetailsEpisodePresentationRevision: Equatable {
    let watched: Int
    let selection: Int
}

/// Builds episode-derived state synchronously on the first Details render and
/// refreshes it only when episode metadata or watched/progress state changes.
@MainActor
private final class TvDetailsEpisodeCache: ObservableObject {
    private var input: TvEpisodeGuideInput?
    private var lookupIdentity: TvEpisodeLookupIdentity?
    private var progressRevision: Int?
    private var libraryWatchedContextIdentity: String?
    private var focusEpisode: DetailsEpisodeFocus?
    private var presentation: TvDetailsEpisodePresentation?

    func resolve(
        meta: NuvioMeta,
        progressRevision: Int,
        focusEpisode: DetailsEpisodeFocus? = nil,
        libraryWatchedContext: LibraryWatchedContext? = nil,
        continueItemProvider: () -> ContinueWatchingItem?,
        playTargetBuilder: ([NuvioVideo], ContinueWatchingItem?, Set<String>) -> TvDetailsPlayTarget
    ) -> TvDetailsEpisodePresentation {
        let input = TvEpisodeGuideInput(metaID: meta.id, videos: meta.videos ?? [])
        let lookupIdentity = TvEpisodeLookupIdentity(
            metaID: meta.id,
            imdbId: meta.imdbId,
            tmdbId: meta.tmdbId,
            canonicalType: meta.canonicalType
        )
        let guideChanged = self.input != input
        let lookupIdentityChanged = self.lookupIdentity != lookupIdentity
        let progressChanged = self.progressRevision != progressRevision
        let watchedContextChanged = self.libraryWatchedContextIdentity != libraryWatchedContext?.cacheIdentity
        let focusChanged = self.focusEpisode != focusEpisode

        if guideChanged || lookupIdentityChanged || progressChanged || focusChanged || watchedContextChanged {
            let guideRevision = guideChanged
                ? (presentation.map { $0.guide.revision &+ 1 } ?? 0)
                : presentation!.guide.revision
            let guide = guideChanged
                ? TvEpisodeGuide(metaID: input.metaID, videos: input.videos, revision: guideRevision)
                : presentation!.guide
            let continueItem = continueItemProvider()
            let progressSnapshot = WatchedStore.currentSnapshot()
            let librarySnapshot = libraryWatchedContext.map {
                WatchedStore.librarySnapshot(for: $0.source, profileId: $0.profileId)
            }
            let watchedKeys = TvDetailsEpisodeWatchedKeys(
                meta: meta,
                progressSnapshot: progressSnapshot,
                librarySnapshot: librarySnapshot
            )
            let progressWatchedKeys = watchedKeys.playTarget
            let displayWatchedKeys = watchedKeys.display
            let displaySnapshot = librarySnapshot ?? progressSnapshot
            let episodeWatchCounts = displaySnapshot.catalogEpisodeWatchCounts(meta: meta)
            // A calendar entry asks for a specific episode; otherwise follow
            // progress as before.
            let focusedEpisode = focusEpisode.flatMap { $0.pick(from: guide.episodes) }
            let initialEpisode = focusedEpisode ?? guide.initialEpisode(
                continueItem: continueItem,
                watchedKeys: progressWatchedKeys
            )
            let selectedSeason = initialEpisode?.season ?? guide.defaultSeason()
            let seasonEpisodes = guide.episodesBySeason[selectedSeason] ?? []
            let episodeScrollIndex = initialEpisode.flatMap { target in
                seasonEpisodes.firstIndex(where: { $0.id == target.id })
            } ?? 0
            let seasonEpisodeIndexByID = guide.episodeIndexByIDBySeason[selectedSeason]
                ?? seasonEpisodes.enumerated().reduce(into: [:]) { indices, entry in
                    indices[entry.element.id] = entry.offset
                }
            let seasonIsWatched = !seasonEpisodes.isEmpty && seasonEpisodes.allSatisfy {
                displayWatchedKeys.contains("\($0.season):\($0.episode)")
            }
            let initialState = TvDetailsEpisodeInitialState(
                selectedSeason: selectedSeason,
                seasonEpisodes: seasonEpisodes,
                seasonEpisodeIndexByID: seasonEpisodeIndexByID,
                episodeScrollIndex: episodeScrollIndex,
                watchedEpisodeKeys: displayWatchedKeys,
                episodeWatchCounts: episodeWatchCounts,
                watchedSummary: WatchedEpisodeSummary.make(
                    airedEpisodes: guide.airedRegularEpisodes,
                    watchedEpisodeKeys: displayWatchedKeys
                ),
                seasonIsWatched: seasonIsWatched
            )
            let nextRevision = TvDetailsEpisodePresentationRevision(
                watched: (presentation?.revision.watched ?? -1) &+ 1,
                selection: guideChanged || lookupIdentityChanged || focusChanged
                    ? (presentation?.revision.selection ?? -1) &+ 1
                    : (presentation?.revision.selection ?? 0)
            )
            presentation = TvDetailsEpisodePresentation(
                guide: guide,
                continueItem: continueItem,
                playTarget: playTargetBuilder(guide.episodes, continueItem, progressWatchedKeys),
                initialState: initialState,
                revision: nextRevision
            )
            self.input = input
            self.lookupIdentity = lookupIdentity
            self.progressRevision = progressRevision
            self.focusEpisode = focusEpisode
            self.libraryWatchedContextIdentity = libraryWatchedContext?.cacheIdentity
        }

        return presentation!
    }
}

private struct TvDetailsEpisodes: View {
    let meta: NuvioMeta
    var libraryWatchedContext: LibraryWatchedContext? = nil
    let episodeGuide: TvEpisodeGuide
    let initialState: TvDetailsEpisodeInitialState
    let presentationRevision: TvDetailsEpisodePresentationRevision
    let seriesRating: Double?
    let continueItem: ContinueWatchingItem?
    let isChoosingWatchPartyEpisode: Bool
    let onCancelWatchPartySelection: () -> Void
    let onFocus: () -> Void
    let onSelect: (NuvioVideo) -> Void
    var onPlayManually: ((NuvioVideo) -> Void)? = nil
    let onEpisodeMenuPresented: (Bool) -> Void
    var onBack: (() -> Void)? = nil
    /// While set, only the control with this key can take focus — see the
    /// restore in `TvDetailsContent`.
    let restrictFocusToKey: String?
    let entryLocked: Bool
    let onMoveUpFromSeason: () -> Void
    let onMoveDownFromEpisode: () -> Void
    /// The strip holds its episodes' focus itself (`ownEpisodeFocus`), reports where it is and
    /// puts it where Details asks.
    var episodeFocusRequest: TvEpisodeFocusRequest? = nil
    var onEpisodeFocusChange: ((String?) -> Void)? = nil

    @FocusState private var ownEpisodeFocus: String?
    @Environment(\.layoutDirection) private var layoutDirection
    private var isRTL: Bool { layoutDirection == .rightToLeft }
    /// Where the strip starts on screen (its distance from the screen's left edge), as last
    /// measured. Read from the geometry reader's global frame on every pass, it tied the strip to
    /// the strip's place on screen: each frame of Details scrolling between sections rebuilt the
    /// strip and its cards.
    @State private var stripEdgeInset: CGFloat?
    @State private var selectedSeason: Int
    @State private var seasonEpisodes: [NuvioVideo]
    @State private var seasonEpisodeIndexByID: [String: Int]
    @State private var episodeScrollIndex: Int
    /// The first episode wholly on screen in the system strip, from where it is scrolled; nil
    /// until it has reported, or after another season was picked. Details redraws when it
    /// changes, once a card has gone past, and not for the last one on screen too.
    @State private var systemStripFirstWhole: Int?
    /// The episodes wholly on screen, as the strip last reported, to look at, never redrawn for.
    @State private var systemStripScreenBox = TvEpisodeStripScreenBox()
    /// The episode the system strip still has to be scrolled to (put on screen as Details opens,
    /// or focus put back on it), checked again until it is on screen.
    @State private var systemStripScrollTarget: Int?
    @State private var systemStripScrollGeneration = 0
    /// What the system strip is to scroll to, a new count each time.
    @State private var systemStripScrollRequest = TvEpisodeStripScrollRequest()
    /// The strip's UIKit scroll view, which the strip moves itself.
    @State private var episodeScrollBox = TVScrollViewBox()
    @State private var watchedEpisodeKeys: Set<String>
    @State private var trustedWatchedEpisodeKeys: Set<String> = []
    @State private var episodeWatchCounts: [String: Int]
    @State private var watchedSummary: WatchedEpisodeSummary?
    @State private var seasonIsWatched: Bool
    @State private var userDidSelectSeason = false
    @State private var episodeRatings: [String: [NuvioExternalRating]] = [:]
    @State private var fillerEpisodeIDs: Set<String> = []
    @State private var recapEpisodeIDs: Set<String> = []
    @State private var ratingOrderRevision: UInt64 = 0
    @AppStorage(SettingsKey.smartStreamSelection) private var smartStreamSelection = false
    @AppStorage(SettingsKey.reuseLastLink) private var reuseLastLink = false
    @AppStorage(SettingsKey.revealNextEpisodeSpoilers) private var revealNextEpisodeSpoilers = false
    @AppStorage(SettingsKey.animeFillerTags) private var showFillerTags = true
    @AppStorage(SettingsKey.animeRecapTags) private var showRecapTags = true
    @State private var revealableNextEpisodeKey: String?
    @State private var completedLedgerEpisodeKeysByContentID: [String: Set<String>] = [:]
    @State private var hasCachedCompletedLedgerEvidence = false

    init(
        meta: NuvioMeta,
        libraryWatchedContext: LibraryWatchedContext? = nil,
        episodeGuide: TvEpisodeGuide,
        initialState: TvDetailsEpisodeInitialState,
        presentationRevision: TvDetailsEpisodePresentationRevision,
        seriesRating: Double?,
        continueItem: ContinueWatchingItem?,
        isChoosingWatchPartyEpisode: Bool = false,
        onCancelWatchPartySelection: @escaping () -> Void = {},
        onFocus: @escaping () -> Void,
        onSelect: @escaping (NuvioVideo) -> Void,
        onPlayManually: ((NuvioVideo) -> Void)? = nil,
        onEpisodeMenuPresented: @escaping (Bool) -> Void,
        onBack: (() -> Void)? = nil,
        restrictFocusToKey: String?,
        entryLocked: Bool,
        onMoveUpFromSeason: @escaping () -> Void,
        onMoveDownFromEpisode: @escaping () -> Void,
        episodeFocusRequest: TvEpisodeFocusRequest? = nil,
        onEpisodeFocusChange: ((String?) -> Void)? = nil
    ) {
        self.meta = meta
        self.episodeFocusRequest = episodeFocusRequest
        self.onEpisodeFocusChange = onEpisodeFocusChange
        self.libraryWatchedContext = libraryWatchedContext
        self.episodeGuide = episodeGuide
        self.initialState = initialState
        self.presentationRevision = presentationRevision
        self.seriesRating = seriesRating
        self.continueItem = continueItem
        self.isChoosingWatchPartyEpisode = isChoosingWatchPartyEpisode
        self.onCancelWatchPartySelection = onCancelWatchPartySelection
        self.onFocus = onFocus
        self.onSelect = onSelect
        self.onPlayManually = onPlayManually
        self.onEpisodeMenuPresented = onEpisodeMenuPresented
        self.onBack = onBack
        self.restrictFocusToKey = restrictFocusToKey
        self.entryLocked = entryLocked
        self.onMoveUpFromSeason = onMoveUpFromSeason
        self.onMoveDownFromEpisode = onMoveDownFromEpisode
        _selectedSeason = State(initialValue: initialState.selectedSeason)
        _seasonEpisodes = State(initialValue: initialState.seasonEpisodes)
        _seasonEpisodeIndexByID = State(initialValue: initialState.seasonEpisodeIndexByID)
        var initialScrollIndex = initialState.episodeScrollIndex
        if let restrictFocusToKey, restrictFocusToKey.hasPrefix("episode-card\u{1}") {
            let targetID = String(restrictFocusToKey.dropFirst("episode-card\u{1}".count))
            if let targetIndex = initialState.seasonEpisodeIndexByID[targetID] {
                initialScrollIndex = targetIndex
            }
        }
        _episodeScrollIndex = State(initialValue: initialScrollIndex)
        _watchedEpisodeKeys = State(initialValue: initialState.watchedEpisodeKeys)
        _episodeWatchCounts = State(initialValue: initialState.episodeWatchCounts)
        _watchedSummary = State(initialValue: initialState.watchedSummary)
        _seasonIsWatched = State(initialValue: initialState.seasonIsWatched)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            if isChoosingWatchPartyEpisode {
                watchPartySelectionPrompt
            }
            // Kept as they are while the strip moves (see `detailsSnapshot`): only the strip
            // follows the episode index.
            watchedProgressSummary
                .detailsSnapshot(watchedSummary)
            seasonSelector
                .detailsSnapshot(TvDetailsSeasonSnapshot(
                    seasons: seasons,
                    selectedSeason: selectedSeason,
                    locked: seasonPillsLocked
                ))
            episodeCardStrip
        }
        .focusSection()
        .onAppear {
            refreshWatchedState()
        }
        .onExitCommand {
            if isChoosingWatchPartyEpisode {
                onCancelWatchPartySelection()
            } else {
                onBack?()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: WatchedStore.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshWatchedState()
        }
        .onReceive(NotificationCenter.default.publisher(for: WatchProgressLedger.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshWatchedState(refreshCompletedLedgerEvidence: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: AniListAccount.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshWatchedState()
        }
        .onReceive(NotificationCenter.default.publisher(for: TraktAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshWatchedState()
        }
        .onReceive(NotificationCenter.default.publisher(for: TraktSettingsStore.continueWatchingChangedNotification).receive(on: RunLoop.main)) { _ in
            refreshWatchedState()
        }
        .onReceive(NotificationCenter.default.publisher(for: TraktSettingsStore.libraryChangedNotification).receive(on: RunLoop.main)) { _ in
            refreshWatchedState()
        }
        .onReceive(NotificationCenter.default.publisher(for: AddonRatingsService.ratingOrderChangedNotification).receive(on: RunLoop.main)) { _ in
            ratingOrderRevision &+= 1
        }
        .onChange(of: presentationRevision) { oldRevision, newRevision in
            if oldRevision.selection != newRevision.selection {
                refreshEpisodeGuideState()
            } else {
                refreshWatchedState(
                    using: initialState.watchedEpisodeKeys,
                    episodeWatchCounts: initialState.episodeWatchCounts
                )
            }
        }
        .onChange(of: selectedSeason) { _, newSeason in
            setSeasonEpisodes(episodeGuide.episodesBySeason[newSeason] ?? [])
        }
        .onChange(of: restrictFocusToKey) { _, newKey in
            guard let newKey, newKey.hasPrefix("episode-card\u{1}") else { return }
            let targetID = String(newKey.dropFirst("episode-card\u{1}".count))
            if let targetIndex = seasonEpisodeIndexByID[targetID] {
                episodeScrollIndex = targetIndex
            }
        }
        .onChange(of: revealNextEpisodeSpoilers) { _, _ in
            refreshWatchedState()
        }
        .onChange(of: ownEpisodeFocus) { _, key in
            onEpisodeFocusChange?(key)
        }
        .onChange(of: episodeFocusRequest) { _, request in
            applyEpisodeFocusRequest(request)
        }
        .onAppear {
            if let episodeFocusRequest, episodeFocusRequest.isFresh {
                applyEpisodeFocusRequest(episodeFocusRequest)
            }
        }
    }

    /// What the episode cards bind their focus to: the strip's own.
    private var cardFocus: FocusState<String?>.Binding {
        $ownEpisodeFocus
    }
    private func applyEpisodeFocusRequest(_ request: TvEpisodeFocusRequest?) {
        guard let key = request?.key, ownEpisodeFocus != key else { return }
        ownEpisodeFocus = key
    }

    private var watchPartySelectionPrompt: some View {
        HStack(spacing: 18) {
            Label(
                L10n.string("party_choose_episode_prompt", fallback: "Choose an episode for your Watch Party"),
                systemImage: "person.2.fill"
            )
                .font(.system(size: 23, weight: .semibold))
                .foregroundStyle(.white)
            Spacer()
            Button(L10n.string("action_cancel", fallback: "Cancel"), action: onCancelWatchPartySelection)
                .buttonStyle(PosterCardButtonStyle())
                .focusEffectDisabledIfAvailable()
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 18)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func refreshEpisodeGuideState() {
        let watchedKeys = initialState.watchedEpisodeKeys
        if !userDidSelectSeason || !episodeGuide.seasons.contains(selectedSeason) {
            selectedSeason = initialState.selectedSeason
            setSeasonEpisodes(initialState.seasonEpisodes, watchedKeys: watchedKeys)
            episodeScrollIndex = initialState.episodeScrollIndex
        } else {
            setSeasonEpisodes(
                episodeGuide.episodesBySeason[selectedSeason] ?? [],
                watchedKeys: watchedKeys
            )
        }
        refreshWatchedState(
            using: watchedKeys,
            episodeWatchCounts: initialState.episodeWatchCounts
        )
    }

    private func refreshWatchedState(refreshCompletedLedgerEvidence: Bool = false) {
        let snapshot = libraryWatchedContext.map {
            WatchedStore.librarySnapshot(for: $0.source, profileId: $0.profileId)
        } ?? WatchedStore.currentSnapshot()
        refreshWatchedState(
            using: (libraryWatchedContext == nil
                ? snapshot.watchedEpisodeKeys(meta: meta)
                : snapshot.catalogWatchedEpisodeKeys(meta: meta))
                .union(AniListAccount.watchedEpisodeKeys(meta: meta))
                .union(PlexWatched.watchedEpisodeKeys(meta: meta)),
            episodeWatchCounts: snapshot.catalogEpisodeWatchCounts(meta: meta),
            refreshCompletedLedgerEvidence: refreshCompletedLedgerEvidence,
            snapshot: snapshot
        )
    }

    private func refreshWatchedState(
        using watchedKeys: Set<String>,
        episodeWatchCounts: [String: Int],
        refreshCompletedLedgerEvidence: Bool = false,
        snapshot providedSnapshot: WatchedSnapshot? = nil
    ) {
        var ledgerEvidenceChanged = false
        if refreshCompletedLedgerEvidence || !hasCachedCompletedLedgerEvidence
            || !EpisodeSpoilerPolicy.completedLedgerEvidence(completedLedgerEpisodeKeysByContentID, isFor: meta) {
            let latestEvidence = EpisodeSpoilerPolicy.completedLedgerEpisodeKeysByContentID(for: meta)
            ledgerEvidenceChanged = !hasCachedCompletedLedgerEvidence
                || latestEvidence != completedLedgerEpisodeKeysByContentID
            completedLedgerEpisodeKeysByContentID = latestEvidence
            hasCachedCompletedLedgerEvidence = true
        }
        if refreshCompletedLedgerEvidence && hasCachedCompletedLedgerEvidence && !ledgerEvidenceChanged {
            return
        }

        let snapshot = providedSnapshot ?? libraryWatchedContext.map {
            WatchedStore.librarySnapshot(for: $0.source, profileId: $0.profileId)
        } ?? WatchedStore.currentSnapshot()
        let trustedWatchedKeys = EpisodeSpoilerPolicy.watchedEpisodeKeys(
            for: meta,
            in: episodeGuide.episodes,
            snapshot: snapshot,
            completedLedgerKeysByContentID: completedLedgerEpisodeKeysByContentID
        )
        trustedWatchedEpisodeKeys = trustedWatchedKeys
        watchedEpisodeKeys = watchedKeys
        self.episodeWatchCounts = episodeWatchCounts
        watchedSummary = WatchedEpisodeSummary.make(
            airedEpisodes: episodeGuide.airedRegularEpisodes,
            watchedEpisodeKeys: watchedKeys
        )
        refreshSeasonWatchedState(for: seasonEpisodes, watchedKeys: watchedKeys)
        guard revealNextEpisodeSpoilers else {
            revealableNextEpisodeKey = nil
            return
        }
        revealableNextEpisodeKey = EpisodeSpoilerPolicy.revealableNextEpisodeKey(
            in: episodeGuide.episodes,
            watchedEpisodeKeys: trustedWatchedKeys,
            guideIsOrdered: true
        )
    }

    private func setSeasonEpisodes(_ newEpisodes: [NuvioVideo], watchedKeys: Set<String>? = nil) {
        // Episode guides can be replaced asynchronously while the remote is
        // focused deep into a long season. Keep the same episode when possible,
        // otherwise clamp the scroll index to the new season's bounds.
        episodeScrollIndex = TvDetailsEpisodeIndex.reconciled(
            previousEpisodes: seasonEpisodes,
            updatedEpisodes: newEpisodes,
            index: episodeScrollIndex
        )
        seasonEpisodes = newEpisodes
        let seasonNumber = newEpisodes.first?.season ?? selectedSeason
        seasonEpisodeIndexByID = episodeGuide.episodeIndexByIDBySeason[seasonNumber]
            ?? Self.episodeIndexByID(newEpisodes)
        refreshSeasonWatchedState(for: newEpisodes, watchedKeys: watchedKeys ?? watchedEpisodeKeys)
    }

    private static func episodeIndexByID(_ episodes: [NuvioVideo]) -> [String: Int] {
        episodes.enumerated().reduce(into: [:]) { indices, entry in
            indices[entry.element.id] = entry.offset
        }
    }

    private func refreshSeasonWatchedState(for seasonEpisodes: [NuvioVideo], watchedKeys: Set<String>) {
        seasonIsWatched = !seasonEpisodes.isEmpty && seasonEpisodes.allSatisfy {
            watchedKeys.contains("\($0.season):\($0.episode)")
        }
    }

    @ViewBuilder
    private var watchedProgressSummary: some View {
        if let summary = watchedSummary {
            HStack(spacing: 18) {
                Label {
                    Text(
                        L10n.format(
                            "details_watched_progress",
                            fallback: "Watched %d/%d episodes",
                            summary.watchedCount,
                            summary.totalCount
                        )
                    )
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                }
                .font(.system(size: 24, weight: .semibold))
                .foregroundColor(.white.opacity(0.84))

                ProgressView(value: summary.progress, total: 1)
                    .progressViewStyle(LinearProgressViewStyle(tint: Color(red: 0.10, green: 0.68, blue: 0.34)))
                    .frame(width: 260)
                    .accessibilityLabel(
                        L10n.format(
                            "details_watched_progress",
                            fallback: "Watched %d/%d episodes",
                            summary.watchedCount,
                            summary.totalCount
                        )
                    )
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 14)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.10))
            )
        }
    }

    private func materializedEpisodeIndices(visibleCardCount: Int) -> [Int] {
        guard !seasonEpisodes.isEmpty else { return [] }
        return TvDetailsEpisodeIndex.windowIndices(
            totalEpisodes: seasonEpisodes.count,
            scrollIndex: episodeScrollIndex,
            targetIndex: focusTargetEpisodeIndex,
            visibleCardCount: visibleCardCount
        )
    }

    private var episodeCardStrip: some View {
        GeometryReader { geo in
            // Measured once and then only when it changes (below); until then, read here.
            let frame = geo.frame(in: .global)
            let edgeInset = stripEdgeInset ?? (isRTL ? max(0, UIScreen.main.bounds.width - frame.maxX) : max(0, frame.minX))
            let stripWidth = geo.size.width + edgeInset * 2
            systemEpisodeStrip(edgeInset: edgeInset, stripWidth: stripWidth)
        }
        .frame(height: TvEpisodeCardLayout.stripHeight)
        .onGeometryChange(for: CGFloat.self) { proxy in
            let frame = proxy.frame(in: .global)
            return (isRTL ? max(0, UIScreen.main.bounds.width - frame.maxX) : max(0, frame.minX)).rounded()
        } action: { edgeInset in
            if stripEdgeInset != edgeInset {
                stripEdgeInset = edgeInset
            }
        }
        .task(id: "\(selectedSeason)-\((materializedEpisodeIndices(visibleCardCount: 6).first ?? 0) / 6)-\(showFillerTags)-\(showRecapTags)-\(AddonRatingsService.episodeVideosSignature(meta.videos))") {
            // Debounce to keep rapid D-pad navigation butter-smooth without spamming network/state passes
            do {
                try await Task.sleep(nanoseconds: 180_000_000)
            } catch {
                return
            }
            let visibleCount = max(1, Int(ceil(1920 / TvEpisodeCardLayout.step)) + 1)
            let indices = materializedEpisodeIndices(visibleCardCount: visibleCount)
            let episodes = indices.compactMap { seasonEpisodes.indices.contains($0) ? seasonEpisodes[$0] : nil }
            guard !episodes.isEmpty else { return }
            if let tmdbId = meta.tmdbId {
                await SeriesGraphRatingsService.shared.registerTmdbId(tmdbId, forImdbId: meta.id)
                if let imdb = meta.imdbId {
                    await SeriesGraphRatingsService.shared.registerTmdbId(tmdbId, forImdbId: imdb)
                }
            }
            let ids = episodes.map { meta.canonicalEpisodeStreamId(for: $0) }
            let results = await AddonRatingsService.fetchRatingsForEpisodes(episodeIds: ids, seriesVideos: meta.videos)
            if !results.isEmpty {
                var hasNew = false
                for (id, ratings) in results {
                    if episodeRatings[id] != ratings {
                        hasNew = true
                        break
                    }
                }
                if hasNew {
                    episodeRatings.merge(results) { _, new in new }
                }
            }
            if meta.isAnime && (showFillerTags || showRecapTags) {
                let flags = await MALEpisodeRatings.episodeFlags(forEpisodeIDs: ids, ignoreSettings: true)
                if showFillerTags && !flags.filler.isEmpty && !flags.filler.isSubset(of: fillerEpisodeIDs) {
                    fillerEpisodeIDs.formUnion(flags.filler)
                }
                if showRecapTags && !flags.recap.isEmpty && !flags.recap.isSubset(of: recapEpisodeIDs) {
                    recapEpisodeIDs.formUnion(flags.recap)
                }
            }
        }
    }

    /// The strip as a scroll view, as Home's rows. Each move puts the focused episode at the
    /// column's start, as Nuvio's strip did, with a Core Animation move: it goes on outside the
    /// main thread, so a move that costs some work no longer holds the scroll up as the strip's
    /// own animation (an offset of its cards) did. tvOS's scroll for focus is off.
    ///
    /// Not lazy: the cards near the screen, near the remembered episode and near where focus
    /// is being put back are built, and the rest of the strip is empty space of the same width.
    /// Every episode has its place, so the strip can always be scrolled to the one focus goes
    /// back to (a lazy strip could not reach one it hadn't built yet, and focus put back on a
    /// later episode found no card and went back to Play).
    private func systemEpisodeStrip(edgeInset: CGFloat, stripWidth: CGFloat) -> some View {
        let visibleCardCount = max(1, Int(ceil(stripWidth / TvEpisodeCardLayout.step)) + 1)
        let indices = systemEpisodeIndices(visibleCardCount: visibleCardCount)
        let first = indices.first ?? 0
        let after = max(0, seasonEpisodes.count - 1 - (indices.last ?? -1))
        let restoreIndex = restoreEpisodeIndex
        return TvSystemEpisodeStripScroller(
            edgeInset: edgeInset,
            viewportWidth: min(stripWidth, 1920),
            season: seasonEpisodes.first?.id ?? "",
            request: systemStripScrollRequest,
            onScreenChange: { screen in
                // A report from the season shown before is no longer where this one is.
                guard screen.season == (seasonEpisodes.first?.id ?? "") else { return }
                systemStripScreenBox.cards = screen.cards
                if systemStripFirstWhole != screen.cards.lowerBound {
                    systemStripFirstWhole = screen.cards.lowerBound
                }
            }
        ) {
            HStack(alignment: .bottom, spacing: TvEpisodeCardLayout.spacing) {
                ForEach(indices.map { seasonEpisodes[$0] }) { video in
                    episodeCard(video)
                }
            }
            .padding(.leading, edgeInset + CGFloat(first) * TvEpisodeCardLayout.step)
            // Room after the last episode, so it too comes to the column's start.
            .padding(.trailing, stripWidth + CGFloat(after) * TvEpisodeCardLayout.step)
            .padding(.vertical, TvEpisodeCardLayout.verticalPadding)
            .background {
                TVScrollViewFinder(box: episodeScrollBox)
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
            }
        }
        .scrollDisabled(true)
        .frame(width: stripWidth, height: TvEpisodeCardLayout.stripHeight, alignment: .leading)
        .offset(x: -edgeInset)
        .onChange(of: episodeScrollIndex) { _, index in
            // Episode i starts `i * step` in.
            guard let scrollView = episodeScrollBox.scrollView else { return }
            let distance = CGFloat(index) * TvEpisodeCardLayout.step
            episodeScrollBox.pinRTLLeadingDistance(isRTL ? distance : nil)
            TVScrollMove.move(
                scrollView,
                to: CGPoint(
                    x: TVScrollMove.horizontalOffsetX(forLeadingDistance: distance, in: scrollView, isRTL: isRTL),
                    y: scrollView.contentOffset.y
                ),
                animated: true
            )
        }
        .onAppear {
            // Where the strip was left, or the card focus goes back to.
            keepScrolling(to: restoreIndex ?? episodeScrollIndex)
        }
        .onChange(of: restoreIndex) { _, index in
            // Already on screen (focus is put back on the card it left), scrolling to it would
            // jolt the strip as Details closes.
            guard let index, !isOnSystemStripScreen(index) else { return }
            keepScrolling(to: index)
        }
        .task(id: systemStripScrollGeneration) {
            // Opened with everything built at once (Continue Watching, the calendar), the strip
            // was scrolled before it was laid out, and stayed at its start: the episode focus
            // was to go to was off screen. Checked again until that episode is on screen; until
            // it is, the strip's lock goes to a card that is.
            for delay: UInt64 in [80, 180, 350, 600] {
                try? await Task.sleep(nanoseconds: delay * 1_000_000)
                guard !Task.isCancelled, let target = systemStripScrollTarget else { return }
                if isOnSystemStripScreen(target) {
                    systemStripScrollTarget = nil
                    return
                }
                requestStripScroll(to: target)
            }
            systemStripScrollTarget = nil
        }
        .onChange(of: seasonEpisodes.first?.id) { _, _ in
            // Another season: start where its index points (the first episode after a pick).
            systemStripScreenBox.cards = nil
            systemStripFirstWhole = nil
            DispatchQueue.main.async {
                requestStripScroll(to: episodeScrollIndex)
            }
        }
    }

    /// The cards the system strip builds: those on screen, two more on each side, and the
    /// focused episode and the one focus is being put back on. Where the screen is comes from
    /// the strip's scroll (until it reports, from where it is put as it appears: that episode
    /// at the column's start). Built for a screen on either side of focus, as it was, the strip
    /// made 15 or more cards at once as Details opened, a stall of 250-335 ms.
    private func systemEpisodeIndices(visibleCardCount: Int) -> [Int] {
        guard !seasonEpisodes.isEmpty else { return [] }
        let last = seasonEpisodes.count - 1
        let focused = min(max(episodeScrollIndex, 0), last)
        var lower = focused
        var upper = focused
        if let target = focusTargetEpisodeIndex {
            lower = min(lower, target)
            upper = max(upper, target)
        }
        let appearStart = restoreEpisodeIndex ?? focused
        // The card partly shown before the first whole one. While the strip is still on its
        // way to an episode, it is where it is going: where it reports being (its start, before
        // the scroll lands) built every card between there and that episode at once, a stall
        // of 277-315 ms as Details opened at a later episode.
        let reportedStart = systemStripFirstWhole.flatMap { first -> Int? in
            if let target = systemStripScrollTarget, !isOnSystemStripScreen(target) { return nil }
            return first - 1
        }
        let screenStart = min(
            max(reportedStart ?? systemStripScrollTarget ?? appearStart, 0),
            max(0, last - visibleCardCount + 1)
        )
        lower = min(lower, screenStart)
        upper = max(upper, screenStart + visibleCardCount - 1)
        return Array(max(0, lower - 2)...min(last, upper + 2))
    }

    /// Scrolls the system strip to an episode, and checks again until it is on screen.
    private func keepScrolling(to index: Int) {
        requestStripScroll(to: index)
        systemStripScrollTarget = index
        systemStripScrollGeneration &+= 1
    }

    private func requestStripScroll(to index: Int) {
        guard seasonEpisodes.indices.contains(index) else { return }
        systemStripScrollRequest = TvEpisodeStripScrollRequest(
            index: index,
            count: systemStripScrollRequest.count &+ 1
        )
    }

    /// Cards wholly on screen in the system strip (from its start until it has reported).
    private var systemStripScreenRange: ClosedRange<Int> {
        systemStripScreenBox.cards ?? TvEpisodeStripScreen.cards(offset: 0, edgeInset: 0, viewportWidth: 1920)
    }

    private func isOnSystemStripScreen(_ index: Int) -> Bool {
        systemStripScreenRange.contains(index)
    }

    /// The episode Details is putting focus back on, if it is putting it on one. (Not the entry
    /// lock's card: that is the one focus left, already on screen, and scrolling to it as focus
    /// leaves the strip would jolt it.)
    private var restoreEpisodeIndex: Int? {
        guard let restriction = restrictFocusToKey,
              restriction.hasPrefix("episode-card\u{1}") else { return nil }
        return seasonEpisodeIndexByID[String(restriction.dropFirst("episode-card\u{1}".count))]
    }

    /// The episode focus is kept to (being put back on one, or the strip's entry lock), if any.
    private var focusTargetEpisodeIndex: Int? {
        guard let restriction = effectiveFocusRestriction,
              restriction.hasPrefix("episode-card\u{1}") else { return nil }
        return seasonEpisodeIndexByID[String(restriction.dropFirst("episode-card\u{1}".count))]
    }

    /// One episode card. Cards compare equal when what they show is the same, so a move redraws
    /// only the two cards focus passed between (each card follows its own focus).
    private func episodeCard(_ video: NuvioVideo) -> some View {
        let itemIndex = seasonEpisodeIndexByID[video.id] ?? 0
        let videoID = video.id
        let watchKey = "\(video.season):\(video.episode)"
        let episodeWatchCount = episodeWatchCounts[watchKey]
            ?? (watchedEpisodeKeys.contains(watchKey) ? 1 : 0)
        let canonicalID = meta.canonicalEpisodeStreamId(for: video)
        let epRating = episodeRatings[canonicalID] ?? []
        let isFiller = showFillerTags && fillerEpisodeIDs.contains(canonicalID)
        let isRecap = showRecapTags && recapEpisodeIDs.contains(canonicalID)
        return TvEpisodeCard(
            video: video,
            fallbackArtworkURL: meta.backdropUrl,
            continueProgress: continueProgress(for: video),
            isWatched: watchedEpisodeKeys.contains(watchKey)
                || trustedWatchedEpisodeKeys.contains(watchKey),
            isRevealableNextEpisode: watchKey == revealableNextEpisodeKey,
            watchCount: episodeWatchCount,
            isSeasonWatched: isSeasonWatched,
            episodeRatings: epRating,
            isFiller: isFiller,
            isRecap: isRecap,
            onFocus: {
                // Read when focus lands: the card may keep this closure across renders (it is
                // compared without it, see TvEpisodeCard's ==).
                if let index = seasonEpisodeIndexByID[videoID], episodeScrollIndex != index {
                    episodeScrollIndex = index
                }
                onFocus()
            },
            onToggleWatched: {
                let isWatched = watchedEpisodeKeys.contains(watchKey)
                AniListScrobbler.markEpisode(meta: meta, video: video, watched: !isWatched)
                if let libraryWatchedContext {
                    _ = libraryWatchedContext.setWatched(
                        meta,
                        season: video.season,
                        episode: video.episode,
                        isWatched: !isWatched
                    )
                } else {
                    _ = WatchedStore.toggleEpisode(
                        meta: meta,
                        season: video.season,
                        episode: video.episode
                    )
                }
            },
            onMarkWatchedUpTo: {
                AniListScrobbler.markEpisode(meta: meta, video: video, watched: true)
                if let libraryWatchedContext {
                    _ = libraryWatchedContext.setWatchedUpTo(
                        meta,
                        season: video.season,
                        episode: video.episode
                    )
                } else {
                    WatchedStore.markWatchedUpTo(
                        meta: meta,
                        season: video.season,
                        episode: video.episode
                    )
                }
            },
            onToggleSeasonWatched: {
                AniListScrobbler.markSeason(meta: meta, videos: seasonEpisodes, watched: !isSeasonWatched)
                if let libraryWatchedContext {
                    _ = libraryWatchedContext.setSeasonWatched(
                        meta,
                        season: selectedSeason,
                        episodes: seasonEpisodes.map(\.episode),
                        isWatched: !isSeasonWatched
                    )
                } else {
                    WatchedStore.setSeasonWatched(
                        meta: meta,
                        season: selectedSeason,
                        episodes: seasonEpisodes.map(\.episode),
                        isWatched: !isSeasonWatched
                    )
                }
            },
            onMenuOpened: { onEpisodeMenuPresented(true) },
            onMenuClosed: { onEpisodeMenuPresented(false) },
            action: { onSelect(video) },
            onPlayManually: onPlayManually != nil ? { onPlayManually?(video) } : nil,
            // Only the focused card's menu can open, so only it looks for a saved link (a file read
            // and a decode, which every card used to do on every move).
            smartStreamSelection: smartStreamSelection || (reuseLastLink && itemIndex == episodeScrollIndex && LastPlaybackStreamStore.load(metaId: meta.id, season: video.season, episode: video.episode, meta: meta, profileId: ProfileSettings.activeProfileID) != nil),
            onBack: onBack,
            focus: cardFocus,
            onMoveDown: onMoveDownFromEpisode,
            onMoveUp: seasons.count <= 1 ? onMoveUpFromSeason : nil
        )
        .equatable()
        // The entry lock stays outside the card: it switches every time focus comes into the
        // strip or leaves it, and as part of the card it made every card of the strip rebuild
        // on each of those moves. Out here only whether the card can take focus changes.
        .disabled(isEpisodeCardBlocked(videoID))
    }
    /// Whether focus is kept off this card: while it is put back on another episode, or while
    /// the strip is entered (focus goes to the remembered card).
    private func isEpisodeCardBlocked(_ videoID: String) -> Bool {
        guard let restriction = effectiveFocusRestriction else { return false }
        return restriction != TvEpisodeFocus.card(videoID)
    }

    @ViewBuilder
    private var seasonSelector: some View {
        if seasons.count > 1 {
            // Match `episodeCardStrip`'s full-bleed scroll frame + explicit leading inset so
            // UIKit's horizontal safe-area inset cannot shift Season 1 out of alignment with
            // the watched summary, episodes, and headings when `padding(.leading, 0)` touches
            // the safe-area edge (TV App layout).
            GeometryReader { geo in
                let globalFrame = geo.frame(in: .global)
                let leadingEdge = isRTL ? max(0, UIScreen.main.bounds.width - globalFrame.maxX) : max(0, globalFrame.minX)
                let trailingEdge = isRTL ? max(0, globalFrame.minX) : max(0, UIScreen.main.bounds.width - globalFrame.maxX)
                let edgeInset = stripEdgeInset ?? leadingEdge
                let trailingInset = trailingEdge
                let stripWidth = geo.size.width + edgeInset + trailingInset
                ScrollViewReader { scrollProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            Color.clear
                                .frame(width: 0, height: 1)
                                .id("season-strip-leading")
                            LazyHStack(spacing: 22) {
                                ForEach(seasons, id: \.self) { season in
                                    TvSeasonPill(
                                        title: seasonTitle(season),
                                        detail: seasonDetail(season),
                                        isSelected: season == selectedSeason,
                                        onFocus: onFocus,
                                        onMoveUp: onMoveUpFromSeason,
                                        onBack: onBack,
                                        action: {
                                            userDidSelectSeason = true
                                            selectedSeason = season
                                            episodeScrollIndex = 0
                                        }
                                    )
                                    .id(season)
                                }
                            }
                            .padding(.leading, edgeInset)
                            .padding(.trailing, max(96, trailingInset))
                            .padding(.vertical, 8)
                        }
                    }
                    .scrollClipDisabledIfAvailable()
                    .frame(width: stripWidth, height: 86, alignment: .leading)
                    .offset(x: -edgeInset)
                    // The pills are the strip's other focus target, and the one the
                    // engine picked when an episode's picker closed.
                    .disabled(seasonPillsLocked)
                    .onAppear {
                        if selectedSeason != seasons.first {
                            scrollProxy.scrollTo(selectedSeason, anchor: .center)
                        }
                    }
                    .onChange(of: selectedSeason) { _, newSeason in
                        withAnimation(.easeOut(duration: 0.2)) {
                            if newSeason == seasons.first {
                                scrollProxy.scrollTo("season-strip-leading", anchor: .leading)
                            } else {
                                scrollProxy.scrollTo(newSeason, anchor: .center)
                            }
                        }
                    }
                }
            }
            .frame(height: 86)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(seasonTitle(selectedSeason))
                    .font(.system(size: 32, weight: .semibold))
                if let detail = seasonDetail(selectedSeason) {
                    Text(detail)
                        .font(.system(size: 24, weight: .medium))
                        .opacity(0.6)
                }
            }
            .foregroundColor(.black)
            .padding(.horizontal, 34)
            .frame(height: 70)
            .background(Color.white, in: Capsule())
        }
    }

    private var seasons: [Int] {
        episodeGuide.seasons
    }

    private var effectiveFocusRestriction: String? {
        if let restrictFocusToKey { return restrictFocusToKey }
        guard entryLocked, !seasonEpisodes.isEmpty else { return nil }
        var index = min(max(episodeScrollIndex, 0), seasonEpisodes.count - 1)
        // The system strip can leave the remembered episode off screen, and focus coming down
        // could not find it: the lock goes to the nearest card on screen instead. (Not while
        // it is still being scrolled there: the lock would pull every card in between in.)
        if systemStripScrollTarget == nil, !isOnSystemStripScreen(index) {
            let range = systemStripScreenRange
            index = max(0, min(max(index, range.lowerBound), min(range.upperBound, seasonEpisodes.count - 1)))
        }
        return TvEpisodeFocus.card(seasonEpisodes[index].id)
    }

    /// The season pills stay out of focus while the strip is entered (focus goes from Play
    /// straight to an episode) or while focus is being put back on one.
    private var seasonPillsLocked: Bool {
        restrictFocusToKey != nil || (entryLocked && !seasonEpisodes.isEmpty)
    }

    /// A season counts as watched only when every episode in it is, which is
    /// what makes the menu item a genuine toggle rather than a re-mark.
    private var isSeasonWatched: Bool {
        seasonIsWatched
    }

    private func seasonTitle(_ season: Int) -> String {
        DetailsScreen.seasonTitle(metaID: meta.id, season: season, seasonCount: seasons.count)
    }

    /// The year of an AniList tab, smaller and dimmer next to its name.
    private func seasonDetail(_ season: Int) -> String? {
        AniListTitleIndex.tabLabel(metaID: meta.id, season: season)?.year.map { String($0) }
    }

    private func continueProgress(for video: NuvioVideo) -> Double? {
        guard let continueItem,
              !continueItem.isUpNextEntry,
              let numbers = continueItem.episodeNumbers,
              numbers.season == video.season,
              numbers.episode == video.episode else {
            return nil
        }
        return continueItem.progress
    }
}

/// Keeps the horizontal episode rail inside its bounds when new metadata
/// replaces or reorders a season's episodes. The next render uses this index
/// both to materialize nearby cards and to offset their HStack.
enum TvDetailsEpisodeIndex {
    static func reconciled(
        previousEpisodes: [NuvioVideo],
        updatedEpisodes: [NuvioVideo],
        index: Int
    ) -> Int {
        guard !updatedEpisodes.isEmpty else { return 0 }
        if previousEpisodes.indices.contains(index) {
            let previouslySelected = previousEpisodes[index]
            if let updatedIndex = updatedEpisodes.firstIndex(where: {
                $0.id == previouslySelected.id
                    && $0.season == previouslySelected.season
                    && $0.episode == previouslySelected.episode
            }) {
                return updatedIndex
            }
            // Some metadata providers replace episode IDs while enriching
            // titles and artwork; season/episode numbers remain stable.
            if let updatedIndex = updatedEpisodes.firstIndex(where: {
                $0.season == previouslySelected.season
                    && $0.episode == previouslySelected.episode
            }) {
                return updatedIndex
            }
        }
        return min(max(index, 0), updatedEpisodes.count - 1)
    }

    static func windowIndices(
        totalEpisodes: Int,
        scrollIndex: Int,
        targetIndex: Int?,
        visibleCardCount: Int
    ) -> [Int] {
        guard totalEpisodes > 0 else { return [] }
        let anchorIndex = targetIndex.map { min(max($0, 0), totalEpisodes - 1) }
            ?? min(max(scrollIndex, 0), totalEpisodes - 1)
        let lowerBound = max(0, anchorIndex - 4)
        let upperBound = min(totalEpisodes - 1, anchorIndex + visibleCardCount + 2)
        return Array(lowerBound...upperBound)
    }
}

/// Focus keys for episode cards in the strip.
private enum TvEpisodeFocus {
    static func card(_ videoID: String) -> String { "episode-card\u{1}\(videoID)" }
}



private enum TvEpisodeCardLayout {
    static let width: CGFloat = 660
    static let height: CGFloat = 430
    static let spacing: CGFloat = 40
    static let verticalPadding: CGFloat = 28
    static let stripHeight: CGFloat = height + verticalPadding * 2
    static let step: CGFloat = width + spacing
}

/// An episode the system strip is to scroll to; `count` changes with every request, so one to
/// the same episode again still scrolls.
private struct TvEpisodeStripScrollRequest: Equatable {
    var index = 0
    var count = 0
}

/// Where the system strip last reported being, kept where Details can look at it without
/// redrawing for it.
private final class TvEpisodeStripScreenBox {
    var cards: ClosedRange<Int>?
}

/// The episodes wholly on screen in the system strip, and the season they belong to.
private struct TvEpisodeStripScreen: Equatable {
    var cards: ClosedRange<Int>
    var season: String

    /// Episode i starts `edgeInset + i * step` into the strip; of those, the ones between the
    /// screen's edges (give or take a little) at this scroll offset.
    static func cards(offset: CGFloat, edgeInset: CGFloat, viewportWidth: CGFloat) -> ClosedRange<Int> {
        let step = TvEpisodeCardLayout.step
        let slack: CGFloat = 24
        let first = max(0, Int(ceil((offset - edgeInset - slack) / step)))
        let last = Int(floor((offset + viewportWidth + slack - edgeInset - TvEpisodeCardLayout.width) / step))
        return first...max(first, last)
    }
}

/// The episode strip's scroll view. It is scrolled to an episode
/// by that episode's place, which never moves (episode i starts `i * step` in), rather than by
/// finding its card: opened from Continue Watching or the calendar, scrolling to the card never
/// took, and the strip stayed at its start. Where it is reads from where its content is, which
/// also comes as it first appears (a scroll's report comes only when it has moved).
private struct TvSystemEpisodeStripScroller<Content: View>: View {
    let edgeInset: CGFloat
    let viewportWidth: CGFloat
    let season: String
    let request: TvEpisodeStripScrollRequest
    let onScreenChange: (TvEpisodeStripScreen) -> Void
    @ViewBuilder let content: Content
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let edgeInset = edgeInset
        let viewportWidth = viewportWidth
        let season = season
        let isRTL = layoutDirection == .rightToLeft
        return ScrollView(.horizontal, showsIndicators: false) {
            content
                .onGeometryChange(for: TvEpisodeStripScreen.self) { proxy in
                    let frame = proxy.frame(in: .named("tvEpisodeStrip"))
                    let offset = isRTL ? (frame.maxX - viewportWidth) : -frame.minX
                    return TvEpisodeStripScreen(
                        cards: TvEpisodeStripScreen.cards(
                            offset: offset,
                            edgeInset: edgeInset,
                            viewportWidth: viewportWidth
                        ),
                        season: season
                    )
                } action: { screen in
                    onScreenChange(screen)
                }
                .background(alignment: .topLeading) {
                    TvStripOffsetSetter(request: request, isRTL: isRTL)
                        .frame(width: 1, height: 1)
                }
        }
        .coordinateSpace(.named("tvEpisodeStrip"))
        .scrollClipDisabledIfAvailable()
    }
}

/// Puts the strip's scroll where a request asks, on the UIKit scroll view SwiftUI draws the
/// strip in: once for each request, and nothing while focus moves along the strip. (A SwiftUI
/// scroll position is state the strip is redrawn for as focus scrolls it; with one, moving along
/// the episodes dropped 9-10% of frames, 6% before.)
private struct TvStripOffsetSetter: UIViewRepresentable {
    let request: TvEpisodeStripScrollRequest
    let isRTL: Bool

    final class Coordinator {
        var appliedCount: Int?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        // Count 0: nothing asked for yet (the strip starts at its start).
        guard request.count > 0, context.coordinator.appliedCount != request.count else { return }
        context.coordinator.appliedCount = request.count
        let x = CGFloat(request.index) * TvEpisodeCardLayout.step
        let isRTL = isRTL
        // Once this update is laid out, when the scroll view knows how wide its content is. If
        // it doesn't yet, the strip's next check asks again.
        DispatchQueue.main.async { [weak view] in
            guard let scrollView = view?.nearestEnclosingScrollView else { return }
            let target = TVScrollMove.horizontalOffsetX(forLeadingDistance: x, in: scrollView, isRTL: isRTL)
            guard abs(scrollView.contentOffset.x - target) > 0.5 else { return }
            scrollView.setContentOffset(CGPoint(x: target, y: scrollView.contentOffset.y), animated: false)
        }
    }
}

private extension UIView {
    var nearestEnclosingScrollView: UIScrollView? {
        var current = superview
        while let view = current {
            if let scrollView = view as? UIScrollView { return scrollView }
            current = view.superview
        }
        return nil
    }
}

private struct TvSeasonPill: View {
    let title: String
    /// Drawn after the title, smaller and dimmer (an AniList tab's year).
    var detail: String? = nil
    let isSelected: Bool
    let onFocus: () -> Void
    let onMoveUp: () -> Void
    var onBack: (() -> Void)? = nil
    let action: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title)
                    .font(.system(size: 30, weight: .semibold))
                if let detail {
                    Text(detail)
                        .font(.system(size: 23, weight: .medium))
                        .opacity(0.6)
                }
            }
            .lineLimit(1)
            .foregroundColor(isSelected || isFocused ? .black : .white.opacity(0.66))
            .padding(.horizontal, 30)
            .frame(height: 70)
            .background {
                if isSelected || isFocused {
                    Capsule().fill(Color.white)
                } else {
                    Capsule()
                        .fill(Color.white.opacity(0.12))
                        .background(Color.black.opacity(0.25), in: Capsule())
                }
            }
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .focusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? 1.06 : 1)
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .animation(.easeOut(duration: 0.14), value: isSelected)
        .onChange(of: isFocused) { _, focused in
            if focused { onFocus() }
        }
        .onExitCommand {
            onBack?()
        }
        .onMoveCommand { direction in
            if direction == .up {
                onMoveUp()
            }
        }
    }
}

private struct TvEpisodeRatingItem: Identifiable {
    let id: String
    let source: String
    let displayName: String
    let valueText: String
    let iconUrl: URL?
    let assetName: String?
    let color: Color
}

extension TvEpisodeRatingItem {
    /// An add-on's rating, or an anime episode's MyAnimeList score as MAL shows it ("4.76").
    init(_ rating: NuvioExternalRating) {
        let isMAL = rating.source == MALEpisodeRatings.source
        let visual = isMAL ? nil : TvRatingVisual.visual(for: rating.source)
        self.init(
            id: rating.source,
            source: rating.source,
            displayName: rating.name ?? visual?.displayName ?? rating.source.capitalized,
            valueText: isMAL
                ? MALEpisodeRatings.formatted(rating.value)
                : AddonRatingsService.formatRating(value: rating.value, max: rating.max),
            iconUrl: isMAL ? nil : rating.iconUrl.flatMap { URL(string: $0) },
            assetName: isMAL ? MALEpisodeRatings.assetName : visual?.assetName,
            color: visual?.color ?? Color(red: 0.96, green: 0.77, blue: 0.22)
        )
    }
}

private struct TvEpisodeCard: View {
    let video: NuvioVideo
    let fallbackArtworkURL: String?
    let continueProgress: Double?
    let isWatched: Bool
    let isRevealableNextEpisode: Bool
    let watchCount: Int
    let isSeasonWatched: Bool
    var episodeRatings: [NuvioExternalRating] = []
    var isFiller: Bool = false
    var isRecap: Bool = false
    let onFocus: () -> Void
    let onToggleWatched: () -> Void
    let onMarkWatchedUpTo: () -> Void
    let onToggleSeasonWatched: () -> Void
    /// Called when a long press raises the context menu, and again when one of
    /// its items closes it — see the `.contextMenu` below.
    let onMenuOpened: () -> Void
    let onMenuClosed: () -> Void
    let action: () -> Void
    var onPlayManually: (() -> Void)? = nil
    var smartStreamSelection: Bool = false
    var onBack: (() -> Void)? = nil
    var focus: FocusState<String?>.Binding
    let onMoveDown: () -> Void
    var onMoveUp: (() -> Void)? = nil

    @Environment(\.cardAppearance) private var cardAppearance
    private var cardCornerRadiusSetting: String { cardAppearance.cardCornerRadius }
    /// Every card of a long season used to carry two live glass views, focused or not: its
    /// background, hidden under the still, and its episode badge. Neither has one now.
    private var liquidGlassCards: Bool { cardAppearance.liquidGlassCards }
    private var blurUnwatchedEpisodes: Bool { cardAppearance.blurUnwatchedEpisodes }
    private var hideUnwatchedEpisodeDescriptions: Bool { cardAppearance.hideUnwatchedEpisodeDescriptions }
    private var hideUnwatchedEpisodeTitles: Bool { cardAppearance.hideUnwatchedEpisodeTitles }
    @AppStorage(SettingsKey.revealNextEpisodeSpoilers) private var revealNextEpisodeSpoilers = false
    @AppStorage(SettingsKey.episodeRatingsHideUnwatched) private var episodeRatingsHideUnwatched = false

    private var cardKey: String { TvEpisodeFocus.card(video.id) }
    /// The card's own focus. It used to be read from the strip's shared focus binding, which made
    /// every card of the strip redraw on every move; now only the two cards focus passes between
    /// do. The shared binding still follows (and restores) focus, see `.focused(focus, …)`.
    @FocusState private var isFocused: Bool

    private var isCurrentlyWatching: Bool {
        (continueProgress ?? 0) > 0
    }

    private var shouldApplySpoilerProtection: Bool {
        !isWatched
            && !isCurrentlyWatching
            && !(revealNextEpisodeSpoilers && isRevealableNextEpisode)
    }

    private var shouldBlurThumbnail: Bool {
        blurUnwatchedEpisodes && shouldApplySpoilerProtection
    }

    private var displayTitle: String {
        if hideUnwatchedEpisodeTitles && shouldApplySpoilerProtection {
            return L10n.format("calendar_episode_number", fallback: "Episode %d", video.episode)
        }
        return video.title
    }

    private let cardWidth: CGFloat = TvEpisodeCardLayout.width
    private let thumbHeight: CGFloat = 300
    private let cardHeight: CGFloat = TvEpisodeCardLayout.height

    private var episodeCornerRadius: CGFloat {
        AppCardStyle.episodeCornerRadius(for: cardCornerRadiusSetting)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: episodeCornerRadius, style: .continuous)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: action) {
                ZStack(alignment: .bottomLeading) {
                episodeArtwork

                LinearGradient(
                    gradient: Gradient(stops: [
                        .init(color: .black.opacity(0.0), location: 0.12),
                        .init(color: .black.opacity(0.28), location: 0.46),
                        .init(color: .black.opacity(0.78), location: 0.78),
                        .init(color: .black.opacity(0.94), location: 1.0)
                    ]),
                    startPoint: .top,
                    endPoint: .bottom
                )

                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Text(L10n.format("details_episode_number", fallback: "EPISODE %d", video.episode))
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background {
                                if liquidGlassCards {
                                    // No live glass, and no thin gradient border either: inside the
                                    // card's scale effect, as the strip moved, both shimmered and
                                    // swam. A translucent fill, a little brighter on focus.
                                    Capsule()
                                        .fill(Color.white.opacity(isFocused ? 0.22 : 0.14))
                                } else {
                                    Capsule()
                                        .fill(Color.black.opacity(0.52))
                                }
                            }

                        if isFiller {
                            Text(L10n.string("details_episode_filler", fallback: "FILLER"))
                                .font(.system(size: 18, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background {
                                    Capsule()
                                        .fill(Color(red: 0.96, green: 0.62, blue: 0.04).opacity(isFocused ? 0.32 : 0.24))
                                }
                                .overlay {
                                    Capsule()
                                        .stroke(Color(red: 1.0, green: 0.78, blue: 0.28).opacity(0.55), lineWidth: 1)
                                }
                        }

                        if isRecap {
                            Text(L10n.string("details_episode_recap", fallback: "RECAP"))
                                .font(.system(size: 18, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background {
                                    Capsule()
                                        .fill(Color(red: 0.23, green: 0.51, blue: 0.96).opacity(isFocused ? 0.34 : 0.26))
                                }
                                .overlay {
                                    Capsule()
                                        .stroke(Color(red: 0.45, green: 0.68, blue: 1.0).opacity(0.55), lineWidth: 1)
                                }
                        }
                    }

                    MarqueeText(displayTitle, size: 30, weight: .bold, color: .white, isActive: isFocused)

                    if let overview = video.overview, !overview.isEmpty {
                        if hideUnwatchedEpisodeDescriptions && shouldApplySpoilerProtection {
                            Text(L10n.string("details_spoiler_hidden_description", fallback: "Description hidden to avoid spoilers."))
                                .font(.system(size: 22, weight: .regular))
                                .foregroundColor(.white.opacity(0.48))
                                .italic()
                                .lineSpacing(4)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(overview)
                                .font(.system(size: 22, weight: .regular))
                                .foregroundColor(.white.opacity(0.78))
                                .lineSpacing(4)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    HStack(spacing: 16) {
                        ForEach(episodeRatingItems) { item in
                            HStack(spacing: 6) {
                                if let iconUrl = item.iconUrl {
                                    CachedRatingIcon(url: iconUrl, fallbackColor: item.color)
                                        .frame(width: 22, height: 22)
                                } else if let assetName = item.assetName {
                                    Image(assetName)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(height: 20)
                                } else {
                                    Text(item.displayName)
                                        .font(.system(size: 20, weight: .bold))
                                        .foregroundColor(.white.opacity(0.78))
                                }

                                Text(item.valueText)
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundColor(item.color)
                            }
                        }

                        Spacer(minLength: 12)

                        if let dateText {
                            Text(dateText)
                                .font(.system(size: 20, weight: .medium))
                                .foregroundColor(.white.opacity(0.62))
                        }
                    }
                }
                .padding(EdgeInsets(top: 24, leading: 24, bottom: continueProgress == nil ? 24 : 44, trailing: 24))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)

                    continueProgressOverlay
                }
                .frame(width: cardWidth, height: cardHeight)
                // No live glass behind the card: the still covers it.
                .background {
                    shape
                        .fill(isFocused ? Color.white.opacity(0.18) : Color.white.opacity(0.08))
                }
                .clipShape(shape)
                // Without glass's thin gradient border on the focused card (`isEnabled: false`):
                // drawn beside the focus outline, it swam as the card grew and the strip moved.
                // Only the AMOLED surfaces style applies.
                .modifier(
                    LiquidGlassCardModifier(
                        cornerRadius: episodeCornerRadius,
                        isFocused: isFocused,
                        isEnabled: false,
                        coveredByArtwork: true
                    )
                )
                // Settings → Appearance → Card Depth Effect. Subtle skips the thin glass border here so it doesn't swim beside the focus outline.
                .modifier(
                    CardDepthEffect(
                        style: cardAppearance.cardDepth,
                        surface: .episodes,
                        shape: shape,
                        isFocused: isFocused,
                        allowsLiquidGlassEdge: false
                    )
                )
                .overlay(alignment: .topTrailing) {
                    if watchCount > 0 {
                        WatchedCheckmarkIcon(watchCount: watchCount)
                    }
                }
                .overlay(
                    shape.stroke(
                        isFocused ? AppFocusOutline.color : Color.clear,
                        lineWidth: isFocused ? AppFocusOutline.width : 0
                    )
                )
                // Only the focused card casts a shadow (see PosterCard).
                .shadow(
                    color: Color.black.opacity(isFocused ? 0.45 : 0),
                    radius: isFocused ? 20 : 0,
                    y: isFocused ? 14 : 0
                )
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($isFocused)
            .focused(focus, equals: cardKey)
            .focusEffectDisabledIfAvailable()
            .scaleEffect(isFocused ? 1.05 : 1)
            .animation(.easeOut(duration: 0.14), value: isFocused)
            .onChange(of: isFocused) { _, focused in
                if focused { onFocus() }
            }
            .onExitCommand {
                onBack?()
            }
            .contextMenu {
                if smartStreamSelection, let onPlayManually {
                    Button {
                        performAfterMenuDismissal(onPlayManually)
                    } label: {
                        Label(
                            L10n.string("action_select_stream_manually", fallback: "Choose Source Manually"),
                            systemImage: "list.bullet"
                        )
                    }
                }

                Button {
                    performAfterMenuDismissal(onToggleWatched)
                } label: {
                    Label(
                        isWatched
                            ? L10n.string("details_mark_as_unwatched", fallback: "Mark as unwatched")
                            : L10n.string("details_mark_as_watched", fallback: "Mark as watched"),
                        systemImage: isWatched ? "eye.slash.fill" : "eye.fill"
                    )
                }

                Button {
                    performAfterMenuDismissal(onMarkWatchedUpTo)
                } label: {
                    Label(
                        L10n.string("details_mark_up_to_this_point_as_watched", fallback: "Mark up to this point as watched"),
                        systemImage: "checklist.checked"
                    )
                }

                Button {
                    performAfterMenuDismissal(onToggleSeasonWatched)
                } label: {
                    Label(
                        isSeasonWatched
                            ? L10n.string("details_mark_season_as_unwatched", fallback: "Mark season as unwatched")
                            : L10n.string("details_mark_season_as_watched", fallback: "Mark season as watched"),
                        systemImage: isSeasonWatched ? "eye.slash" : "eye"
                    )
                }
            }
        }
        .onMoveCommand { direction in
            if direction == .down {
                onMoveDown()
            } else if direction == .up {
                onMoveUp?()
            }
        }
    }

    /// A native tvOS context-menu action runs before the menu's presentation
    /// transaction has finished. Rebuilding the episode rail from a watched
    /// notification in that transaction produces SwiftUI's
    /// `setPresentationValue`/menu-lock warnings, so commit on the next settled
    /// main-loop turn instead.
    private func performAfterMenuDismissal(_ action: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            onMenuClosed()
            action()
        }
    }

    private var episodeArtwork: some View {
        CachedPosterArtwork(
            urlString: video.thumbnail,
            fallbackURLString: fallbackArtworkURL,
            width: cardWidth,
            height: cardHeight,
            placeholder: { placeholderThumb }
        )
        .frame(width: cardWidth, height: cardHeight)
        .scaleEffect(shouldBlurThumbnail ? 1.08 : 1.0)
        .blur(radius: shouldBlurThumbnail ? 18 : 0)
        .clipped()
    }

    @ViewBuilder
    private var continueProgressOverlay: some View {
        if let continueProgress {
            let progress = CGFloat(min(max(continueProgress, 0), 1))
            GeometryReader { geo in
                let width = max(0, geo.size.width - 48)

                VStack {
                    Spacer()
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.36))
                            .frame(width: width, height: 8)

                        Capsule()
                            .fill(Color.white)
                            .frame(width: max(8, width * progress), height: 8)
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
                }
            }
        }
    }

    private var placeholderThumb: some View {
        ZStack {
            Color.white.opacity(0.06)
            Image(systemName: "film")
                .font(.system(size: 52, weight: .regular))
                .foregroundColor(.white.opacity(0.28))
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 14) {
            MarqueeText(video.title, size: 30, weight: .bold, color: .white, isActive: isFocused)

            if let overview = video.overview, !overview.isEmpty {
                Text(overview)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundColor(.white.opacity(0.6))
                    .lineSpacing(4)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 8)

            HStack(spacing: 16) {
                ForEach(episodeRatingItems) { item in
                    HStack(spacing: 6) {
                        if let iconUrl = item.iconUrl {
                            CachedRatingIcon(url: iconUrl, fallbackColor: item.color)
                                .frame(width: 22, height: 22)
                        } else if let assetName = item.assetName {
                            Image(assetName)
                                .resizable()
                                .scaledToFit()
                                .frame(height: 20)
                        } else {
                            Text(item.displayName)
                                .font(.system(size: 20, weight: .bold))
                                .foregroundColor(.white.opacity(0.78))
                        }

                        Text(item.valueText)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(item.color)
                    }
                }

                Spacer(minLength: 12)

                if let dateText {
                    Text(dateText)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                }
            }
        }
        .padding(22)
        .frame(width: cardWidth, height: 232, alignment: .topLeading)
    }

    private var episodeRatingItems: [TvEpisodeRatingItem] {
        // Settings → Detail Page → Hide Unwatched Episode Ratings.
        if episodeRatingsHideUnwatched && !isWatched { return [] }

        var items: [TvEpisodeRatingItem] = []

        // Only sources on in Settings → Ratings, as for the hero's ratings.
        for rating in AddonRatingsService.episodeCardRatings(episodeRatings) {
            items.append(TvEpisodeRatingItem(rating))
        }

        if let ratingText,
           AddonRatingsService.isHeroRatingSourceEnabled(MdbListDetailsService.providerIMDb),
           !items.contains(where: { AddonRatingsService.normalizedSourceKey($0.source) == "imdb" }) {
            items.append(
                TvEpisodeRatingItem(
                    id: "imdb",
                    source: "imdb",
                    displayName: "IMDb",
                    valueText: ratingText,
                    iconUrl: nil,
                    assetName: "rating_imdb",
                    color: Color(red: 0.96, green: 0.77, blue: 0.22)
                )
            )
        }

        return AddonRatingsService.sortRatings(items, by: { $0.source })
    }

    private var ratingText: String? {
        guard let r = video.rating?.trimmingCharacters(in: .whitespaces),
              !r.isEmpty,
              let parsed = Double(r),
              parsed.isFinite,
              parsed > 0 else {
            return nil
        }
        return r
    }

    private var dateText: String? {
        if let formatted = NuvioDateDisplay.formattedDate(video.released) {
            return formatted
        }
        return L10n.string("details_date_tbd", fallback: "TBD")
    }
}

extension TvEpisodeCard: Equatable {
    static func == (lhs: TvEpisodeCard, rhs: TvEpisodeCard) -> Bool {
        lhs.video == rhs.video
            && lhs.fallbackArtworkURL == rhs.fallbackArtworkURL
            && lhs.continueProgress == rhs.continueProgress
            && lhs.isWatched == rhs.isWatched
            && lhs.isRevealableNextEpisode == rhs.isRevealableNextEpisode
            && lhs.watchCount == rhs.watchCount
            && lhs.isSeasonWatched == rhs.isSeasonWatched
            && lhs.episodeRatings == rhs.episodeRatings
            && lhs.isFiller == rhs.isFiller
            && lhs.isRecap == rhs.isRecap
            && lhs.smartStreamSelection == rhs.smartStreamSelection
            && (lhs.onPlayManually == nil) == (rhs.onPlayManually == nil)
            && (lhs.onBack == nil) == (rhs.onBack == nil)
            && (lhs.onMoveUp == nil) == (rhs.onMoveUp == nil)
    }
}

struct TvDetailsGlassBackground<S: InsettableShape>: ViewModifier {
    let filled: Bool
    let shape: S

    @Environment(\.onGlassPanel) private var onGlassPanel

    @ViewBuilder
    func body(content: Content) -> some View {
        if filled {
            // Solid white leaves no glass to see, so none is drawn.
            content.background(Color.white, in: shape)
        } else if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass, !onGlassPanel {
            content
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(Color.black.opacity(0.30), in: shape)
        }
    }
}

/// Translucent "liquid glass" fill used by the stream picker panel and cards.
/// Uses real Liquid Glass on supported tvOS 26 hardware, falling back to a
/// frosted material with a matching tint on older or unsupported hardware.
///
/// The glass effect lives in a sibling background layer rather than wrapping
/// `content`: on tvOS 26+, applying `.glassEffect` directly around a
/// `ScrollView` prevents `UIContextMenuInteraction` from hiding the source card
/// while lifted, rendering a duplicate overlapping copy behind the menu.
private struct TvStreamGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            content
                // Controls on this panel skip their own glass.
                .environment(\.onGlassPanel, true)
                .background {
                    Color.clear
                        .glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
                }
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(tint ?? .clear, in: shape)
        }
    }
}

#if os(tvOS)
private struct TvStreamPickerRow: Identifiable {
    let stream: NuvioStream
    let focusID: String
    var id: String { focusID }
}

/// The picker's Usenet streams, worked out once where the list is
/// rebuilt instead of re-parsing every stream URL in `body` on each focus move.
struct StreamPickerUsenetRows: Equatable {
    /// Row focus IDs (every picker row, the last-played one too) of Usenet streams:
    /// only their cards read `UsenetAvailabilityChecker`.
    let rowFocusIDs: Set<String>
    /// The Usenet streams of the ordinary source rows, in list order.
    let sourceStreams: [NuvioStream]
    /// The first of them, for `UsenetEngineManager.connectAhead`.
    let firstSpec: UsenetStreamSpec?

    static let empty = StreamPickerUsenetRows(pickerStreams: [], pickerRowFocusIDs: [], sourceRows: [])

    init(pickerStreams: [NuvioStream], pickerRowFocusIDs: [String], sourceRows: [NuvioStream]) {
        var ids = Set<String>()
        for (stream, focusID) in zip(pickerStreams, pickerRowFocusIDs)
        where UsenetAvailabilityChecker.spec(for: stream) != nil {
            ids.insert(focusID)
        }
        rowFocusIDs = ids
        var usenet: [NuvioStream] = []
        var first: UsenetStreamSpec?
        for stream in sourceRows {
            guard let spec = UsenetAvailabilityChecker.spec(for: stream) else { continue }
            if first == nil { first = spec }
            usenet.append(stream)
        }
        sourceStreams = usenet
        firstSpec = first
    }

    /// The first `count` of them (all when negative, none when zero): what Check
    /// Availability on Usenet looks at (`UsenetSettings.autoCheckCount`).
    func streamsToCheck(autoCheckCount count: Int) -> [NuvioStream] {
        guard count != 0 else { return [] }
        return count < 0 ? sourceStreams : Array(sourceStreams.prefix(count))
    }
}

/// The series' episode signature, kept while the episodes are the same: the picker's ratings
/// task has it in its identity, so every focus move hashed every episode again.
final class EpisodeVideosSignatureMemo {
    private let compute: ([NuvioVideo]?) -> String
    private var videos: [NuvioVideo]?
    private var signature: String

    init(compute: @escaping ([NuvioVideo]?) -> String = AddonRatingsService.episodeVideosSignature) {
        self.compute = compute
        signature = compute(nil)
    }

    func signature(for videos: [NuvioVideo]?) -> String {
        if videos != self.videos { signature = compute(videos) }
        // The newest copy is kept: an array equals a copy of itself without reading its elements.
        self.videos = videos
        return signature
    }
}

/// Gives one card its Usenet check, so a check's progress redraws
/// the Usenet cards and not the whole picker.
private struct TvUsenetAvailabilityReader<Content: View>: View {
    @ObservedObject private var checker = UsenetAvailabilityChecker.shared
    let stream: NuvioStream
    let content: (UsenetAvailabilityChecker.State?) -> Content

    var body: some View {
        content(checker.state(for: stream))
    }
}

private struct TvStreamPickerOverlay: View {
    let meta: NuvioMeta
    let episode: NuvioVideo?
    let streams: [NuvioStream]
    let groups: [AddonStreamGroup]
    let streamsRevision: UInt64
    let isLoading: Bool
    let emptyReason: StreamsEmptyStateReason?
    /// Whether torrent-only streams should be listed (Debrid or local P2P is enabled).
    var includeDebrid: Bool = true
    /// Nothing of it is on the TV, only on the phone (see `DetailsScreen.isBehindVideo`).
    var isBehindVideo = false
    /// A torrent stream is being turned into a playable link right now.
    let isResolvingDebrid: Bool
    /// Why the last pick didn't play. Cleared once shown: this picker appears again, state kept, after a failed pick.
    @Binding var availabilityMessage: String?
    let onSelect: (NuvioStream, ExternalPlayer?) -> Void
    var onRefresh: (() -> Void)? = nil
    let onDismiss: () -> Void

    /// Filter by stable add-on id (not display name).
    @State private var selectedAddonId: String?
    @AppStorage(SettingsKey.streamSortOption) private var sortOption: StreamSortOption = .quality
    @AppStorage(SettingsKey.recommendedStreamSort) private var recommendedSort = false
    private var pickerSortOption: StreamSortOption { recommendedSort ? .recommended : sortOption }
    /// Nuvio Recommended speed checks, by stream id.
    @State private var speedVerdicts: [String: StreamSpeedVerdict] = [:]
    @State private var showSortOptions = false
    @State private var filterRowEdges = FilterRowEdges(leading: false, trailing: false)
    @Environment(\.layoutDirection) private var layoutDirection
    @AppStorage(SettingsKey.cachedOnlyStreams) private var cachedOnly = false
    @AppStorage(SettingsKey.preserveAddonStreamOrder) private var preserveAddonOrder = false
    @AppStorage(SettingsKey.promoteLastPlayedSource) private var promoteLastPlayedSource = true
    @AppStorage(SettingsKey.preferAV1Sources) private var preferAV1Sources = false
    @AppStorage(SettingsKey.hideUnwatchedEpisodeTitles) private var hideUnwatchedEpisodeTitles = false
    @AppStorage(SettingsKey.revealNextEpisodeSpoilers) private var revealNextEpisodeSpoilers = false
    @AppStorage(SettingsKey.animeFillerTags) private var showFillerTags = true
    @AppStorage(SettingsKey.animeRecapTags) private var showRecapTags = true
    @State private var revealableNextEpisodeKey: String?
    @State private var strictWatchedEpisodeKeys: Set<String> = []
    @State private var completedLedgerEpisodeKeysByContentID: [String: Set<String>] = [:]
    @State private var hasCachedCompletedLedgerEvidence = false
    // Settings → Playback → Stream List.
    @AppStorage(SettingsKey.streamListTextScale) private var streamListTextScale = 100
    @AppStorage(SettingsKey.streamListCardSize) private var streamListCardSize = StreamListStyle.CardSize.standard.rawValue
    @AppStorage(SettingsKey.streamListWidth) private var streamListWidth = StreamListStyle.Width.standard.rawValue
    @AppStorage(SettingsKey.streamListNameLines) private var streamListNameLines = 2
    @AppStorage(SettingsKey.streamListDescriptionLines) private var streamListDescriptionLines = 6
    @AppStorage(SettingsKey.streamListEpisodeHeader) private var streamListEpisodeHeader = true
    @AppStorage(SettingsKey.streamListExpandFocused) private var streamListExpandFocused = false
    @AppStorage(SettingsKey.streamListHideFileSize) private var streamListHideFileSize = false
    @AppStorage(SettingsKey.streamListHideAddonName) private var streamListHideAddonName = false
    @AppStorage(SettingsKey.streamListHideTitle) private var streamListHideTitle = false
    @AppStorage(SettingsKey.streamListHideDescription) private var streamListHideDescription = false
    @AppStorage(SettingsKey.streamListSymbolIcons) private var streamListSymbolIcons = false
    @AppStorage(SettingsKey.streamListFilterCounts) private var streamListFilterCounts = true
    @AppStorage(SettingsKey.streamListTitleSize) private var streamListTitleSize = StreamListStyle.TitleSize.standard.rawValue
    @AppStorage(SettingsKey.streamListTitleWeight) private var streamListTitleWeight = StreamListStyle.TitleWeight.standard.rawValue
    @AppStorage(SettingsKey.streamListDetailSize) private var streamListDetailSize = StreamListStyle.Step.standard.rawValue
    @AppStorage(SettingsKey.streamListBadgeSize) private var streamListBadgeSize = StreamListStyle.Step.standard.rawValue
    @AppStorage(SettingsKey.streamListBadgeSpacing) private var streamListBadgeSpacing = StreamListStyle.Spacing.standard.rawValue
    @AppStorage(SettingsKey.streamListLogoSize) private var streamListLogoSize = StreamListStyle.Step.standard.rawValue
    @AppStorage(SettingsKey.streamListSpacing) private var streamListSpacing = StreamListStyle.Spacing.standard.rawValue
    @AppStorage(SettingsKey.streamListHeight) private var streamListHeight = StreamListStyle.Height.standard.rawValue
    /// Cached filter+sort result. Rebuilt only when derivation inputs change —
    /// never when focus moves between cards.
    @State private var displayedStreams: [NuvioStream] = []
    @State private var displayedStreamRowFocusIDs: [String] = []
    /// The card list with a unique last-played playable source promoted.
    @State private var promotedDisplayedStreams: [NuvioStream] = []
    @State private var promotedDisplayedStreamRowFocusIDs: [String] = []
    @State private var displayedStreamsCacheKey: StreamPickerListCacheKey?
    /// Number of streams currently materialized in the picker list for lazy loading.
    @State private var visibleStreamLimit: Int = StreamPickerListBuilder.defaultPageSize
    /// Badge matching is regex-heavy, so derive it with the stream-list cache
    /// instead of from SwiftUI card initializers during focus updates.
    @State private var streamCardPresentations: [String: TvStreamCardPresentation] = [:]
    @State private var streamBadgeSettingsRevision: UInt64 = 0
    // A single focus state for the whole picker (filter chips + stream cards),
    // keyed by string. Filter chips use the "filter::" prefix; stream cards use
    // their natural id. One shared state makes programmatic focus moves reliable
    // and lets us seed focus on appear so the picker is never in limbo.
    @FocusState private var focusedItem: String?
    /// Whether focus has been handed to a stream card yet. The picker usually
    /// mounts while discovery is still running, so the first seed can only land
    /// on the All chip; this drives the hand-off once results exist, once.
    @State private var didSeedStreamFocus = false
    @State private var restoredSourceFocusID: String?
    /// The source row that last held focus. Add-ons answer one after another,
    /// and each answer re-sorts the list; focus goes back to this row and not
    /// to whichever source is first now.
    @State private var lastFocusedSourceRowID: String?
    /// Bumped to scroll the restored row back into view when its id has not
    /// changed since the last restore.
    @State private var sourceFocusScrollRequest = 0
    @State private var pickerProfileID: String?
    @State private var lastPlayedSourceMatch: LastManualSourceStore.Match?
    @State private var lastPlayedSourceStream: NuvioStream?
    @State private var lastPlayedSourceRowFocusID: String?
    @State private var lastPlayedSourceIndex: Int?
    @State private var pickerIsVisible = false
    @State private var streamBadgeSettings = StreamBadgeSettingsStore.snapshot
    @State private var isRefreshing = false
    @State private var refreshTask: Task<Void, Never>?
    @State private var unavailableAlertMessage: String?
    @State private var episodeRatings: [NuvioExternalRating] = []
    @State private var isFillerEpisode = false
    @State private var isRecapEpisode = false
    /// Part of the ratings task's identity, which every focus move evaluates again.
    @State private var episodeVideosSignature = EpisodeVideosSignatureMemo()
    @State private var ratingOrderRevision: UInt64 = 0
    @State private var showingP2PConsent = false
    @State private var pendingTorrentSelection: (stream: NuvioStream, player: ExternalPlayer?)? = nil
    /// The list's Usenet streams, rebuilt with the list; cards observe the checker
    /// themselves (`TvUsenetAvailabilityReader`), so this view does not.
    @State private var usenetRows = StreamPickerUsenetRows.empty
    @State private var usenetOrderRevision = UsenetAvailabilityChecker.shared.orderRevision
    /// True when background results that would insert or reorder rows above the focused
    /// stream are held back until focus leaves the list (or the user filters/sorts/refreshes).
    @State private var hasPendingListUpdate = false
    /// The list with them, for the phone, where nothing slides from under a focus.
    @State private var heldStreams: [NuvioStream] = []
    @State private var heldRowFocusIDs: [String] = []
    /// Count of newly arrived rows waiting above the focused stream (0 if only reordered).
    @State private var pendingAboveCount = 0
    /// Monotonic uptime deadline until which a direct Select on a stream card is ignored
    /// after the list moves underneath the viewer.
    @State private var listMovedGuardUntil: TimeInterval?
    /// The cards' actions go through this, so a card that skips redrawing still reaches
    /// the list's current `select` (`TvStreamCard` is Equatable).
    @State private var cardActions = TvStreamCardActions()
    @State private var cachedOnlyHidAllStreams = false
    /// Whether torrents can be downloaded.
    @State private var hasDebrid = false
    @State private var hasP2P = false


    private let filterAllKey = "filter::all"
    private let sortKey = "filter::sort"
    private let refreshKey = "filter::refresh"
    private let showAllCacheKey = "empty::showAllCache"
    private let addonSettingsKey = "empty::addonSettings"
    @State private var showingAddonSettings = false

    private func filterKey(_ addonId: String) -> String { "filter::\(addonId)" }

    private var offersAddonSettings: Bool {
        StreamPickerListBuilder.offersAddonSettings(emptyReason: emptyReason)
    }

    private var effectiveCachedOnly: Bool {
        SmartPlaybackSelector.effectiveCachedOnly(cachedOnly, contentType: meta.type)
    }

    private var episodeTarget: StreamEpisodeTarget? {
        episode.map {
            StreamEpisodeTarget(season: $0.season, episode: $0.episode, allowsMismatch: !meta.isAnime)
        }
    }

    private var showsCachedOnlyFilter: Bool {
        StreamPickerListBuilder.showsCachedOnlyFilter(
            debridEnabled: DebridResolver(store: ProfileSettings.current).isEnabled,
            cachedOnlyPreference: cachedOnly,
            contentType: meta.type
        )
    }

    private var effectivePreferAV1Sources: Bool {
        AppleTVCapability.current.shouldPreferAV1Sources(preferenceOverride: preferAV1Sources)
    }

    /// Inputs that may change the visible stream list (not focus).
    private var listCacheKey: StreamPickerListCacheKey {
        StreamPickerListBuilder.cacheKey(
            revision: streamsRevision,
            selectedAddonId: selectedAddonId,
            sortOption: pickerSortOption,
            includeDebrid: includeDebrid,
            cachedOnly: effectiveCachedOnly,
            preserveAddonStreams: preserveAddonOrder,
            episodeTarget: episodeTarget,
            preferAV1Sources: effectivePreferAV1Sources,
            usenetOrder: usenetOrderRevision,
            usenetPlayedFirst: UsenetSettings.playedFirst()
        )
    }

    private var streamListStyle: StreamListStyle {
        StreamListStyle(
            textScale: streamListTextScale,
            cardSize: streamListCardSize,
            width: streamListWidth,
            nameLines: streamListNameLines,
            descriptionLines: streamListDescriptionLines,
            episodeHeader: streamListEpisodeHeader,
            expandFocused: streamListExpandFocused,
            hideFileSize: streamListHideFileSize,
            hideAddonName: streamListHideAddonName,
            hideTitle: streamListHideTitle,
            hideDescription: streamListHideDescription,
            symbolIcons: streamListSymbolIcons,
            showFilterCounts: streamListFilterCounts,
            titleSize: streamListTitleSize,
            titleWeight: streamListTitleWeight,
            detailSize: streamListDetailSize,
            badgeSize: streamListBadgeSize,
            logoSize: streamListLogoSize,
            spacing: streamListSpacing,
            height: streamListHeight,
            badgeSpacing: streamListBadgeSpacing
        )
    }

    private var streamCardPresentationCacheKey: TvStreamCardPresentationCacheKey {
        TvStreamCardPresentationCacheKey(
            listKey: displayedStreamsCacheKey,
            badgeSettingsRevision: streamBadgeSettingsRevision,
            visibleLimit: visibleStreamLimit,
            lastPlayedRowFocusID: lastPlayedSourceRowFocusID,
            heldRowFocusIDs: hasPendingListUpdate && PhoneRemote.shared.isOn ? heldRowFocusIDs : []
        )
    }

    var body: some View {
        GeometryReader { proxy in
            // Keep the picker anchored to a stable top inset. A centered stack
            // can be displaced when tvOS gives the full-screen cover an
            // oversized height while its focus hierarchy is settling; that
            // leaves the filters and the first stream card below the viewport.
            let canvasWidth = min(proxy.size.width, 1_920)
            let canvasHeight = min(proxy.size.height, 1_080)
            let layout = streamListStyle.layout(width: canvasWidth, height: canvasHeight)
            let summaryWidth = layout.summaryWidth
            let panelWidth = layout.panelWidth
            let panelHeight = layout.panelHeight
            let panelStackHeight = layout.stackHeight
            let panelCenterY = canvasHeight / 2
            let panelTopY = panelCenterY - panelStackHeight / 2
            let streamBoxCenterY = panelTopY + panelStackHeight - panelHeight / 2

            ZStack {
                TvDetailsBackdrop(meta: meta)
                Color.black.opacity(0.55).ignoresSafeArea()

                // The summary and picker are independent layers. Their former
                // shared HStack let the summary's async logo/intrinsic height
                // move the picker during tvOS focus layout.
                if layout.showsSummary {
                    leftSummary(width: summaryWidth)
                        .frame(width: summaryWidth, alignment: .center)
                        .position(
                            x: 96 + summaryWidth / 2,
                            y: streamBoxCenterY
                        )
                }

                VStack(alignment: .leading, spacing: layout.stackSpacing) {
                    filterRow
                        // A horizontal ScrollView has no intrinsic cross-axis
                        // size, so constrain it independently of focus changes.
                        .frame(height: StreamListStyle.filterRowHeight)

                    if layout.showsHeader {
                        episodeHeader
                            .frame(height: StreamListStyle.headerHeight)
                    }

                    streamPanel
                        .frame(
                            width: panelWidth,
                            height: panelHeight
                        )
                }
                .frame(width: panelWidth, height: panelStackHeight, alignment: .top)
                .position(
                    x: canvasWidth - 64 - panelWidth / 2,
                    y: panelCenterY
                )
            }
            // The picker mounts before discovery finishes, so this seed usually
            // lands on the All chip; seedStreamFocusIfNeeded hands focus to the
            // first card once results exist.
            .onAppear {
                refreshSpoilerEvidence()
                hasDebrid = DebridResolver(store: ProfileSettings.current).isEnabled
                hasP2P = TorrentSettings.isEnabled()
                pickerIsVisible = true
                pickerProfileID = ProfileSettings.activeProfileID
                refreshDisplayedStreamsIfNeeded()
                seedInitialFocus()
                if let message = availabilityMessage {
                    unavailableAlertMessage = message
                    availabilityMessage = nil
                }
            }
            // Progressive add-on results, filter chips, sort, and debrid toggle
            // all flow through this cache key. Focus is excluded.
            .onChange(of: listCacheKey) { _, _ in
                // The last downloaded file was deleted, and its filter went with it.
                if selectedAddonId == StreamsRepository.downloadsGroupID, !isLoading,
                   !groups.contains(where: { $0.addonId == selectedAddonId }) { selectedAddonId = nil }
                refreshDisplayedStreamsIfNeeded()
                seedStreamFocusIfNeeded()
            }
            .onChange(of: revealNextEpisodeSpoilers) { _, _ in
                refreshSpoilerEvidence()
            }
            .onChange(of: isLoading) { _, loading in
                if !loading {
                    seedStreamFocusIfNeeded()
                    withAnimation(.easeInOut(duration: 0.25)) {
                        isRefreshing = false
                    }
                }
            }
            // The focus engine can still reject the seed after grabFocus reads
            // back its own write and stops retrying — e.g. the panel's loading
            // spinner keeps real focus while it fades out, then its removal
            // makes the engine re-resolve and write nil into this binding,
            // visibly un-highlighting the first card. If focus evaporates while
            // the picker is up, grab it again — but only if it's *still* gone
            // after a beat. A fast scroll blips `focusedItem` to nil between
            // cards before landing on the next one; re-seeding on that blip
            // snaps focus back to the first stream (the reported bug), so we
            // debounce and bail when focus has already landed somewhere.
            .onChange(of: focusedItem) { _, newValue in
                if let newValue, newValue != filterAllKey, !didSeedStreamFocus {
                    didSeedStreamFocus = true
                }
                if let newValue, activePickerRowFocusIDs.contains(newValue) {
                    lastFocusedSourceRowID = newValue
                }
                if let newValue, newValue.hasPrefix("filter::"), hasPendingListUpdate {
                    flushPendingListUpdate()
                }
                // Focusing a source must not request its URL: even a small
                // range probe can cause an add-on to add or download a release.
                guard newValue == nil else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    if focusedItem == nil, !DownloadCorner.hasFocus, !RemoteBackGuard.isMenuFocused {
                        seedInitialFocus()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: StreamBadgeSettingsStore.changedNotification).receive(on: RunLoop.main)) { _ in
                streamCardPresentations.removeAll(keepingCapacity: true)
                streamBadgeSettings = StreamBadgeSettingsStore.snapshot
                streamBadgeSettingsRevision &+= 1
            }
        .onReceive(NotificationCenter.default.publisher(for: WatchedStore.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshSpoilerEvidence()
        }
        .onReceive(NotificationCenter.default.publisher(for: AniListAccount.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshSpoilerEvidence()
        }
        .onReceive(NotificationCenter.default.publisher(for: WatchProgressLedger.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshSpoilerEvidence(refreshCompletedLedgerEvidence: true)
        }
            .onDisappear {
                pickerIsVisible = false
            }
            .onExitCommand(perform: onDismiss)
        }
        .background(Color.black.ignoresSafeArea())
        .modifier(PhoneSources(
            title: [meta.name, episode.map { "S\($0.season) E\($0.episode)" }].compactMap { $0 }.joined(separator: " · "),
            streams: hasPendingListUpdate ? heldStreams : activePickerStreams, isLoading: isLoading, pick: { [cardActions] in cardActions.pick($0) },
            look: phoneLook, list: { [cardActions] in cardActions.list() }, isBehindVideo: isBehindVideo
        ))
        .onReceive(NotificationCenter.default.publisher(for: AddonRatingsService.ratingOrderChangedNotification).receive(on: RunLoop.main)) { _ in
            ratingOrderRevision &+= 1
        }
        .onReceive(UsenetAvailabilityChecker.shared.$orderRevision.removeDuplicates()) { revision in
            guard revision != usenetOrderRevision else { return }
            usenetOrderRevision = revision
            refreshDisplayedStreamsIfNeeded()
        }
        .task(id: "\(episode?.id ?? "")-\(showFillerTags)-\(showRecapTags)-\(episodeVideosSignature.signature(for: meta.videos))") {
            guard let episode else {
                episodeRatings = []
                isFillerEpisode = false
                isRecapEpisode = false
                return
            }
            let episodeId = meta.canonicalEpisodeStreamId(for: episode)
            let ratings = await AddonRatingsService.fetchRatingsForEpisode(episodeId: episodeId, seriesVideos: meta.videos)
            episodeRatings = ratings
            if meta.isAnime && (showFillerTags || showRecapTags) {
                let flags = await MALEpisodeRatings.episodeFlags(forEpisodeIDs: [episodeId], ignoreSettings: true)
                isFillerEpisode = showFillerTags && flags.filler.contains(episodeId)
                isRecapEpisode = showRecapTags && flags.recap.contains(episodeId)
            } else {
                isFillerEpisode = false
                isRecapEpisode = false
            }
        }
        .task(id: streamCardPresentationCacheKey, priority: .utility) {
            await rebuildStreamCardPresentations()
        }
        // Usenet streams listed: their first server gets a few connections ahead, so the one
        // played skips connecting and logging in (UsenetEngineManager.connectAhead).
        .task(id: firstUsenetStreamSpec?.url) {
            guard let spec = firstUsenetStreamSpec else { return }
            UsenetEngineManager.shared.connectAhead(for: spec)
        }
        .alert(
            L10n.string("details_source_unavailable", fallback: "Source unavailable"),
            isPresented: Binding(
                get: { unavailableAlertMessage != nil && !isBehindVideo },
                set: { if !$0 { unavailableAlertMessage = nil } }
            )
        ) {
            Button(L10n.string("common_ok", fallback: "OK"), role: .cancel) {
                unavailableAlertMessage = nil
            }
        } message: {
            Text(unavailableAlertMessage ?? "")
        }
        .alert(
            L10n.string("tvos_settings_p2p_consent_title", fallback: "P2P Torrent Streaming"),
            isPresented: Binding(get: { showingP2PConsent && !isBehindVideo }, set: { showingP2PConsent = $0 })
        ) {
            Button(L10n.string("tvos_settings_p2p_consent_enable", fallback: "Enable P2P")) {
                TorrentSettings.setConsentAccepted(true)
                TorrentSettings.setEnabled(true)
                if let pending = pendingTorrentSelection {
                    pendingTorrentSelection = nil
                    onSelect(pending.stream, pending.player)
                }
            }
            Button(L10n.string("tvos_settings_p2p_consent_cancel", fallback: "Cancel"), role: .cancel) {
                pendingTorrentSelection = nil
            }
        } message: {
            let consent = L10n.string(
                "tvos_settings_p2p_consent_message",
                fallback: "P2P connects directly to other peers. Your public IP address may be visible to them, and your device may upload data. Enable this only for content you have the legal right to access."
            )
            let missingKey = DebridResolver(store: ProfileSettings.current).missingKeyMessage
            Text([missingKey, consent].compactMap { $0 }.joined(separator: "\n\n"))
        }
        // Back from the add-on settings closes the picker too: the next Play looks for sources again.
        .fullScreenCover(isPresented: $showingAddonSettings, onDismiss: onDismiss) {
            AddonsSettingsCover()
                .defaultAppStorage(ProfileSettings.current)
        }
    }

    /// Rendering always uses the cached list. A progressive source revision may
    /// leave it one SwiftUI update behind while `onChange` refreshes the cache,
    /// which is preferable to repeating the full filter pass during body layout.
    private var activeDisplayedStreams: [NuvioStream] {
        displayedStreams
    }

    private var recommendationStreams: [NuvioStream] {
        guard let episodeTarget else { return activeDisplayedStreams }
        let confirmed = activeDisplayedStreams.filter { episodeTarget.match(for: $0) == .confirmed }
        if !confirmed.isEmpty { return confirmed }
        return activeDisplayedStreams.filter { episodeTarget.match(for: $0) == .unknown }
    }

    /// The deterministic last-played row leads ordinary cards. Recommendation
    /// cards continue to use the original sorted list so history does not change
    /// their selection.
    private var activePickerStreams: [NuvioStream] {
        promotedDisplayedStreams
    }

    private var activePickerRowFocusIDs: [String] {
        promotedDisplayedStreamRowFocusIDs
    }

    private var activePickerRowsWithFocusIDs: [TvStreamPickerRow] {
        zip(activePickerStreams, activePickerRowFocusIDs).map { stream, focusID in
            TvStreamPickerRow(stream: stream, focusID: focusID)
        }
    }

    /// Recommended mode renders the last-played source above its recommendation
    /// cards. Remove that exact row from ordinary rows while preserving focus IDs
    /// for other copies of the same source from different add-ons.
    private var activeSourceRowsWithFocusIDs: [TvStreamPickerRow] {
        let rows = activePickerRowsWithFocusIDs
        guard let pinnedLastPlayedRowFocusID else { return rows }
        return rows.filter { $0.focusID != pinnedLastPlayedRowFocusID }
    }

    private var activeSourceRows: [NuvioStream] {
        activeSourceRowsWithFocusIDs.map(\.stream)
    }

    private var pinnedLastPlayedRowFocusID: String? {
        StreamPickerListBuilder.pinnedRowFocusID(
            lastPlayedSourceRowFocusID, sortOption: pickerSortOption, enabled: promoteLastPlayedSource
        )
    }

    /// The first Usenet streams the list shows (the selected add-on's, or all), checked on
    /// the servers by themselves (Settings → Usenet → Check Availability on Usenet); none
    /// while that is off.
    private var usenetStreamsToCheck: [NuvioStream] {
        usenetRows.streamsToCheck(autoCheckCount: UsenetSettings.autoCheckCount())
    }

    /// The first Usenet stream of the list, for `UsenetEngineManager.connectAhead`.
    private var firstUsenetStreamSpec: UsenetStreamSpec? {
        usenetRows.firstSpec
    }

    /// Recomputes `usenetRows` from the rows just built; call after the promoted lists
    /// and the last-played row change.
    private func refreshUsenetRows() {
        let rows = StreamPickerUsenetRows(
            pickerStreams: activePickerStreams,
            pickerRowFocusIDs: activePickerRowFocusIDs,
            sourceRows: activeSourceRows
        )
        // Only when it changed: the "nothing changed" path runs on appear and on focus seeds.
        if rows != usenetRows { usenetRows = rows }
    }

    private var activeSourceRowFocusIDs: [String] {
        activeSourceRowsWithFocusIDs.map(\.focusID)
    }

    private func loadMoreStreams() {
        guard visibleStreamLimit < activeSourceRows.count else { return }
        visibleStreamLimit = min(
            visibleStreamLimit + StreamPickerListBuilder.defaultPageSize,
            activeSourceRows.count
        )
    }

    private func armListMovedClickGuard() {
        let now = ProcessInfo.processInfo.systemUptime
        listMovedGuardUntil = max(
            listMovedGuardUntil ?? now,
            now + StreamPickerListBuilder.listMovedClickGuardDuration
        )
    }

    private func isSelectionGuarded() -> Bool {
        StreamPickerListBuilder.shouldIgnoreSelection(
            now: ProcessInfo.processInfo.systemUptime,
            guardedUntil: listMovedGuardUntil
        )
    }

    private func currentAnchorRowID(in rowIDs: [String]) -> String? {
        if let focusedItem {
            return rowIDs.contains(focusedItem) ? focusedItem : nil
        }
        if didSeedStreamFocus, let lastFocusedSourceRowID, rowIDs.contains(lastFocusedSourceRowID) {
            return lastFocusedSourceRowID
        }
        return nil
    }

    private func flushPendingListUpdate() {
        hasPendingListUpdate = false
        pendingAboveCount = 0
        refreshDisplayedStreamsIfNeeded(allowHold: false)
    }

    private func select(_ stream: NuvioStream, player: ExternalPlayer?, onPhone: Bool = false) {
        if player == nil, !onPhone, isSelectionGuarded() {
            return
        }
        guard let reason = stream.unavailabilityReason else {
            let hasDebrid = DebridResolver(store: ProfileSettings.current).isEnabled
            let hasP2P = TorrentSettings.isEnabled()
            if stream.isTorrentStream && !hasDebrid && !hasP2P {
                pendingTorrentSelection = (stream, player)
                showingP2PConsent = true
                return
            }
            onSelect(stream, player)
            return
        }
        unavailableAlertMessage = reason
    }

    /// Rebuilds the cached list only when derivation inputs actually change.
    private func refreshDisplayedStreamsIfNeeded(allowHold: Bool = true) {
        let key = listCacheKey
        guard key != displayedStreamsCacheKey else {
            hasPendingListUpdate = false
            pendingAboveCount = 0
            let lastPlayed = resolveLastPlayedSourceMatch(in: displayedStreams, rowFocusIDs: displayedStreamRowFocusIDs)
            let candidatePromotedStreams = StreamPickerListBuilder.promotingPlayableSource(
                at: lastPlayed.index,
                in: displayedStreams,
                enabled: promoteLastPlayedSource
            )
            let candidatePromotedRowFocusIDs = StreamPickerListBuilder.promotingRowFocusIDs(
                at: lastPlayed.index,
                in: displayedStreamRowFocusIDs,
                enabled: promoteLastPlayedSource
            )
            if allowHold,
               let anchorID = currentAnchorRowID(in: activePickerRowFocusIDs),
               case .changedAboveAnchor(let newAboveCount) = StreamPickerListBuilder.anchorChange(
                   from: activePickerRowFocusIDs,
                   to: candidatePromotedRowFocusIDs,
                   anchorID: anchorID
               ) {
                hasPendingListUpdate = true
                heldStreams = candidatePromotedStreams
                heldRowFocusIDs = candidatePromotedRowFocusIDs
                pendingAboveCount = newAboveCount
                return
            }
            applyLastPlayedSourceMatch(lastPlayed)
            promotedDisplayedStreams = candidatePromotedStreams
            promotedDisplayedStreamRowFocusIDs = candidatePromotedRowFocusIDs
            refreshUsenetRows()
            return
        }
        // The row the viewer is on, and where it is, for a release found incomplete under it.
        let rowIDsBefore = activeSourceRowFocusIDs
        let pickerRowIDsBefore = activePickerRowFocusIDs
        let focusedBefore = focusedItem
        let focusedIndexBefore = focusedBefore.flatMap { id in rowIDsBefore.firstIndex(of: id) }
        // Usenet releases known incomplete after their add-on's other streams (and, with Played
        // Releases First, ones that played before them).
        let refreshedStreams = UsenetAvailabilityChecker.shared.ordered(
            StreamPickerListBuilder.displayedStreams(
                streams: streams,
                groups: groups,
                selectedAddonId: selectedAddonId,
                sortOption: pickerSortOption,
                includeDebrid: includeDebrid,
                cachedOnly: effectiveCachedOnly,
                preserveAddonStreams: preserveAddonOrder,
                includeUnknownCacheStatus: true,
                episodeTarget: episodeTarget,
                preferAV1Sources: effectivePreferAV1Sources
            ),
            playedFirst: key.usenetPlayedFirst
        )
        let sourceStreams = StreamPickerListBuilder.sourceStreams(
            streams: streams,
            groups: groups,
            selectedAddonId: selectedAddonId
        )
        let refreshedRowFocusIDs = StreamPickerListBuilder.rowFocusIDs(
            for: refreshedStreams,
            inSourceOrder: sourceStreams
        )
        let candidateLastPlayed = resolveLastPlayedSourceMatch(in: refreshedStreams, rowFocusIDs: refreshedRowFocusIDs)
        let candidatePromotedStreams = StreamPickerListBuilder.promotingPlayableSource(
            at: candidateLastPlayed.index,
            in: refreshedStreams,
            enabled: promoteLastPlayedSource
        )
        let candidatePromotedRowFocusIDs = StreamPickerListBuilder.promotingRowFocusIDs(
            at: candidateLastPlayed.index,
            in: refreshedRowFocusIDs,
            enabled: promoteLastPlayedSource
        )
        let candidateSourceRowsWithIDs: [TvStreamPickerRow] = {
            let rows = zip(candidatePromotedStreams, candidatePromotedRowFocusIDs).map {
                TvStreamPickerRow(stream: $0, focusID: $1)
            }
            guard let candidateLastPlayedFocusID = StreamPickerListBuilder.pinnedRowFocusID(
                candidateLastPlayed.rowFocusID, sortOption: pickerSortOption, enabled: promoteLastPlayedSource
            ) else { return rows }
            return rows.filter { $0.focusID != candidateLastPlayedFocusID }
        }()
        let candidateSourceRowIDs = candidateSourceRowsWithIDs.map(\.focusID)
        let isBackgroundUpdate = StreamPickerListBuilder.isBackgroundListUpdate(
            from: displayedStreamsCacheKey,
            to: key
        )
        let incompleteReplacement = StreamPickerListBuilder.rowTakingPlace(
            of: focusedBefore,
            wasAt: focusedIndexBefore,
            in: candidateSourceRowIDs,
            isIncomplete: { id in
                candidateSourceRowsWithIDs.first(where: { $0.focusID == id }).map {
                    UsenetAvailabilityChecker.shared.isIncomplete($0.stream)
                } ?? false
            }
        )
        let anchorID = currentAnchorRowID(in: pickerRowIDsBefore)
        let anchorChange = StreamPickerListBuilder.anchorChange(
            from: pickerRowIDsBefore,
            to: candidatePromotedRowFocusIDs,
            anchorID: anchorID
        )
        // Hold background arrivals that would insert or reorder rows above the focused stream,
        // keeping the focused card still. Let the incomplete-Usenet swap (#872) proceed.
        if allowHold,
           isBackgroundUpdate,
           incompleteReplacement == nil,
           case .changedAboveAnchor(let newAboveCount) = anchorChange {
            hasPendingListUpdate = true
            heldStreams = candidatePromotedStreams
            heldRowFocusIDs = candidatePromotedRowFocusIDs
            pendingAboveCount = newAboveCount
            return
        }
        hasPendingListUpdate = false
        pendingAboveCount = 0
        displayedStreams = refreshedStreams
        cachedOnlyHidAllStreams = StreamPickerListBuilder.cachedOnlyFilteredOutAllStreams(
            streams: streams,
            groups: groups,
            selectedAddonId: selectedAddonId,
            includeDebrid: includeDebrid,
            cachedOnly: effectiveCachedOnly,
            preserveAddonStreams: preserveAddonOrder,
            includeUnknownCacheStatus: true,
            displayedCount: refreshedStreams.count
        )
        displayedStreamRowFocusIDs = refreshedRowFocusIDs
        displayedStreamsCacheKey = key
        applyLastPlayedSourceMatch(candidateLastPlayed)
        promotedDisplayedStreams = candidatePromotedStreams
        promotedDisplayedStreamRowFocusIDs = candidatePromotedRowFocusIDs
        refreshUsenetRows()
        let rowIDs = activeSourceRowFocusIDs
        if let incompleteReplacement {
            armListMovedClickGuard()
            lastFocusedSourceRowID = incompleteReplacement
            grabFocus(incompleteReplacement, attempt: 0)
        } else if isBackgroundUpdate, case .changedAboveAnchor = anchorChange {
            armListMovedClickGuard()
        }
        // Keep the row the viewer is on inside the rendered page. While focus
        // is in flight after a rebuild, that is the row that last held it.
        let focusedIndex = focusedItem.flatMap { id in rowIDs.firstIndex(of: id) }
            ?? lastFocusedSourceRowID.flatMap { id in rowIDs.firstIndex(of: id) }
        visibleStreamLimit = max(StreamPickerListBuilder.defaultPageSize, (focusedIndex ?? -1) + 1)
    }

    private struct ResolvedLastPlayedSource {
        let match: LastManualSourceStore.Match?
        let stream: NuvioStream?
        let rowFocusID: String?
        let index: Int?

        static let none = ResolvedLastPlayedSource(match: nil, stream: nil, rowFocusID: nil, index: nil)
    }

    private func applyLastPlayedSourceMatch(_ resolved: ResolvedLastPlayedSource) {
        lastPlayedSourceMatch = resolved.match
        lastPlayedSourceStream = resolved.stream
        lastPlayedSourceIndex = resolved.index
        lastPlayedSourceRowFocusID = resolved.rowFocusID
    }

    private func resolveLastPlayedSourceMatch(in streams: [NuvioStream], rowFocusIDs: [String]) -> ResolvedLastPlayedSource {
        guard let scope = rememberedSourceScope else {
            return .none
        }
        let playableIndices = streams.indices.filter {
            !streams[$0].isNotPlayable && streams[$0].unavailabilityReason == nil
        }
        let eligibleIndices: [Int]
        if let episodeTarget {
            var confirmed: [Int] = []
            var unknown: [Int] = []
            for index in playableIndices {
                switch episodeTarget.match(for: streams[index]) {
                case .confirmed:
                    confirmed.append(index)
                case .unknown:
                    unknown.append(index)
                case .mismatch:
                    break
                }
            }
            eligibleIndices = !confirmed.isEmpty ? confirmed : unknown
        } else {
            eligibleIndices = playableIndices
        }
        let playableStreams = eligibleIndices.map { streams[$0] }
        guard let match = LastManualSourceStore.lastPlayedMatch(
            in: StreamPickerListBuilder.uniquePlayableSourceIDs(in: playableStreams), profileID: scope.profileID,
            metaID: meta.id, type: LastManualSourceStore.contentType(for: meta),
            season: scope.season, episode: scope.episode
        ), let index = eligibleIndices.first(where: { streams[$0].id == match.sourceID }),
           rowFocusIDs.indices.contains(index) else {
            return .none
        }
        return ResolvedLastPlayedSource(
            match: match,
            stream: streams[index],
            rowFocusID: rowFocusIDs[index],
            index: index
        )
    }

    @MainActor
    private func rebuildStreamCardPresentations() async {
        let cacheKey = streamCardPresentationCacheKey
        // The phone shows at once what this list holds back while a card is focused.
        let held = hasPendingListUpdate && PhoneRemote.shared.isOn
        let pickerStreams = held ? heldStreams : activePickerStreams
        let pickerRowFocusIDs = held ? heldRowFocusIDs : activePickerRowFocusIDs
        let maxNeeded = min(visibleStreamLimit + StreamPickerListBuilder.defaultPageSize, pickerStreams.count)
        let streamsToBuild = Array(pickerStreams.prefix(maxNeeded))
        let settings = streamBadgeSettings
        let missingIndices = streamsToBuild.indices.filter { index in
            streamCardPresentations[pickerRowFocusIDs[index]] == nil
        }
        guard !missingIndices.isEmpty else { return }

        // Preserve completed cards as add-ons publish progressively. Larger
        // batches reduce whole-overlay SwiftUI invalidations while still giving
        // cancellation a chance between chunks when a new revision arrives.
        // The first batch is the cards on screen, so their badges come first.
        var startIndex = 0
        var batchSize = 6
        while startIndex < missingIndices.count {
            defer {
                startIndex = min(startIndex + batchSize, missingIndices.count)
                batchSize = 16
            }
            guard !Task.isCancelled else { return }
            let endIndex = min(startIndex + batchSize, missingIndices.count)
            let batchIndices = Array(missingIndices[startIndex..<endIndex])
            let batch = batchIndices.map { streamsToBuild[$0] }
            let batchFocusIDs = batchIndices.map { pickerRowFocusIDs[$0] }
            let batchPresentations = await TvStreamCardPresentationBuilder.shared.build(
                streams: batch,
                rowFocusIDs: batchFocusIDs,
                settings: settings
            )
            guard !Task.isCancelled,
                  cacheKey == streamCardPresentationCacheKey else { return }
            var updatedPresentations = streamCardPresentations
            updatedPresentations.merge(batchPresentations) { _, new in new }
            streamCardPresentations = updatedPresentations
        }
    }

    /// The logo and the episode above the list, when the list takes the whole width.
    private var episodeHeader: some View {
        HStack(alignment: .center, spacing: 36) {
            TvDetailsLogo(meta: meta, alignment: .leading, width: 420, height: 96)

            Rectangle()
                .fill(Color.white.opacity(0.22))
                .frame(width: 2, height: 72)

            VStack(alignment: .leading, spacing: 8) {
                if let episode {
                    let title = revealedEpisodeTitle(for: episode) ?? ""
                    (Text(L10n.format("details_season_episode", fallback: "Season %1$d · Episode %2$d", episode.season, episode.episode))
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundColor(.white)
                    + Text(title.isEmpty ? "" : "  ·  " + title)
                        .font(.system(size: 34, weight: .regular))
                        .foregroundColor(.white.opacity(0.75)))
                        .lineLimit(1)
                }

                if !summaryItems.isEmpty {
                    Text(summaryItems.joined(separator: "  •  "))
                        .font(.system(size: 24, weight: .medium))
                        .foregroundColor(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func leftSummary(width: CGFloat) -> some View {
        let contentWidth = min(560, width)
        return VStack(alignment: .center, spacing: 30) {
            TvDetailsLogo(meta: meta, alignment: .center, width: contentWidth)

            if let episode {
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        Text(AniListMetaBuilder.episodeHeading(episode))
                            .font(.system(size: 36, weight: .semibold))
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)

                        if showFillerTags && isFillerEpisode {
                            Text(L10n.string("details_episode_filler", fallback: "FILLER"))
                                .font(.system(size: 18, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background {
                                    Capsule()
                                        .fill(Color(red: 0.96, green: 0.62, blue: 0.04).opacity(0.24))
                                }
                                .overlay {
                                    Capsule()
                                        .stroke(Color(red: 1.0, green: 0.78, blue: 0.28).opacity(0.55), lineWidth: 1)
                                }
                        }

                        if showRecapTags && isRecapEpisode {
                            Text(L10n.string("details_episode_recap", fallback: "RECAP"))
                                .font(.system(size: 18, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background {
                                    Capsule()
                                        .fill(Color(red: 0.23, green: 0.51, blue: 0.96).opacity(0.26))
                                }
                                .overlay {
                                    Capsule()
                                        .stroke(Color(red: 0.45, green: 0.68, blue: 1.0).opacity(0.55), lineWidth: 1)
                                }
                        }
                    }

                    Text(displayEpisodeTitle(for: episode))
                        .font(.system(size: 30, weight: .regular))
                        .foregroundColor(.white.opacity(0.7))
                        .lineSpacing(6)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)

                    if !episodeRatingItems.isEmpty {
                        HStack(spacing: 16) {
                            ForEach(episodeRatingItems) { item in
                                HStack(spacing: 6) {
                                    if let iconUrl = item.iconUrl {
                                        CachedRatingIcon(url: iconUrl, fallbackColor: item.color)
                                            .frame(width: 24, height: 24)
                                    } else if let assetName = item.assetName {
                                        Image(assetName)
                                            .resizable()
                                            .scaledToFit()
                                            .frame(height: 22)
                                    } else {
                                        Text(item.displayName)
                                            .font(.system(size: 22, weight: .bold))
                                            .foregroundColor(.white.opacity(0.78))
                                    }

                                    Text(item.valueText)
                                        .font(.system(size: 22, weight: .bold))
                                        .foregroundColor(item.color)
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                .frame(width: contentWidth, alignment: .center)
            } else if !summaryItems.isEmpty {
                Text(summaryItems.joined(separator: "  •  "))
                    .font(.system(size: 34, weight: .medium))
                    .foregroundColor(.white.opacity(0.68))
                    .lineSpacing(8)
                    .multilineTextAlignment(.center)
                    .frame(width: contentWidth, alignment: .center)
            }
        }
    }

    private func refreshSpoilerEvidence(refreshCompletedLedgerEvidence: Bool = false) {
        var ledgerEvidenceChanged = false
        if refreshCompletedLedgerEvidence || !hasCachedCompletedLedgerEvidence
            || !EpisodeSpoilerPolicy.completedLedgerEvidence(completedLedgerEpisodeKeysByContentID, isFor: meta) {
            let latestEvidence = EpisodeSpoilerPolicy.completedLedgerEpisodeKeysByContentID(for: meta)
            ledgerEvidenceChanged = !hasCachedCompletedLedgerEvidence
                || latestEvidence != completedLedgerEpisodeKeysByContentID
            completedLedgerEpisodeKeysByContentID = latestEvidence
            hasCachedCompletedLedgerEvidence = true
        }
        if refreshCompletedLedgerEvidence && hasCachedCompletedLedgerEvidence && !ledgerEvidenceChanged {
            return
        }
        guard meta.isSeries else {
            revealableNextEpisodeKey = nil
            strictWatchedEpisodeKeys = []
            return
        }
        let watchedKeys = EpisodeSpoilerPolicy.watchedEpisodeKeys(
            for: meta,
            in: meta.videos,
            completedLedgerKeysByContentID: completedLedgerEpisodeKeysByContentID
        )
        strictWatchedEpisodeKeys = watchedKeys
        revealableNextEpisodeKey = revealNextEpisodeSpoilers
            ? EpisodeSpoilerPolicy.revealableNextEpisodeKey(
                in: meta.videos,
                watchedEpisodeKeys: watchedKeys
            )
            : nil
    }

    private func displayEpisodeTitle(for episode: NuvioVideo) -> String {
        revealedEpisodeTitle(for: episode)
            ?? L10n.format("calendar_episode_number", fallback: "Episode %d", episode.episode)
    }

    /// The episode's title, or nil while Hide Unwatched Titles hides it. The summary beside
    /// the list and the episode line above it both show this.
    private func revealedEpisodeTitle(for episode: NuvioVideo) -> String? {
        EpisodeSpoilerPolicy.revealedTitle(
            of: episode,
            hidesUnwatchedTitles: hideUnwatchedEpisodeTitles,
            isProtected: shouldApplySpoilerProtection(for: episode)
        )
    }

    private func shouldApplySpoilerProtection(for episode: NuvioVideo) -> Bool {
        let episodeKey = EpisodeSpoilerPolicy.episodeKey(for: episode)
        if strictWatchedEpisodeKeys.contains(episodeKey) { return false }
        if revealNextEpisodeSpoilers && revealableNextEpisodeKey == episodeKey { return false }
        if isEpisodeWatched(episode) { return false }
        if let continueItem = ContinueWatchingStore.item(for: meta) ?? ContinueWatchingStore.item(for: meta.id),
           !continueItem.isUpNextEntry,
           let numbers = continueItem.episodeNumbers,
           numbers.season == episode.season,
           numbers.episode == episode.episode {
            return false
        }
        return true
    }

    private func isEpisodeWatched(_ episode: NuvioVideo) -> Bool {
        let key = "\(episode.season):\(episode.episode)"
        return WatchedStore.catalogWatchedEpisodeKeys(meta: meta).contains(key)
            || WatchedStore.episodeWatchCount(meta: meta, season: episode.season, episode: episode.episode) > 0
    }

    private var episodeRatingItems: [TvEpisodeRatingItem] {
        _ = ratingOrderRevision
        guard let episode else { return [] }
        var items: [TvEpisodeRatingItem] = []

        // Only sources on in Settings → Ratings, as for the hero's ratings.
        for rating in AddonRatingsService.episodeCardRatings(episodeRatings) {
            items.append(TvEpisodeRatingItem(rating))
        }

        if let ratingText = episode.rating?.trimmingCharacters(in: .whitespaces),
           !ratingText.isEmpty,
           let parsed = Double(ratingText),
           parsed.isFinite,
           parsed > 0,
           AddonRatingsService.isHeroRatingSourceEnabled(MdbListDetailsService.providerIMDb),
           !items.contains(where: { AddonRatingsService.normalizedSourceKey($0.source) == "imdb" }) {
            items.append(
                TvEpisodeRatingItem(
                    id: "imdb",
                    source: "imdb",
                    displayName: "IMDb",
                    valueText: ratingText,
                    iconUrl: nil,
                    assetName: "rating_imdb",
                    color: Color(red: 0.96, green: 0.77, blue: 0.22)
                )
            )
        }

        return AddonRatingsService.sortRatings(items, by: { $0.source })
    }

    private static let filterEdgeFade: CGFloat = 56

    /// Sort or the cached-only filter differs from the default, so the
    /// options button shows a dot.
    private var filterOptionsActive: Bool {
        pickerSortOption != .quality || effectiveCachedOnly
    }

    private var filterRow: some View {
        HStack(spacing: 18) {
            // Reload the sources, as the refresh button at the start of the
            // Android TV row does.
            if onRefresh != nil {
                TvStreamIconButton(
                    systemImage: "arrow.clockwise",
                    accessibilityLabel: L10n.string("details_refresh_sources", fallback: "Refresh sources"),
                    showsDot: false,
                    isSpinning: isRefreshing,
                    focusBinding: $focusedItem,
                    focusValue: refreshKey,
                    action: { performRefresh() }
                )
            }

            // The add-on pills scroll across the row. Vertical/edge padding gives
            // the 1.06x focused scale room to draw without the ScrollView
            // clipping it.
            ScrollView(.horizontal, showsIndicators: false) {
                GlassControlsContainer(spacing: 8) {
                    HStack(spacing: 18) {
                        TvStreamFilterButton(
                            title: StreamPickerListBuilder.filterTitle(
                                L10n.string("action_all", fallback: "All"),
                                count: StreamPickerListBuilder.sourceStreams(
                                    streams: streams,
                                    groups: groups,
                                    selectedAddonId: nil
                                ).count,
                                showsCount: streamListFilterCounts
                            ),
                            isSelected: selectedAddonId == nil,
                            focusBinding: $focusedItem,
                            focusValue: filterAllKey,
                            action: { selectedAddonId = nil }
                        )

                        // Preserve configured add-on order from discovery groups.
                        ForEach(filterGroups) { group in
                            TvStreamFilterButton(
                                title: StreamPickerListBuilder.filterTitle(
                                    group.displayName,
                                    count: group.streams.count,
                                    isLoading: group.isLoading,
                                    showsCount: streamListFilterCounts
                                ),
                                isSelected: selectedAddonId == group.addonId,
                                focusBinding: $focusedItem,
                                focusValue: filterKey(group.addonId),
                                action: { selectedAddonId = group.addonId }
                            )
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 12)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Fade an end only while pills are hidden past it, so a pill
            // scrolling away disappears gradually instead of being cut, and the
            // row has no fade at rest when everything fits.
            .onScrollGeometryChange(for: FilterRowEdges.self) { geometry in
                let hasLeftOverflow = geometry.contentOffset.x + geometry.contentInsets.leading > 1
                let hasRightOverflow = geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width + geometry.contentInsets.trailing - 1
                let isRTL = layoutDirection == .rightToLeft
                return FilterRowEdges(
                    leading: isRTL ? hasRightOverflow : hasLeftOverflow,
                    trailing: isRTL ? hasLeftOverflow : hasRightOverflow
                )
            } action: { _, edges in
                filterRowEdges = edges
            }
            .mask(
                HStack(spacing: 0) {
                    LinearGradient(
                        colors: [filterRowEdges.leading ? .clear : .black, .black],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: Self.filterEdgeFade)
                    Color.black
                    LinearGradient(
                        colors: [.black, filterRowEdges.trailing ? .clear : .black],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: Self.filterEdgeFade)
                }
                .animation(.easeOut(duration: 0.2), value: filterRowEdges)
            )

            // Sort and the cached-only filter share one round button pinned
            // to the trailing edge, like the refresh button on Android TV, so
            // the add-on pills keep the rest of the row.
            TvStreamIconButton(
                systemImage: "line.3.horizontal.decrease",
                accessibilityLabel: L10n.string("details_sort_streams_by", fallback: "Sort streams by"),
                showsDot: filterOptionsActive,
                focusBinding: $focusedItem,
                focusValue: sortKey,
                action: { showSortOptions = true }
            )
            .confirmationDialog(
                L10n.string("details_sort_streams_by", fallback: "Sort streams by"),
                isPresented: $showSortOptions,
                titleVisibility: .visible
            ) {
                ForEach(StreamSortOption.allCases.filter { $0 != .recommended }) { option in
                    Button(sortMenuTitle(L10n.optionLabel(option.rawValue), selected: pickerSortOption == option)) {
                        recommendedSort = false
                        sortOption = option
                    }
                }
                Button(sortMenuTitle(
                    L10n.string("stream_sort_recommended", fallback: "Nuvio Recommended"),
                    selected: pickerSortOption == .recommended
                )) { recommendedSort = true }
                if showsCachedOnlyFilter {
                    Button(cachedOnly
                        ? L10n.string("details_all_cache", fallback: "All cache")
                        : L10n.string("details_cached_only", fallback: "Cached only")
                    ) { cachedOnly.toggle() }
                }
            }
        }
        .padding(.vertical, 4)
        .focusSection()
        // Check Availability on Usenet: the first Usenet streams, again as the list changes
        // (streams checked lately, or remembered incomplete, are skipped); each card then
        // shows what was found.
        .task(id: usenetStreamsToCheck.map(\.id)) {
            let streams = usenetStreamsToCheck
            guard !streams.isEmpty else { return }
            UsenetAvailabilityChecker.shared.check(streams)
        }
    }

    /// A Usenet card reads its check through `TvUsenetAvailabilityReader`; any other
    /// card has none and observes nothing.
    @ViewBuilder
    private func withUsenetAvailability<Card: View>(
        of stream: NuvioStream,
        rowFocusID: String,
        @ViewBuilder card: @escaping (UsenetAvailabilityChecker.State?) -> Card
    ) -> some View {
        if usenetRows.rowFocusIDs.contains(rowFocusID) {
            TvUsenetAvailabilityReader(stream: stream, content: card)
        } else {
            card(nil)
        }
    }

    /// What the phone shows besides the streams themselves. Empty while there is no phone to tell.
    private var phoneLook: String {
        guard PhoneRemote.shared.showsStreams else { return "" }
        return [
            selectedAddonId ?? "", pickerSortOption.rawValue, "\(effectiveCachedOnly) \(isRefreshing) \(isResolvingDebrid) \(visibleStreamLimit) \(streamCardPresentations.count)",
            filterGroups.map { "\($0.addonId) \($0.streams.count) \($0.isLoading)" }.joined(separator: ","),
            unavailableAlertMessage ?? "", "\(showingP2PConsent) \(speedVerdicts.count) \(episodeRatings.count) \(isFillerEpisode) \(isRecapEpisode)",
        ].joined(separator: "|")
    }

    /// This list for the phone, which shows the same and works it by the same actions.
    private func phoneList(page: (rows: [TvStreamPickerRow], totalCount: Int), recommended: NuvioStream?, picks: [(NuvioStream, Int)], hasCards: Bool) -> PhoneStreamList {
        let style = streamListStyle, badges = streamBadgeSettings
        func card(_ stream: NuvioStream, _ rowID: String) -> PhoneStreamList.Card {
            let presentation = streamCardPresentations[rowID] ?? TvStreamCardPresentation(pending: badges)
            let availability = usenetRows.rowFocusIDs.contains(rowID) ? UsenetAvailabilityChecker.shared.state(for: stream) : nil
            let lastPlayedAt = lastPlayedSourceRowFocusID == rowID ? lastPlayedSourceMatch?.updatedAt : nil
            let hasOther = !presentation.importedBadges.isEmpty || !presentation.nuvioBadges.isEmpty || presentation.isPending || presentation.showAddonLogo
                || (!style.hideFileSize && presentation.fileSizeLabel != nil) || lastPlayedAt != nil || stream.debridCacheStatusUnavailable == true || availability != nil
            return .init(
                key: rowID, stream: stream, text: style.resolvedCardText(for: stream, hasOtherContent: hasOther), presentation: presentation,
                lastPlayedAt: lastPlayedAt, availability: availability, downloadWay: downloadWay(stream)
            )
        }
        func pick(_ stream: NuvioStream, _ title: String, _ key: String) -> PhoneStreamList.Card {
            var card = card(stream, "recommended::" + key)
            card.pick = title
            card.speed = switch speedVerdicts[stream.id] {
            case .fast: L10n.string("stream_speed_fast", fallback: "⚡ Fast")
            case .slow: L10n.string("stream_speed_slow", fallback: "🐢 Slow")
            case .ok, nil: nil
            }
            return card
        }

        var list = PhoneStreamList()
        list.title = meta.name
        if let episode {
            list.episode = AniListMetaBuilder.episodeHeading(episode)
            list.line = displayEpisodeTitle(for: episode)
            list.ratings = episodeRatingItems.map { ($0.displayName, $0.valueText) }
            if showFillerTags && isFillerEpisode { list.flags.append(L10n.string("details_episode_filler", fallback: "FILLER")) }
            if showRecapTags && isRecapEpisode { list.flags.append(L10n.string("details_episode_recap", fallback: "RECAP")) }
        } else {
            list.line = summaryItems.joined(separator: "  •  ")
        }
        list.head = [
            episode.map { L10n.format("details_season_episode", fallback: "Season %1$d · Episode %2$d", $0.season, $0.episode) } ?? "",
            episode.flatMap { revealedEpisodeTitle(for: $0) } ?? "", summaryItems.joined(separator: "  •  "),
        ]

        let all = StreamPickerListBuilder.sourceStreams(streams: streams, groups: groups, selectedAddonId: nil).count
        list.tabs = [(nil, StreamPickerListBuilder.filterTitle(L10n.string("action_all", fallback: "All"), count: all, showsCount: streamListFilterCounts))] + filterGroups.map {
            ($0.addonId, StreamPickerListBuilder.filterTitle($0.displayName, count: $0.streams.count, isLoading: $0.isLoading, showsCount: streamListFilterCounts))
        }
        list.tab = selectedAddonId
        list.isRefreshing = isRefreshing
        list.orders = StreamSortOption.allCases.filter { $0 != .recommended } + [.recommended]
        list.order = pickerSortOption
        list.cachedOnly = showsCachedOnlyFilter ? cachedOnly : nil
        list.isChanged = filterOptionsActive

        list.style = style
        if pickerSortOption == .recommended, let lastPlayedSourceStream, let lastPlayedSourceRowFocusID {
            list.cards = [card(lastPlayedSourceStream, lastPlayedSourceRowFocusID)]
        }
        let first = list.cards.count
        list.cards += page.rows.map { card($0.stream, $0.focusID) }
        list.total = page.totalCount + first
        if recommended != nil || !picks.isEmpty {
            list.picksNote = selectedAddonId == nil
                ? L10n.string("stream_recommendation_all_addons", fallback: "Among available results from all add-ons")
                : L10n.string("stream_recommendation_selected_addon", fallback: "Among results from the selected add-on")
            list.picksNote += "\n" + L10n.string("stream_recommended_criteria", fallback: "Based on reported resolution, HDR, release, audio, codec, availability and size")
            list.picks = (recommended.map {
                [pick($0, isLoading || selectedGroupIsLoading
                    ? L10n.string("stream_best_overall_so_far", fallback: "Best overall so far")
                    : L10n.string("stream_best_overall", fallback: "Best overall"), "overall")]
            } ?? []) + picks.map { pick($0.0, L10n.format("stream_best_resolution", fallback: "Best %@", $0.1 == 2160 ? "4K" : "\($0.1)p"), "\($0.1)") }
        }
        if isResolvingDebrid {
            list.state = (L10n.string("details_preparing_stream", fallback: "Preparing stream"), nil, true, false)
        } else if !hasCards {
            list.state = isLoading && selectedGroupError == nil
                ? (L10n.string("details_finding_streams", fallback: "Finding streams"), nil, true, false)
                : selectedGroupIsLoading
                    ? (L10n.format("details_checking_addon", fallback: "Checking %@…", selectedGroupName), nil, true, false)
                    : (emptyPanelTitle, emptyPanelDetail, false, cachedOnlyHidAllStreams && selectedGroupError == nil)
        } else if page.totalCount > page.rows.count {
            list.more = L10n.format("details_showing_sources_format", fallback: "Showing %1$d of %2$d sources…", page.rows.count, page.totalCount)
        } else if isLoading {
            list.more = L10n.string("details_checking_more_addons", fallback: "Checking more add-ons…")
        }

        if showingP2PConsent {
            let consent = L10n.string(
                "tvos_settings_p2p_consent_message",
                fallback: "P2P connects directly to other peers. Your public IP address may be visible to them, and your device may upload data. Enable this only for content you have the legal right to access."
            )
            list.question = .init(
                title: L10n.string("tvos_settings_p2p_consent_title", fallback: "P2P Torrent Streaming"),
                text: [DebridResolver(store: ProfileSettings.current).missingKeyMessage, consent].compactMap { $0 }.joined(separator: "\n\n"),
                yes: L10n.string("tvos_settings_p2p_consent_enable", fallback: "Enable P2P"), no: L10n.string("tvos_settings_p2p_consent_cancel", fallback: "Cancel")
            ) { answerP2P($0) }
        } else if let unavailableAlertMessage {
            list.question = .init(
                title: L10n.string("details_source_unavailable", fallback: "Source unavailable"), text: unavailableAlertMessage, yes: L10n.string("common_ok", fallback: "OK")
            ) { _ in self.unavailableAlertMessage = nil }
        }

        list.select = { selectedAddonId = $0 }
        list.sort = { option in
            recommendedSort = option == .recommended
            if option != .recommended { sortOption = option }
        }
        list.toggleCached = { cachedOnly.toggle() }
        if onRefresh != nil { list.refresh = { performRefresh() } }
        list.grow = { wanted in
            let most = min(wanted, hasPendingListUpdate ? heldStreams.count : activeSourceRows.count)
            if visibleStreamLimit < most { visibleStreamLimit = most }
        }
        list.play = { select($0, player: $1, onPhone: true) }
        list.download = { cardActions.download($0, $1) }
        return list
    }

    private func answerP2P(_ enables: Bool) {
        showingP2PConsent = false
        let pending = pendingTorrentSelection
        pendingTorrentSelection = nil
        guard enables else { return }
        TorrentSettings.setConsentAccepted(true)
        TorrentSettings.setEnabled(true)
        if let pending { onSelect(pending.stream, pending.player) }
    }

    private func sortMenuTitle(_ title: String, selected: Bool) -> String {
        selected ? "\(title) ✓" : title
    }

    private func downloadWay(_ stream: NuvioStream) -> DownloadLink.Way? {
        DownloadLink.way(for: stream, hasDebrid: hasDebrid, hasP2P: hasP2P)
    }

    private var streamPanel: some View {
        cardActions.select = { stream, player in select(stream, player: player) }
        cardActions.pick = { select($0, player: nil, onPhone: true) }
        cardActions.download = { stream, toNAS in DownloadManager.shared.start(stream, meta: meta, episode: episode, toNAS: toNAS) }
        let actions = cardActions
        // Resolve once per panel body — focus changes hit the cache path only.
        let style = streamListStyle
        let page = StreamPickerListBuilder.sourceRowsPage(
            streams: activePickerStreams,
            rowFocusIDs: activePickerRowFocusIDs,
            excludedRowFocusID: pinnedLastPlayedRowFocusID,
            limit: visibleStreamLimit,
            makeRow: TvStreamPickerRow.init
        )
        let rowsToShow = page.rows
        let streamsToShow = rowsToShow.map(\.stream)
        let totalCount = page.totalCount
        let badgeSettings = streamBadgeSettings
        let hasMore = totalCount > streamsToShow.count
        let picks = pickerSortOption == .recommended
            ? StreamPickerListBuilder.recommendedByResolution(from: recommendationStreams)
            : []
        // The top recommended sources get a speed verdict from what they report
        // (never by opening them); a slow top pick gives way to the best one
        // that keeps up with its resolution.
        let speedCandidates = pickerSortOption == .recommended
            ? Array(recommendationStreams.lazy.filter {
                !$0.isNotPlayable && $0.unavailabilityReason == nil && StreamPickerListBuilder.resolution(for: $0) > 0
            }.prefix(Self.speedCheckCandidateCount))
            : []
        let recommendedStream = StreamSpeedRanking.overallPick(ranked: speedCandidates, verdicts: speedVerdicts)
        let lastPlayedID = pinnedLastPlayedRowFocusID == nil ? nil : lastPlayedSourceMatch?.sourceID
        let recommendationPicks = picks.filter { pick in
            guard pick.stream.id != recommendedStream?.id else { return false }
            return pick.stream.id != lastPlayedID
        }
        let hasPickerCards = !streamsToShow.isEmpty
            || (pickerSortOption == .recommended && (recommendedStream != nil || lastPlayedSourceStream != nil))
        cardActions.list = {
            phoneList(
                page: hasPendingListUpdate
                    ? StreamPickerListBuilder.sourceRowsPage(
                        streams: heldStreams, rowFocusIDs: heldRowFocusIDs,
                        excludedRowFocusID: pickerSortOption == .recommended ? lastPlayedSourceRowFocusID : nil,
                        limit: visibleStreamLimit, makeRow: TvStreamPickerRow.init
                    )
                    : page,
                recommended: recommendedStream.flatMap { $0.id == lastPlayedID ? nil : $0 },
                picks: recommendationPicks.map { ($0.stream, $0.resolution) }, hasCards: hasPickerCards
            )
        }
        return ZStack {
            if isLoading && !hasPickerCards && selectedGroupError == nil {
                VStack(spacing: 24) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(1.6)

                    Text(L10n.string("details_finding_streams", fallback: "Finding streams"))
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundColor(.white.opacity(0.74))
                }
            } else if !hasPickerCards {
                VStack(spacing: 18) {
                    if selectedGroupIsLoading {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(1.4)
                        Text(L10n.format("details_checking_addon", fallback: "Checking %@…", selectedGroupName))
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundColor(.white.opacity(0.74))
                    } else {
                        Image(systemName: "play.slash")
                            .font(.system(size: 54, weight: .semibold))
                            .foregroundColor(.white.opacity(0.64))

                        Text(emptyPanelTitle)
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundColor(.white.opacity(0.78))
                            .multilineTextAlignment(.center)

                        if let detail = emptyPanelDetail {
                            Text(detail)
                                .font(.system(size: 26, weight: .regular))
                                .foregroundColor(.white.opacity(0.55))
                                .multilineTextAlignment(.center)
                        }

                        if cachedOnlyHidAllStreams && selectedGroupError == nil {
                            TvStreamFilterButton(
                                title: L10n.string("details_all_cache", fallback: "All cache"),
                                isSelected: false,
                                focusBinding: $focusedItem,
                                focusValue: showAllCacheKey,
                                action: { cachedOnly = false }
                            )
                            .padding(.top, 8)
                        }

                        if offersAddonSettings {
                            TvStreamFilterButton(
                                title: L10n.format(
                                    "tvos_settings_manage_feature",
                                    fallback: "Manage %@",
                                    L10n.string("tvos_settings_add_ons", fallback: "Add-ons")
                                ),
                                isSelected: false,
                                focusBinding: $focusedItem,
                                focusValue: addonSettingsKey,
                                action: { showingAddonSettings = true }
                            )
                            .padding(.top, 8)
                        }
                    }
                }
                .padding(.horizontal, 40)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: style.metrics.cardSpacing) {
                            if let lastPlayedRowFocusID = pinnedLastPlayedRowFocusID,
                               let lastPlayedStream = lastPlayedSourceStream,
                               let lastPlayedAt = lastPlayedSourceMatch?.updatedAt {
                                withUsenetAvailability(of: lastPlayedStream, rowFocusID: lastPlayedRowFocusID) { availability in
                                    TvStreamCard(
                                        stream: lastPlayedStream,
                                        presentation: streamCardPresentations[lastPlayedRowFocusID]
                                            ?? TvStreamCardPresentation(pending: badgeSettings),
                                        style: style,
                                        focusID: lastPlayedRowFocusID,
                                        lastPlayedAt: lastPlayedAt,
                                        externalFocus: $focusedItem,
                                        action: { actions.select(lastPlayedStream, nil) },
                                        onSelectPlayer: lastPlayedStream.isDownload ? nil : { player in actions.select(lastPlayedStream, player) },
                                        downloadWay: downloadWay(lastPlayedStream),
                                        onDownload: { actions.download(lastPlayedStream, $0) },
                                        managesDownload: true,
                                        availability: availability
                                    )
                                    .equatable()
                                }
                                .id(lastPlayedRowFocusID)
                            }
                            if recommendedStream != nil || !recommendationPicks.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(selectedAddonId == nil
                                         ? L10n.string("stream_recommendation_all_addons", fallback: "Among available results from all add-ons")
                                         : L10n.string("stream_recommendation_selected_addon", fallback: "Among results from the selected add-on"))
                                        .font(.system(size: 16))
                                        .foregroundColor(.white.opacity(0.65))
                                    if let recommendedStream, recommendedStream.id != lastPlayedID {
                                        TvStreamRecommendationCard(
                                            stream: recommendedStream,
                                            title: isLoading || selectedGroupIsLoading
                                                ? L10n.string("stream_best_overall_so_far", fallback: "Best overall so far")
                                                : L10n.string("stream_best_overall", fallback: "Best overall"),
                                            prominent: true,
                                            speedVerdict: speedVerdicts[recommendedStream.id],
                                            focusBinding: $focusedItem,
                                            focusValue: "recommended::overall",
                                            action: { select(recommendedStream, player: nil) }
                                        )
                                        .id("recommended::overall")
                                    }
                                    Text(L10n.string("stream_recommended_criteria", fallback: "Based on reported resolution, HDR, release, audio, codec, availability and size"))
                                        .font(.system(size: 18))
                                        .foregroundColor(.white.opacity(0.65))
                                    // The overall pick already has its own card; its resolution's card
                                    // would repeat the same source.
                                    ForEach(recommendationPicks.map(\.resolution), id: \.self) { resolution in
                                        if let pick = recommendationPicks.first(where: { $0.resolution == resolution }) {
                                            let resolutionLabel = resolution == 2160 ? "4K" : "\(resolution)p"
                                            TvStreamRecommendationCard(
                                                stream: pick.stream,
                                                title: L10n.format("stream_best_resolution", fallback: "Best %@", resolutionLabel),
                                                prominent: false,
                                                speedVerdict: speedVerdicts[pick.stream.id],
                                                focusBinding: $focusedItem,
                                                focusValue: "recommended::\(resolution)",
                                                action: { select(pick.stream, player: nil) }
                                            )
                                            .id("recommended::\(resolution)")
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .focusSection()
                            }
                            ForEach(rowsToShow) { row in
                                let stream = row.stream
                                let rowFocusID = row.focusID
                                // Focus appearance is owned by the card via local
                                // @FocusState + ExternalFocusBinding so only the
                                // old/new cards pay for outline/scale updates.
                                let lastPlayedAt = lastPlayedSourceRowFocusID == rowFocusID
                                    ? lastPlayedSourceMatch?.updatedAt : nil
                                withUsenetAvailability(of: stream, rowFocusID: rowFocusID) { availability in
                                    TvStreamCard(
                                        stream: stream,
                                        presentation: streamCardPresentations[rowFocusID]
                                            ?? TvStreamCardPresentation(pending: badgeSettings),
                                        style: style,
                                        focusID: rowFocusID,
                                        lastPlayedAt: lastPlayedAt,
                                        externalFocus: $focusedItem,
                                        action: { actions.select(stream, nil) },
                                        onSelectPlayer: stream.isDownload ? nil : { player in actions.select(stream, player) },
                                        downloadWay: downloadWay(stream),
                                        onDownload: { actions.download(stream, $0) },
                                        managesDownload: true,
                                        availability: availability
                                    )
                                    .equatable()
                                }
                                .id(rowFocusID)
                                .onAppear {
                                    if let index = rowsToShow.firstIndex(where: { $0.id == row.id }),
                                       index >= rowsToShow.count - 4, hasMore {
                                        loadMoreStreams()
                                    }
                                }
                            }

                            if hasMore {
                                HStack(spacing: 16) {
                                    ProgressView()
                                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                        .scaleEffect(1.0)
                                    Text(L10n.format("details_showing_sources_format", fallback: "Showing %1$d of %2$d sources…", streamsToShow.count, totalCount))
                                        .font(.system(size: 24, weight: .medium))
                                        .foregroundColor(.white.opacity(0.60))
                                }
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 12)
                                .padding(.bottom, 20)
                                .onAppear {
                                    loadMoreStreams()
                                }
                            } else if isLoading {
                                HStack(spacing: 18) {
                                    ProgressView()
                                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                    Text(L10n.string("details_checking_more_addons", fallback: "Checking more add-ons…"))
                                        .font(.system(size: 26, weight: .medium))
                                        .foregroundColor(.white.opacity(0.62))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 8)
                                .padding(.bottom, 12)
                            }
                        }
                        .padding(style.metrics.panelPadding)
                    }
                    .focusSection()
                    .onAppear {
                        if let id = restoredSourceFocusID { proxy.scrollTo(id, anchor: .center) }
                    }
                    .onChange(of: restoredSourceFocusID) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .center) }
                    }
                    .onChange(of: sourceFocusScrollRequest) { _, _ in
                        if let id = restoredSourceFocusID { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }

            // Torrent streams take a moment to cache/unrestrict on the debrid
            // provider; cover the panel so it doesn't look frozen.
            if isResolvingDebrid {
                VStack(spacing: 24) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(1.6)

                    Text(L10n.string("details_preparing_stream", fallback: "Preparing stream"))
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundColor(.white.opacity(0.74))

                    if TorrentEngineManager.shared.isStreaming,
                       let stage = TorrentEngineManager.shared.startupStage {
                        Text(stage)
                            .font(.system(size: 18, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.65))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.55))
            }

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Clip the scrolling content before applying the outer glass background so the glass rim stays unclipped.
        .clipShape(AppPanelStyle.shape())
        // Keep outer panel Liquid Glass; cards use a cheap solid/material fill.
        .modifier(TvStreamGlass(shape: AppPanelStyle.shape(), tint: nil))
        .overlay(
            AppPanelStyle.shape()
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
        .overlay(alignment: .top) {
            if hasPendingListUpdate {
                pendingResultsBanner
                    .offset(y: -18)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: hasPendingListUpdate)
        .task(id: speedCandidates.map(\.id).joined(separator: "|")) {
            checkSpeed(of: speedCandidates)
        }
    }

    private var pendingResultsBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: 20, weight: .semibold))
            Text(
                pendingAboveCount > 0
                    ? L10n.format(
                        pendingAboveCount == 1
                            ? "details_new_source_above_singular"
                            : "details_new_sources_above_plural",
                        fallback: pendingAboveCount == 1
                            ? "1 new source above · Press Up to show"
                            : "%d new sources above · Press Up to show",
                        pendingAboveCount
                    )
                    : L10n.string(
                        "details_sources_updated_above",
                        fallback: "Sources updated above · Press Up to show"
                    )
            )
            .font(.system(size: 20, weight: .semibold))
            .lineLimit(1)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color.black.opacity(0.84)))
        .overlay(Capsule().stroke(Color.white.opacity(0.22), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    static let speedCheckCandidateCount = 3

    /// Judges the candidates that have no result yet. Nothing is downloaded:
    /// see StreamSpeedProbe.
    private func checkSpeed(of candidates: [NuvioStream]) {
        for stream in candidates where speedVerdicts[stream.id] == nil {
            let resolution = StreamPickerListBuilder.resolution(for: stream)
            if let verdict = StreamSpeedProbe.verdict(for: stream, resolution: resolution) {
                speedVerdicts[stream.id] = verdict
            }
        }
    }

    /// Groups shown as filter chips (configured order; includes loading/error).
    private var filterGroups: [AddonStreamGroup] {
        if !groups.isEmpty { return groups }
        // Fallback when only a flat stream list is available (mock path).
        let names = Array(Set(streams.compactMap(\.addonName))).sorted()
        return names.map { name in
            AddonStreamGroup(
                addonId: name,
                displayName: name,
                streams: streams.filter { $0.addonName == name },
                isLoading: false
            )
        }
    }

    private var selectedGroup: AddonStreamGroup? {
        selectedAddonId.flatMap { id in groups.first(where: { $0.addonId == id }) }
    }

    private var selectedGroupIsLoading: Bool {
        selectedGroup?.isLoading == true
    }

    private var selectedGroupName: String {
        selectedGroup?.displayName ?? L10n.string("details_addon_fallback", fallback: "add-on")
    }

    private var selectedGroupError: String? {
        selectedGroup?.error
    }

    private var emptyPanelTitle: String {
        if let selectedGroup {
            if selectedGroup.error != nil {
                return L10n.format("details_addon_failed", fallback: "%@ failed", selectedGroup.displayName)
            }
            if !selectedGroupIsLoading && cachedOnlyHidAllStreams {
                return L10n.string("details_no_cached_streams_found", fallback: "No cached streams found")
            }
            return L10n.format("details_no_streams_from_addon", fallback: "No streams from %@", selectedGroup.displayName)
        }
        if !isLoading && cachedOnlyHidAllStreams {
            return L10n.string("details_no_cached_streams_found", fallback: "No cached streams found")
        }
        switch emptyReason {
        case .noAddonsConfigured:
            return L10n.string("details_no_stream_addons_configured", fallback: "No stream add-ons configured")
        case .noCompatibleAddons:
            return L10n.string("details_no_compatible_addons", fallback: "No compatible add-ons")
        case .addonsUnreachable, .noStreamsFound, .none:
            return isLoading
                ? L10n.string("details_finding_streams", fallback: "Finding streams")
                : L10n.string("details_no_playable_streams_found", fallback: "No playable streams found")
        }
    }

    private var emptyPanelDetail: String? {
        if let error = selectedGroupError {
            return error
        }
        if !isLoading && !selectedGroupIsLoading && cachedOnlyHidAllStreams {
            return L10n.string("details_cached_only_hiding_streams", fallback: "Cached Only is hiding available streams. Switch to All cache to view them.")
        }
        switch emptyReason {
        case .noAddonsConfigured:
            return L10n.string("details_enable_stream_addon_settings", fallback: "Enable a stream add-on in Settings.")
        case .noCompatibleAddons:
            return L10n.string("details_addons_do_not_support_title", fallback: "Installed add-ons do not support this title.")
        case .addonsUnreachable(let names):
            return StreamPickerListBuilder.unreachableAddonsDetail(names)
        case .noStreamsFound:
            return isLoading ? nil : L10n.string("details_try_another_addon_later", fallback: "Try another add-on or check back later.")
        case .none:
            return nil
        }
    }

    private var summaryItems: [String] {
        var items = Array((meta.genres ?? []).prefix(3))
        if let year = meta.year {
            items.append(String(year))
        }
        return items
    }

    private var rememberedSourceScope: (profileID: String, season: Int?, episode: Int?)? {
        guard let profileID = pickerProfileID,
              profileID == ProfileSettings.activeProfileID else { return nil }
        return (profileID, episode?.season, episode?.episode)
    }

    private func firstRenderedStreamFocusID() -> String? {
        if pickerSortOption == .recommended {
            if lastPlayedSourceStream != nil, let pinnedLastPlayedRowFocusID {
                return pinnedLastPlayedRowFocusID
            }
            let recommendedStream = recommendationStreams.first {
                !$0.isNotPlayable && $0.unavailabilityReason == nil
                    && StreamPickerListBuilder.resolution(for: $0) > 0
            }
            let lastPlayedID = pinnedLastPlayedRowFocusID == nil ? nil : lastPlayedSourceMatch?.sourceID
            if let recommendedStream, recommendedStream.id != lastPlayedID {
                return "recommended::overall"
            }
            let recommendationPicks = StreamPickerListBuilder.recommendedByResolution(from: recommendationStreams)
                .filter { $0.stream.id != recommendedStream?.id && $0.stream.id != lastPlayedID }
            if let pick = recommendationPicks.first {
                return "recommended::\(pick.resolution)"
            }
        }
        return activeSourceRowFocusIDs.first
    }

    private func initialStreamFocusID() -> String? {
        guard ProfileSettings.current.bool(forKey: SettingsKey.rememberLastSourceFocus),
              let scope = rememberedSourceScope else { return settledFirstStreamFocusID() }
        if lastPlayedSourceMatch != nil,
           let lastPlayedSourceRowFocusID,
           let index = activePickerRowFocusIDs.firstIndex(of: lastPlayedSourceRowFocusID) {
            visibleStreamLimit = max(visibleStreamLimit, index + 1)
            restoredSourceFocusID = lastPlayedSourceRowFocusID
            return lastPlayedSourceRowFocusID
        }
        // Let progressive discovery finish before deciding the saved source is absent.
        if isLoading, LastManualSourceStore.hasRememberedSource(
            profileID: scope.profileID, metaID: meta.id,
            type: LastManualSourceStore.contentType(for: meta),
            season: scope.season, episode: scope.episode
        ) { return nil }
        return settledFirstStreamFocusID()
    }

    /// The first row, once no add-on that can still put sources above it is loading.
    /// Focus is placed only once, so placing it on an early first row would leave it
    /// below the sources of add-ons ranked higher that answer later.
    private func settledFirstStreamFocusID() -> String? {
        if isLoading, StreamPickerListBuilder.higherRankedAddonStillLoading(
            sortOption: pickerSortOption,
            selectedAddonId: selectedAddonId,
            groups: groups,
            firstRow: activeSourceRows.first
        ) { return nil }
        return firstRenderedStreamFocusID()
    }

    private func seedInitialFocus() {
        DispatchQueue.main.async {
            guard pickerIsVisible, !showingAddonSettings else { return }
            refreshDisplayedStreamsIfNeeded()
            guard !isBehindVideo else { return }
            guard focusedItem == nil || focusedItem == filterAllKey else { return }
            if offersAddonSettings {
                grabFocus(addonSettingsKey, attempt: 0)
            } else if didSeedStreamFocus {
                // The focused row can lose focus when more sources arrive and
                // the list is rebuilt around it. Seeding the first row then
                // would put another source under the viewer's Select.
                if let last = lastFocusedSourceRowID,
                   let index = activeSourceRowFocusIDs.firstIndex(of: last) {
                    visibleStreamLimit = max(visibleStreamLimit, index + 1)
                    restoredSourceFocusID = last
                    sourceFocusScrollRequest &+= 1
                    armListMovedClickGuard()
                    // The row may be far down a lazy list now. Scroll to it
                    // first, and ask for focus once it has had time to render.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        guard focusedItem == nil || focusedItem == filterAllKey else { return }
                        grabFocus(last, attempt: 0)
                    }
                    return
                }
                let restored = restoredSourceFocusID.flatMap { id in
                    id == lastPlayedSourceRowFocusID || activeSourceRowFocusIDs.contains(id) ? id : nil
                }
                grabFocus(restored ?? firstRenderedStreamFocusID() ?? filterAllKey, attempt: 0)
            } else if let id = initialStreamFocusID() {
                didSeedStreamFocus = true
                grabFocus(id, attempt: 0)
            } else {
                grabFocus(filterAllKey, attempt: 0)
            }
        }
    }

    private func seedStreamFocusIfNeeded() {
        guard !didSeedStreamFocus else { return }
        guard focusedItem == nil || focusedItem == filterAllKey else {
            didSeedStreamFocus = true
            return
        }
        guard let id = initialStreamFocusID() ?? (offersAddonSettings ? addonSettingsKey : nil) else { return }
        didSeedStreamFocus = true
        grabFocus(id, attempt: 0)
    }

    /// Asserts focus on `id` and retries for a short window, because the target
    /// view may not be hit-testable on the very first runloop tick after it
    /// renders. `id` is captured by value (never reads a stale `streams`), and
    /// it stops the moment focus lands.
    private func grabFocus(_ id: String, attempt: Int) {
        guard pickerIsVisible else { return }
        // The filter has the focus only until there is a source: a slow opening can give it the
        // focus while the first source is already asking.
        if attempt > 0, let current = focusedItem, current != id, current != filterAllKey { return }
        if focusedItem == id { return }
        focusedItem = id
        guard attempt < 12 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) {
            grabFocus(id, attempt: attempt + 1)
        }
    }

    private func performRefresh() {
        guard !isResolvingDebrid else { return }
        didSeedStreamFocus = false
        restoredSourceFocusID = nil
        lastFocusedSourceRowID = nil
        hasPendingListUpdate = false
        pendingAboveCount = 0
        listMovedGuardUntil = nil
        isRefreshing = true
        onRefresh?()

        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                isRefreshing = false
            }
        }
    }
}

/// A shortcut to a ranked source. Display only metadata supplied by its add-on;
/// the full source list below remains available, including its player menu.
private struct TvStreamRecommendationCard: View {
    let stream: NuvioStream
    let title: String
    let prominent: Bool
    var speedVerdict: StreamSpeedVerdict? = nil
    let focusBinding: FocusState<String?>.Binding
    let focusValue: String
    let action: () -> Void

    private var isFocused: Bool { focusBinding.wrappedValue == focusValue }

    private var speedLabel: String? {
        switch speedVerdict {
        case .fast: return L10n.string("stream_speed_fast", fallback: "⚡ Fast")
        case .slow: return L10n.string("stream_speed_slow", fallback: "🐢 Slow")
        case .ok, nil: return nil
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 18) {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: prominent ? 42 : 30))
                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.system(size: prominent ? 24 : 20, weight: .bold))
                    if let name = stream.name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(name.replacingOccurrences(of: "\n", with: " · "))
                            .font(.system(size: prominent ? 27 : 22, weight: .semibold))
                            .lineLimit(2)
                    }
                    if let description = stream.description, !description.isEmpty {
                        Text(description.replacingOccurrences(of: "\n", with: " · "))
                            .font(.system(size: 19))
                            .lineLimit(prominent ? 2 : 1)
                    }
                    HStack(spacing: 12) {
                        if let speedLabel {
                            Text(speedLabel)
                        }
                        if let size = StreamBadgeSizing.fileSizeLabel(for: stream) {
                            Text(size)
                        }
                        if let addon = stream.addonName, !addon.isEmpty {
                            Text(addon)
                        }
                    }
                    .font(.system(size: 18, weight: .medium))
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundColor(.white)
            .padding(prominent ? 24 : 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.white.opacity(isFocused ? 0.16 : 0.07)))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(isFocused ? AppFocusOutline.color : Color.white.opacity(0.12),
                        lineWidth: isFocused ? AppFocusOutline.width : 1))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused(focusBinding, equals: focusValue)
        .focusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? 1.025 : 1)
        .animation(.easeOut(duration: 0.14), value: isFocused)
    }
}

/// Which ends of the stream picker's add-on pill row have pills scrolled out of view.
private struct FilterRowEdges: Equatable {
    var leading: Bool
    var trailing: Bool
}

/// Round icon button for the stream picker's filter row, the size of a filter
/// pill. A dot marks a non-default setting behind it.
private struct TvStreamIconButton: View {
    let systemImage: String
    let accessibilityLabel: String
    let showsDot: Bool
    var isSpinning = false
    let focusBinding: FocusState<String?>.Binding
    let focusValue: String
    let action: () -> Void

    private var isFocused: Bool { focusBinding.wrappedValue == focusValue }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 26, weight: .semibold))
                .foregroundColor(isFocused ? .black : .white.opacity(0.85))
                .rotationEffect(.degrees(isSpinning ? 360 : 0))
                .animation(
                    isSpinning ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default,
                    value: isSpinning
                )
                .frame(width: 58, height: 58)
                .modifier(TvDetailsGlassBackground(filled: isFocused, shape: Circle()))
                .overlay(alignment: .topTrailing) {
                    if showsDot {
                        // Blue stays visible on both the dark and the white
                        // (focused) button.
                        Circle()
                            .fill(Color(red: 0.22, green: 0.54, blue: 0.87))
                            .frame(width: 14, height: 14)
                            .offset(x: -2, y: 2)
                    }
                }
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused(focusBinding, equals: focusValue)
        .focusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? 1.06 : 1)
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct TvStreamFilterButton: View {
    let title: String
    let isSelected: Bool
    let focusBinding: FocusState<String?>.Binding
    let focusValue: String
    let action: () -> Void

    private var isFocused: Bool { focusBinding.wrappedValue == focusValue }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 26, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundColor(isSelected || isFocused ? .black : .white.opacity(0.85))
                .padding(.horizontal, 26)
                .frame(height: 58)
                .modifier(TvDetailsGlassBackground(filled: isSelected || isFocused, shape: Capsule()))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused(focusBinding, equals: focusValue)
        .focusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? 1.06 : 1)
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .animation(.easeOut(duration: 0.14), value: isSelected)
    }
}

/// The stream list as `style` draws it, with sample streams, for the Stream List editor in
/// Settings: the whole screen at 1920 × 1080 (summary, filters, episode line, cards), scaled to
/// `width`. Nothing in it takes the focus; the first card is drawn as focused.
///
/// It draws plain translucent fills where the picker uses Liquid Glass: glass ignores
/// `scaleEffect` and would cover the whole preview.
struct StreamListPreview: View {
    let style: StreamListStyle
    let showAddonLogo: Bool
    let width: CGFloat

    @FocusState private var focus: String?
    @State private var badgeRevision = 0

    private static let canvas = CGSize(width: 1920, height: 1080)
    private static let title = "Breaking Bad"
    private static let episodeLine = "Season 5 · Episode 14"
    private static let episodeTitle = "Ozymandias"

    static let samples: [NuvioStream] = [
        NuvioStream(
            url: "https://preview.invalid/1.mkv",
            name: "Torrentio\n1080p",
            description: "Breaking.Bad.S05E14.Ozymandias.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1\n👤 188 💾 27.9 GB ⚙️ ThePirateBay\n🇬🇧 / 🇪🇸 / 🇫🇷 / 🇩🇪 / 🇮🇹",
            addonName: "Torrentio",
            videoSize: 27_900_000_000),
        NuvioStream(
            url: "https://preview.invalid/2.mkv",
            name: "Torrentio\n1080p",
            description: "Breaking.Bad.S05E14.Ozymandias.1080p.BluRay.x265.10bit.AAC.5.1\n👤 96 💾 1.9 GB ⚙️ 1337x",
            addonName: "Torrentio",
            videoSize: 1_900_000_000),
        NuvioStream(
            url: "https://preview.invalid/3.mkv",
            name: "Torrentio\n720p",
            description: "Breaking.Bad.S05E14.720p.BluRay.x264\n👤 54 💾 1.1 GB ⚙️ EZTV",
            addonName: "Torrentio",
            videoSize: 1_100_000_000),
        NuvioStream(
            url: "https://preview.invalid/4.mkv",
            name: "Torrentio\n480p",
            description: "Breaking Bad S05E14 Ozymandias 480p WEB-DL x264\n👤 21 💾 350 MB ⚙️ TorrentGalaxy",
            addonName: "Torrentio",
            videoSize: 350_000_000),
    ]

    var body: some View {
        let _ = badgeRevision
        let scale = width / Self.canvas.width
        let layout = style.layout(width: Self.canvas.width, height: Self.canvas.height)
        let settings = StreamBadgeSettingsStore.snapshot
        let badges = StreamBadgeSettingsSnapshot(
            rules: settings.rules, showFileSizeBadges: settings.showFileSizeBadges,
            showAddonLogo: showAddonLogo, badgePlacement: settings.badgePlacement,
            useNuvioBadges: settings.useNuvioBadges)
        let panelTop = (Self.canvas.height - layout.stackHeight) / 2
        let panelLeft = Self.canvas.width - 64 - layout.panelWidth
        let panelShape = AppPanelStyle.shape()

        ZStack(alignment: .topLeading) {
            backdrop

            if layout.showsSummary {
                summary(width: layout.summaryWidth)
                    .frame(width: layout.summaryWidth, height: layout.panelHeight)
                    .offset(x: 96, y: panelTop + layout.stackHeight - layout.panelHeight)
            }

            VStack(alignment: .leading, spacing: layout.stackSpacing) {
                filters
                    .frame(height: StreamListStyle.filterRowHeight)

                if layout.showsHeader {
                    header
                        .frame(height: StreamListStyle.headerHeight)
                }

                // The picker scrolls; here the cards keep their own height and the panel cuts
                // them off, so they never squeeze into each other.
                VStack(spacing: style.metrics.cardSpacing) {
                    ForEach(Array(Self.samples.enumerated()), id: \.offset) { index, stream in
                        TvStreamCard(
                            stream: stream,
                            presentation: TvStreamCardPresentation(stream: stream, badgeSettings: badges),
                            style: style,
                            previewFocused: index == 0,
                            externalFocus: $focus,
                            action: {}
                        )
                        .id("\(stream.id)-\(badges.rules.activeImport?.sourceUrl ?? "none")-\(badges.badgePlacement.rawValue)-\(badges.showFileSizeBadges)-\(showAddonLogo)-\(badgeRevision)-\(style.hideFileSize)-\(style.hideAddonName)-\(style.hideTitle)-\(style.hideDescription)-\(style.titleSize.rawValue)-\(style.titleWeight.rawValue)-\(style.symbolIcons)")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(style.metrics.panelPadding)
                .frame(width: layout.panelWidth, height: layout.panelHeight, alignment: .top)
                .background(Color.black.opacity(0.22), in: panelShape)
                .background(Color.white.opacity(0.07), in: panelShape)
                .clipShape(panelShape)
                .overlay(panelShape.stroke(Color.white.opacity(0.12), lineWidth: 1))
            }
            .frame(width: layout.panelWidth, alignment: .topLeading)
            .offset(x: panelLeft, y: panelTop)
        }
        .frame(width: Self.canvas.width, height: Self.canvas.height, alignment: .topLeading)
        .clipped()
        .disabled(true)
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: Self.canvas.width * scale, height: Self.canvas.height * scale, alignment: .topLeading)
        .clipShape(AppPanelStyle.shape(AppPanelStyle.compactCornerRadius))
        .overlay(
            AppPanelStyle.shape(AppPanelStyle.compactCornerRadius)
                .stroke(Color.white.opacity(0.18), lineWidth: 2)
        )
        .onReceive(NotificationCenter.default.publisher(for: StreamBadgeSettingsStore.changedNotification).receive(on: RunLoop.main)) { _ in
            badgeRevision &+= 1
        }
    }

    /// In place of the title's backdrop: a warm, dark gradient under the same dimming.
    private var backdrop: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.36, green: 0.27, blue: 0.14),
                    Color(red: 0.16, green: 0.13, blue: 0.10),
                    Color(red: 0.05, green: 0.06, blue: 0.08),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Color.black.opacity(0.55)
        }
    }

    private func summary(width: CGFloat) -> some View {
        VStack(spacing: 30) {
            Text(Self.title)
                .font(.appFont(size: 58, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
            VStack(spacing: 12) {
                Text(Self.episodeLine)
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundColor(.white)
                Text(Self.episodeTitle)
                    .font(.system(size: 30, weight: .regular))
                    .foregroundColor(.white.opacity(0.7))
            }
            .multilineTextAlignment(.center)
            .frame(width: min(560, width))
        }
    }

    private var header: some View {
        HStack(spacing: 36) {
            Text(Self.title)
                .font(.appFont(size: 52, weight: .bold))
                .foregroundColor(.white)
            Rectangle()
                .fill(Color.white.opacity(0.22))
                .frame(width: 2, height: 72)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    Text(Self.episodeLine)
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundColor(.white)
                    Text("  ·  \(Self.episodeTitle)")
                        .font(.system(size: 34, weight: .regular))
                        .foregroundColor(.white.opacity(0.75))
                }
                .lineLimit(1)
                Text("Crime  •  Drama  •  Thriller  •  2013")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundColor(.white.opacity(0.6))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
    }

    private var filters: some View {
        HStack(spacing: 18) {
            ForEach(["All", "Torrentio"], id: \.self) { name in
                let selected = name == "All"
                Text(StreamPickerListBuilder.filterTitle(name, count: Self.samples.count, showsCount: style.showFilterCounts))
                    .font(.system(size: 26, weight: .medium))
                    .foregroundColor(selected ? .black : .white)
                    .padding(.horizontal, 26)
                    .frame(height: 58)
                    .background(
                        Capsule().fill(selected ? Color.white.opacity(0.96) : Color.white.opacity(0.12))
                    )
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
    }
}

private struct TvStreamCardPresentationCacheKey: Equatable {
    let listKey: StreamPickerListCacheKey?
    let badgeSettingsRevision: UInt64
    let visibleLimit: Int
    let lastPlayedRowFocusID: String?
    let heldRowFocusIDs: [String]
}

/// Internal, not private: the player's Sources panel draws the same cards.
struct TvStreamCardPresentation {
    let importedBadges: [StreamBadgeFilter]
    /// App-drawn badges; set instead of `importedBadges` when Nuvio Badges is on.
    let nuvioBadges: [NuvioStreamBadge]
    let fileSizeLabel: String?
    let badgePlacement: StreamBadgePlacement
    let showAddonLogo: Bool
    let isPending: Bool

    init(stream: NuvioStream, badgeSettings: StreamBadgeSettingsSnapshot) {
        isPending = false
        fileSizeLabel = badgeSettings.showFileSizeBadges
            ? StreamBadgeSizing.fileSizeLabel(for: stream)
            : nil
        badgePlacement = badgeSettings.badgePlacement
        showAddonLogo = badgeSettings.showAddonLogo
        if badgeSettings.useNuvioBadges {
            nuvioBadges = NuvioStreamBadge.badges(for: stream)
            importedBadges = []
            return
        }
        nuvioBadges = []
        let matched = StreamBadgeMatcher.matchedBadges(
            for: stream,
            rules: badgeSettings.rules
        )
        let tags = StreamQualityTags.parse(stream: stream)
        if tags.isFEL || tags.isMEL {
            let elSuffix = tags.isFEL ? "FEL" : "MEL"
            importedBadges = matched.map { badge in
                let lowerName = badge.name.lowercased()
                let lowerId = badge.id.lowercased()
                if (lowerName.contains("dv") || lowerName.contains("dolby") || lowerId.contains("dv") || lowerId.contains("dolby"))
                    && !badge.name.localizedCaseInsensitiveContains("fel")
                    && !badge.name.localizedCaseInsensitiveContains("mel") {
                    var modified = badge
                    modified.name = "\(badge.name) \(elSuffix)"
                    return modified
                }
                return badge
            }
        } else {
            importedBadges = matched
        }
    }

    init(pending badgeSettings: StreamBadgeSettingsSnapshot) {
        importedBadges = []
        nuvioBadges = []
        fileSizeLabel = nil
        badgePlacement = badgeSettings.badgePlacement
        showAddonLogo = badgeSettings.showAddonLogo
        isPending = badgeSettings.useNuvioBadges
            || badgeSettings.showFileSizeBadges
            || badgeSettings.rules.activeImport != nil
    }
}

/// Internal, not private: the player's Sources panel matches its cards' badges with it too.
actor TvStreamCardPresentationBuilder {
    static let shared = TvStreamCardPresentationBuilder()

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [TvStreamCardPresentation?]
        init(count: Int) { items = Array(repeating: nil, count: count) }
        func set(_ item: TvStreamCardPresentation, at index: Int) {
            lock.lock()
            items[index] = item
            lock.unlock()
        }
        var all: [TvStreamCardPresentation?] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }
    }

    /// The cards of a batch are matched on all cores at once: a pack's badge rules can take
    /// a few milliseconds a card, and the batch's badges show when its last card is done.
    func build(
        streams: [NuvioStream],
        rowFocusIDs: [String],
        settings: StreamBadgeSettingsSnapshot
    ) -> [String: TvStreamCardPresentation] {
        guard !Task.isCancelled else { return [:] }
        let count = min(streams.count, rowFocusIDs.count)
        let results = Results(count: count)
        DispatchQueue.concurrentPerform(iterations: count) { index in
            results.set(TvStreamCardPresentation(stream: streams[index], badgeSettings: settings), at: index)
        }
        guard !Task.isCancelled else { return [:] }
        var presentations: [String: TvStreamCardPresentation] = [:]
        presentations.reserveCapacity(count)
        for (index, item) in results.all.enumerated() {
            if let item { presentations[rowFocusIDs[index]] = item }
        }
        return presentations
    }
}

/// The Play with menu of a stream card, only where a player can be picked. The player's
/// Sources panel passes no `onSelectPlayer`, so its cards have no menu.
private struct TvStreamCardPlayWithMenu: ViewModifier {
    /// A file from Downloads, with what Downloads can do with it instead of the players.
    let downloaded: NuvioStream?
    let onPlay: () -> Void
    let onSelectPlayer: ((ExternalPlayer) -> Void)?
    let downloadWay: DownloadLink.Way?
    let onDownload: (Bool) -> Void
    /// Shown, greyed out, instead of Download.
    let obstacle: String?

    func body(content: Content) -> some View {
        if let downloaded {
            content.contextMenu {
                DownloadedSourceChoices(source: downloaded) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: onPlay)
                }
            }
        } else if let onSelectPlayer {
            content.contextMenu {
                if downloadWay == .inApp {
                    Section(L10n.string("downloads_in_app_only", fallback: "Downloads in parts while the Apple TV sleeps")) { downloads }
                } else if downloadWay != nil {
                    Section(goesOn) { downloads }
                } else if let obstacle {
                    Button {} label: { Label(obstacle, systemImage: "arrow.down.circle") }.disabled(true)
                }
                Section(L10n.string("details_play_with", fallback: "Play with")) {
                    // Every player with its app icon. The ones not installed on
                    // this Apple TV are greyed out and can't be picked.
                    ForEach(ExternalPlayer.allCases) { player in
                        Button {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                onSelectPlayer(player)
                            }
                        } label: {
                            if let icon = player.menuIcon {
                                Label {
                                    Text(player.rawValue)
                                } icon: {
                                    Image(uiImage: icon)
                                }
                            } else {
                                Label(player.rawValue, systemImage: player.systemImage)
                            }
                        }
                        .disabled(!player.isInstalled)
                    }
                }
            }
        } else {
            content
        }
    }
}

private extension TvStreamCardPlayWithMenu {
    var goesOn: String {
        guard let nas = DownloadManager.shared.nas else {
            return L10n.string("downloads_goes_on", fallback: "Goes on in sleep, saved to the Apple TV")
        }
        return L10n.format("downloads_goes_on_nas", fallback: "Goes on in sleep, saved to the Apple TV or %@", nas.title)
    }

    @ViewBuilder
    var downloads: some View {
        Button {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { onDownload(false) }
        } label: {
            Label(L10n.string("downloads_download", fallback: "Download"), systemImage: "arrow.down.circle")
        }
        if let nas = DownloadManager.shared.nas {
            Button {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { onDownload(true) }
            } label: {
                Label(L10n.format("downloads_download_to", fallback: "Download to %@", nas.title), systemImage: "externaldrive.badge.plus")
            }
        }
    }
}

/// What of a card stands beside its menu. A card as wide as the screen leaves the menu no room:
/// tvOS shrinks it and moves it over the next one. So only its beginning is shown, in its place.
private struct TvStreamCardPreviewShape: Shape {
    /// The screen without the menu and the margins.
    static let widest: CGFloat = 1240

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .path(in: CGRect(x: rect.minX, y: rect.minY, width: min(rect.width, Self.widest), height: rect.height))
    }
}

/// The stream list's `select`, kept current by the list (see `TvStreamCard`'s `==`).
@MainActor
private final class TvStreamCardActions {
    var select: (NuvioStream, ExternalPlayer?) -> Void = { _, _ in }
    /// Picked on the phone by its name, so a list that has just moved doesn't matter.
    var pick: (NuvioStream) -> Void = { _ in }
    /// The list as it was last drawn, for the phone.
    var list: () -> PhoneStreamList? = { nil }
    var download: (NuvioStream, _ toNAS: Bool) -> Void = { _, _ in }
}

/// Internal, not private: the player's Sources panel draws the same cards.
struct TvStreamCard: View, Equatable {
    /// The list redraws for every add-on answer, Usenet check, badge batch and focus move,
    /// and its cards' actions are new closures each time, so every card was computed and
    /// laid out again. A card whose content is unchanged now keeps its last drawing; the
    /// actions are left out, as they go through the list's `TvStreamCardActions`.
    static func == (lhs: TvStreamCard, rhs: TvStreamCard) -> Bool {
        lhs.stream == rhs.stream
            && lhs.focusID == rhs.focusID
            && lhs.lastPlayedAt == rhs.lastPlayedAt
            && lhs.isPlaying == rhs.isPlaying
            && lhs.importedBadges == rhs.importedBadges
            && lhs.nuvioBadges == rhs.nuvioBadges
            && lhs.fileSizeLabel == rhs.fileSizeLabel
            && lhs.badgePlacement == rhs.badgePlacement
            && lhs.showAddonLogo == rhs.showAddonLogo
            && lhs.isPending == rhs.isPending
            && lhs.style == rhs.style
            && lhs.previewFocused == rhs.previewFocused
            && lhs.availability == rhs.availability
            && (lhs.onSelectPlayer == nil) == (rhs.onSelectPlayer == nil)
            && lhs.primaryName == rhs.primaryName
            && lhs.secondaryName == rhs.secondaryName
            && lhs.descriptionText == rhs.descriptionText
            && lhs.downloadWay == rhs.downloadWay
    }

    let stream: NuvioStream
    private let focusID: String
    private let lastPlayedAt: Date?
    /// The player's Sources panel marks the source that is playing.
    private let isPlaying: Bool
    private let importedBadges: [StreamBadgeFilter]
    private let nuvioBadges: [NuvioStreamBadge]
    private let fileSizeLabel: String?
    private let badgePlacement: StreamBadgePlacement
    private let showAddonLogo: Bool
    private let isPending: Bool
    /// Settings → Playback → Stream List.
    private let style: StreamListStyle
    /// The Stream List preview draws its first card as focused.
    private let previewFocused: Bool
    let externalFocus: FocusState<String?>.Binding
    let action: () -> Void
    var onSelectPlayer: ((ExternalPlayer) -> Void)? = nil
    /// nil for a source tvOS can't download (`DownloadLink`).
    /// Told whether it goes on to the NAS.
    /// nil: it can't be downloaded.
    var downloadWay: DownloadLink.Way? = nil
    var onDownload: (Bool) -> Void = { _ in }
    /// Whether a downloaded file has its menu. Not in the player, which may be playing it.
    var managesDownload = false
    /// A Usenet stream's check on the servers (`UsenetAvailabilityChecker`); nil for other
    /// streams and before one.
    var availability: UsenetAvailabilityChecker.State? = nil

    /// Local focus drives appearance only for this card, so focus moves do not
    /// push `isFocused` through the parent ForEach for every sibling.
    @FocusState private var isFocused: Bool

    /// Precomputed once per card identity — not re-derived on every body tick.
    private let primaryName: String?
    private let secondaryName: String?
    private let descriptionText: String?

    init(
        stream: NuvioStream,
        presentation: TvStreamCardPresentation,
        style: StreamListStyle = StreamListStyle(),
        focusID: String? = nil,
        lastPlayedAt: Date? = nil,
        previewFocused: Bool = false,
        isPlaying: Bool = false,
        externalFocus: FocusState<String?>.Binding,
        action: @escaping () -> Void,
        onSelectPlayer: ((ExternalPlayer) -> Void)? = nil,
        downloadWay: DownloadLink.Way? = nil,
        onDownload: @escaping (Bool) -> Void = { _ in },
        managesDownload: Bool = false,
        availability: UsenetAvailabilityChecker.State? = nil
    ) {
        self.stream = stream
        self.availability = availability
        self.focusID = focusID ?? stream.id
        self.lastPlayedAt = lastPlayedAt
        self.isPlaying = isPlaying
        self.style = style
        self.previewFocused = previewFocused
        self.importedBadges = presentation.importedBadges
        self.nuvioBadges = presentation.nuvioBadges
        let resolvedFileSizeLabel = style.hideFileSize ? nil : presentation.fileSizeLabel
        self.fileSizeLabel = resolvedFileSizeLabel
        self.badgePlacement = presentation.badgePlacement
        self.showAddonLogo = presentation.showAddonLogo
        self.isPending = presentation.isPending
        self.externalFocus = externalFocus
        self.action = action
        self.onSelectPlayer = onSelectPlayer
        self.downloadWay = downloadWay
        self.onDownload = onDownload
        self.managesDownload = managesDownload
        let hasBadges = !presentation.importedBadges.isEmpty
            || !presentation.nuvioBadges.isEmpty
            || resolvedFileSizeLabel != nil
        let hasOtherContent = hasBadges
            || presentation.isPending
            || presentation.showAddonLogo
            || lastPlayedAt != nil
            || isPlaying
            || stream.debridCacheStatusUnavailable == true
            || availability != nil
        let resolvedText = style.resolvedCardText(
            for: stream,
            hasOtherContent: hasOtherContent
        )
        self.primaryName = resolvedText.primaryName
        self.secondaryName = resolvedText.secondaryName
        self.descriptionText = resolvedText.descriptionText
    }

    private var badgeRow: some View {
        TvStreamImportedBadgeRow(
            badges: importedBadges,
            nuvioBadges: nuvioBadges,
            fileSizeLabel: fileSizeLabel,
            isScrolling: isFocused || previewFocused,
            scale: style.badgeScale,
            flatArtwork: badgePlacement == .bottom,
            gap: style.badgeGapFactor
        )
    }

    var body: some View {
        let showImportedBadges = !importedBadges.isEmpty || !nuvioBadges.isEmpty || fileSizeLabel != nil
        let hasMiddleTextContent = primaryName != nil
            || secondaryName != nil
            || (descriptionText.map { !$0.isEmpty } ?? false)
            || lastPlayedAt != nil
            || isPlaying
            || stream.debridCacheStatusUnavailable == true
            || availability != nil
        let hasMiddleRow = hasMiddleTextContent || showAddonLogo
        let metrics = style.metrics
        let looksFocused = isFocused || previewFocused
        // The focused card can show everything (Expand Focused Card).
        let expanded = style.expandFocused && looksFocused
        let nameLines = expanded ? nil : style.nameLines
        let descriptionLines = expanded ? nil : style.descriptionLines

        Button(action: action) {
            // The badge row spans the whole card, under the add-on logo too.
            VStack(alignment: .leading, spacing: metrics.lineSpacing) {
                if showImportedBadges && badgePlacement == .top {
                    badgeRow
                }

                if hasMiddleRow {
                    HStack(alignment: .center, spacing: 34) {
                        VStack(alignment: .leading, spacing: metrics.lineSpacing) {
                            if let primaryName {
                                StreamSymbolText.text(primaryName, symbols: style.symbolIcons)
                                    .font(.system(size: style.primaryTitleFontSize, weight: style.primaryTitleFontWeight))
                                    .foregroundColor(.white)
                                    .lineLimit(nameLines)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            if let secondaryName {
                                StreamSymbolText.text(secondaryName, symbols: style.symbolIcons)
                                    .font(.system(size: style.secondaryTitleFontSize, weight: style.secondaryTitleFontWeight))
                                    .foregroundColor(.white)
                                    .lineLimit(nameLines)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            if let description = descriptionText, !description.isEmpty {
                                StreamSymbolText.text(description, symbols: style.symbolIcons)
                                    .font(.system(size: style.detailFont(26), weight: .regular))
                                    .foregroundColor(.white.opacity(0.62))
                                    .lineSpacing(style.detailLineSpacing)
                                    .lineLimit(descriptionLines)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            if let lastPlayedAt {
                                HStack(spacing: 6) {
                                    Text(L10n.string("details_last_played", fallback: "Last played"))
                                    TimelineView(.periodic(from: lastPlayedAt, by: 60)) { context in
                                        Text(NuvioLastPlayedDisplay.formatted(from: lastPlayedAt, relativeTo: context.date))
                                    }
                                }
                                .font(.system(size: style.detailFont(22), weight: .medium))
                                .foregroundColor(.white.opacity(0.58))
                                .lineLimit(1)
                                .fixedSize(horizontal: false, vertical: true)
                            }

                            if isPlaying {
                                HStack(spacing: 8) {
                                    Image(systemName: "checkmark")
                                    Text(L10n.string("player_now_playing", fallback: "Now Playing"))
                                }
                                .font(.system(size: style.detailFont(22), weight: .bold))
                                .foregroundColor(.white.opacity(0.85))
                                .lineLimit(1)
                                .fixedSize(horizontal: false, vertical: true)
                            }

                            if stream.debridCacheStatusUnavailable == true {
                                Text(L10n.string(
                                    "debrid_cache_status_unavailable",
                                    fallback: "Cache status unavailable"
                                ))
                                .font(.system(size: style.detailFont(22), weight: .medium))
                                .foregroundColor(.white.opacity(0.52))
                                .lineLimit(1)
                                .fixedSize(horizontal: false, vertical: true)
                            }

                            if let availability {
                                TvStreamAvailabilityLine(state: availability, fontSize: style.detailFont(22))
                            }

                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if showAddonLogo {
                            Spacer(minLength: 28)

                            VStack(spacing: 18) {
                                addonLogo

                                if !style.hideAddonName, let addonName = stream.addonName {
                                    Text(addonName)
                                        .font(.system(size: style.font(22), weight: .medium))
                                        .foregroundColor(.white.opacity(0.42))
                                        .lineLimit(2)
                                        .multilineTextAlignment(.center)
                                        .frame(width: 220)
                                }
                            }
                        }
                    }
                }

                if showImportedBadges && badgePlacement == .bottom {
                    badgeRow
                        .padding(.top, hasMiddleRow ? 4 : 0)
                }
            }
            .padding(.horizontal, metrics.horizontalPadding)
            .padding(.vertical, metrics.verticalPadding)
            .frame(minHeight: metrics.minHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Lightweight fill instead of per-card Liquid Glass (panel keeps glass).
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.white.opacity(looksFocused ? 0.14 : 0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(
                        looksFocused
                            ? AppFocusOutline.color
                            : Color.white.opacity(isPlaying ? 0.35 : 0.10),
                        lineWidth: looksFocused ? AppFocusOutline.width : (isPlaying ? 2 : 1)
                    )
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: focusID))
        .focusEffectDisabledIfAvailable()
        .scaleEffect(looksFocused ? 1.025 : 1)
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .contentShape(.contextMenuPreview, TvStreamCardPreviewShape())
        .modifier(TvStreamCardPlayWithMenu(
            downloaded: managesDownload && stream.isDownload ? stream : nil, onPlay: action, onSelectPlayer: onSelectPlayer,
            downloadWay: downloadWay, onDownload: onDownload,
            obstacle: onSelectPlayer == nil || downloadWay != nil ? nil : DownloadLink.obstacle(for: stream)
        ))
    }

    /// The source add-on's real logo, falling back to a neutral stream glyph
    /// (never a warning-looking one) while it loads or when the manifest has none.
    @ViewBuilder
    private var addonLogo: some View {
        let size = style.metrics.logoSize
        let fallback = Image(systemName: "play.tv.fill")
            .font(.system(size: (size * 0.65).rounded(), weight: .semibold))
            .foregroundColor(.white.opacity(0.9))

        if let integration = IntegrationLogo(streamLogoReference: stream.addonLogoURL) {
            IntegrationLogoView(logo: integration, size: size)
        } else if let logo = stream.addonLogoURL, let url = URL(string: logo) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                case .failure:
                    fallback
                default:
                    ProgressView().tint(.white)
                }
            }
            .frame(width: size, height: size)
        } else {
            fallback.frame(width: size, height: size)
        }
    }
}

extension StreamListStyle {
    var primaryTitleFontWeight: Font.Weight {
        switch titleWeight {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .standard: return .bold
        }
    }

    var secondaryTitleFontWeight: Font.Weight {
        switch titleWeight {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .standard: return .medium
        }
    }
}

/// A Usenet stream card's line for its check on the servers: under way, what was found,
/// or why it couldn't be checked.
struct TvStreamAvailabilityLine: View {
    let state: UsenetAvailabilityChecker.State
    let fontSize: CGFloat

    /// The same in words, for the phone.
    static func told(_ state: UsenetAvailabilityChecker.State) -> (kind: String, text: String) {
        switch state {
        case .queued, .checking: return ("wait", L10n.string("usenet_check_checking", fallback: "Checking on your Usenet servers…"))
        case .failed(let message): return ("none", L10n.format("usenet_check_failed", fallback: "Couldn't check: %@", message))
        case .checked(let report):
            switch report.verdict {
            case .available: return ("yes", text(report))
            case .partial: return ("part", text(report))
            case .incomplete: return ("no", text(report))
            }
        }
    }

    private static let green = Color(red: 0.33, green: 0.80, blue: 0.47)
    private static let amber = Color(red: 0.98, green: 0.73, blue: 0.27)
    private static let red = Color(red: 0.96, green: 0.38, blue: 0.36)

    var body: some View {
        HStack(spacing: 10) {
            switch state {
            case .queued, .checking:
                ProgressView()
                    .tint(.white)
                    .scaleEffect(0.55)
                    .frame(width: fontSize, height: fontSize)
                Text(L10n.string("usenet_check_checking", fallback: "Checking on your Usenet servers…"))
            case .checked(let report):
                Image(systemName: Self.symbol(report.verdict))
                    .foregroundColor(Self.color(report.verdict))
                Text(Self.text(report))
            case .failed(let message):
                Image(systemName: "exclamationmark.circle")
                    .foregroundColor(.white.opacity(0.6))
                Text(L10n.format("usenet_check_failed", fallback: "Couldn't check: %@", message))
            }
        }
        .font(.system(size: fontSize, weight: .medium))
        .foregroundColor(.white.opacity(0.72))
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func symbol(_ verdict: UsenetAvailabilityReport.Verdict) -> String {
        switch verdict {
        case .available: return "checkmark.circle.fill"
        case .partial: return "exclamationmark.triangle.fill"
        case .incomplete: return "xmark.octagon.fill"
        }
    }

    private static func color(_ verdict: UsenetAvailabilityReport.Verdict) -> Color {
        switch verdict {
        case .available: return green
        case .partial: return amber
        case .incomplete: return red
        }
    }

    static func text(_ report: UsenetAvailabilityReport) -> String {
        switch report.verdict {
        case .available where report.played:
            return L10n.string("usenet_check_played", fallback: "Played on your Usenet servers lately")
        case .available:
            return L10n.string("usenet_check_available", fallback: "Available on your Usenet servers")
        case .partial:
            if report.missing > 0 {
                return L10n.format("usenet_check_partial", fallback: "Mostly available: %d of %d sampled articles missing", report.missing, report.checked)
            }
            if report.nzbGaps == 0, let short = report.shortVolumes, short > 0 {
                return L10n.format("usenet_check_partial_short_volumes", fallback: "Mostly available: %d archive volumes have fewer articles than the rest", short)
            }
            return L10n.format("usenet_check_partial_nzb", fallback: "Mostly available: the NZB lacks %d articles", report.nzbGaps)
        case .incomplete:
            switch report.playbackProblem {
            case .wouldNotStart?:
                return L10n.string("usenet_check_incomplete_start", fallback: "Incomplete: it wouldn't start on your servers")
            case .damaged?:
                return L10n.string("usenet_check_incomplete_damaged", fallback: "Incomplete: too damaged when it played")
            case nil:
                break
            }
            if let archive = report.archive, let text = Self.text(archive) {
                return text
            }
            if report.missingVolumes > 0 {
                return L10n.format("usenet_check_incomplete_volumes", fallback: "Incomplete: %d archive volumes missing from the NZB", report.missingVolumes)
            }
            if report.volumesLookIncomplete, let short = report.shortVolumes, let judged = report.judgedVolumes {
                return L10n.format("usenet_check_incomplete_short_volumes", fallback: "Incomplete: %d of %d archive volumes have fewer articles than the rest", short, judged)
            }
            if report.tailMissing {
                return L10n.string("usenet_check_incomplete_end", fallback: "Incomplete: the end of the release is missing")
            }
            if report.missing >= 2 {
                return L10n.format("usenet_check_incomplete", fallback: "Incomplete: %d of %d sampled articles missing", report.missing, report.checked)
            }
            return L10n.format("usenet_check_incomplete_nzb", fallback: "Incomplete: the NZB lacks %d articles", report.nzbGaps)
        }
    }

    /// Why the video in the archive won't play; nil when it would.
    static func text(_ archive: UsenetArchiveFinding) -> String? {
        switch archive {
        case .stored, .nested:
            return nil
        case .compressed:
            return L10n.string("usenet_check_archive_compressed", fallback: "Won't play: the video is compressed in its archive")
        case .needsPassword:
            return L10n.string("usenet_check_archive_password", fallback: "Won't play: the archive needs a password the NZB lacks")
        case .wrongPassword:
            return L10n.string("usenet_check_archive_wrong_password", fallback: "Won't play: the NZB's password doesn't open the archive")
        case .noVideo:
            return L10n.string("usenet_check_archive_no_video", fallback: "Won't play: no video in the archive")
        case .unsupported:
            return L10n.string("usenet_check_archive_unsupported", fallback: "Won't play: an archive that can't be streamed")
        case .damaged:
            return L10n.string("usenet_check_archive_damaged", fallback: "Won't play: the archive's headers are unreadable")
        }
    }
}

private struct TvStreamBadgeRowWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct TvStreamImportedBadgeRow: View {
    let badges: [StreamBadgeFilter]
    var nuvioBadges: [NuvioStreamBadge] = []
    let fileSizeLabel: String?
    let isScrolling: Bool
    /// The stream list's text size (Settings → Playback → Stream List).
    var scale: CGFloat = 1
    var flatArtwork = false
    /// The space between badges against the default (`StreamListStyle.badgeGapFactor`).
    var gap: CGFloat = 1

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var contentWidth: CGFloat = 0
    @State private var animationStart = Date()

    var body: some View {
        GeometryReader { geometry in
            ViewThatFits(in: .horizontal) {
                // `fixedSize` gives this candidate its intrinsic width. It is
                // selected unchanged when every badge fits in the viewport.
                badgeContent

                // This fallback is selected only when the intrinsic row does
                // not fit, avoiding unreliable preference-width comparisons.
                overflowContent(width: geometry.size.width)
            }
            .frame(width: geometry.size.width, alignment: .leading)
            .compositingGroup()
            .onAppear {
                animationStart = Date()
            }
            .onChange(of: geometry.size.width) { _, width in
                _ = width
                animationStart = Date()
            }
            .onChange(of: isScrolling) { _, _ in
                animationStart = Date()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .frame(height: (42 * scale).rounded())
        .onPreferenceChange(TvStreamBadgeRowWidthKey.self) { width in
            guard abs(width - contentWidth) > 0.5 else { return }
            contentWidth = width
            animationStart = Date()
        }
    }

    /// Whether badges that do not fit scroll: never under the system's Reduce Motion,
    /// where they are shown a part at a time instead (`stillOffset`).
    static func scrollsOverflow(isScrolling: Bool, reduceMotion: Bool) -> Bool {
        isScrolling && !reduceMotion
    }

    /// Reduce Motion: where a focused row's badges start, `elapsed` seconds in. They change at once,
    /// every 4 s; the parts overlap by half, so that a badge cut by one edge is whole in the next part.
    static func stillOffset(elapsed: Double, contentWidth: CGFloat, width: CGFloat) -> CGFloat {
        let step = width / 2, hidden = contentWidth - width
        guard hidden > 0, step > 0 else { return 0 }
        let parts = Int((hidden / step).rounded(.up)) + 1
        return min(CGFloat(Int(max(0, elapsed) / 4) % parts) * step, hidden)
    }

    @ViewBuilder
    private func overflowContent(width: CGFloat) -> some View {
        if Self.scrollsOverflow(isScrolling: isScrolling, reduceMotion: reduceMotion) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                let cycleWidth = max(contentWidth + 28, 1)
                let elapsed = max(0, timeline.date.timeIntervalSince(animationStart))
                let offset = CGFloat(elapsed * 70)
                    .truncatingRemainder(dividingBy: cycleWidth)

                HStack(spacing: 28) {
                    badgeContent
                    badgeContent
                }
                .fixedSize(horizontal: true, vertical: false)
                .offset(x: -offset)
            }
        } else if isScrolling {
            TimelineView(.periodic(from: animationStart, by: 4)) { timeline in
                badgeContent.offset(x: -Self.stillOffset(
                    elapsed: timeline.date.timeIntervalSince(animationStart), contentWidth: contentWidth, width: width
                ))
            }
        } else {
            badgeContent
        }
    }

    private var badgeContent: some View {
        HStack(spacing: 10 * gap) {
            ForEach(nuvioBadges, id: \.self) { badge in
                NuvioStreamBadgeView(badge: badge, scale: scale)
            }

            ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
                TvStreamImportedBadge(badge: badge, scale: scale, flatArtwork: flatArtwork, gap: gap)
            }

            if let fileSizeLabel {
                Text(fileSizeLabel)
                    .font(.system(size: (18 * scale).rounded(), weight: .bold))
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 12 * scale)
                    .frame(height: (36 * scale).rounded())
                    .background(
                        Capsule().fill(Color.white.opacity(0.12))
                    )
                    .overlay(
                        Capsule().stroke(Color.white.opacity(0.20), lineWidth: 1)
                    )
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .background(
            GeometryReader { geometry in
                Color.clear.preference(
                    key: TvStreamBadgeRowWidthKey.self,
                    value: geometry.size.width
                )
            }
        )
    }

}

private struct TvStreamImportedBadge: View {
    let badge: StreamBadgeFilter
    let scale: CGFloat
    let flatArtwork: Bool
    /// Without a backing the side padding is the space between badges, so it follows the gap.
    let gap: CGFloat
    /// The image, kept on this Apple TV by `StreamBadgeImageStore` (it used to be downloaded
    /// again by `AsyncImage`, with a spinner, every time the card came on screen).
    @State private var image: UIImage?
    @State private var failed = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(badge: StreamBadgeFilter, scale: CGFloat, flatArtwork: Bool, gap: CGFloat = 1) {
        self.badge = badge
        self.scale = scale
        self.flatArtwork = flatArtwork
        self.gap = gap
        _image = State(initialValue: Self.imageURL(of: badge).flatMap {
            StreamBadgeImageStore.shared.cachedImage(for: $0)
        })
    }

    private static func imageURL(of badge: StreamBadgeFilter) -> URL? {
        let text = badge.imageURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : URL(string: text)
    }

    var body: some View {
        let imageURL = Self.imageURL(of: badge)
        let showBacking = !flatArtwork || imageURL == nil || failed

        Group {
            if let url = imageURL {
                ZStack {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else if failed {
                        fallbackText
                    }
                }
                .task(id: url) {
                    if let cached = StreamBadgeImageStore.shared.cachedImage(for: url) {
                        if image !== cached { image = cached }
                        return
                    }
                    let loaded = await StreamBadgeImageStore.shared.image(for: url)
                    guard !Task.isCancelled else { return }
                    image = loaded
                    failed = loaded == nil
                }
            } else {
                fallbackText
            }
        }
        .frame(minWidth: showBacking || gap >= 1 ? 54 * scale : 0, maxWidth: 150 * scale, minHeight: 30 * scale, maxHeight: 30 * scale)
        .padding(.horizontal, 6 * scale * (showBacking ? 1 : gap))
        .padding(.vertical, 4 * scale)
        .background(showBacking ? background : .clear)
        .overlay {
            if showBacking {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(border, lineWidth: border == .clear ? 0 : 1)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var fallbackText: some View {
        Text(badge.name)
            .font(.system(size: (16 * scale).rounded(), weight: .bold))
            .foregroundColor(color(from: badge.textColor) ?? .white)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private var background: Color {
        guard badge.tagStyle.caseInsensitiveCompare("filled") == .orderedSame,
              let color = color(from: badge.tagColor) else {
            return reduceTransparency ? Color(white: 0.18) : Color.white.opacity(0.10)
        }
        return color.opacity(reduceTransparency ? 1 : 0.84)
    }

    private var border: Color {
        color(from: badge.borderColor) ?? .clear
    }

    private func color(from raw: String) -> Color? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard value.count == 6 || value.count == 8,
              let number = UInt64(value, radix: 16) else { return nil }
        let alpha: Double
        let red: Double
        let green: Double
        let blue: Double
        if value.count == 8 {
            alpha = Double((number >> 24) & 0xff) / 255
            red = Double((number >> 16) & 0xff) / 255
            green = Double((number >> 8) & 0xff) / 255
            blue = Double(number & 0xff) / 255
        } else {
            alpha = 1
            red = Double((number >> 16) & 0xff) / 255
            green = Double((number >> 8) & 0xff) / 255
            blue = Double(number & 0xff) / 255
        }
        return Color(red: red, green: green, blue: blue, opacity: alpha)
    }
}

/// Settings → Streams → Show in player: the badges of the playing file,
/// under the player's title. They are matched once per file, from its name,
/// with the rules the stream list uses.
struct PlayerStreamBadgeStrip: View {
    let filename: String

    @AppStorage(SettingsKey.streamPlayerBadgeSource) private var badgeSource = ""
    @State private var badges = Badges()

    struct Badges: Equatable {
        var nuvio: [NuvioStreamBadge] = []
        var imported: [StreamBadgeFilter] = []
    }

    /// The transport buttons share the row, so the strip is kept short.
    private static let limit = 6

    var body: some View {
        HStack(spacing: 10) {
            ForEach(badges.nuvio, id: \.self) { badge in
                NuvioStreamBadgeView(badge: badge, scale: 0.9)
            }
            ForEach(Array(badges.imported.enumerated()), id: \.offset) { _, badge in
                TvStreamImportedBadge(badge: badge, scale: 0.9, flatArtwork: false)
            }
        }
        .task(id: "\(filename)\u{1f}\(badgeSource)") {
            badges = Self.badges(filename: filename, source: badgeSource)
        }
    }

    static func badges(filename: String, source: String) -> Badges {
        let settings = StreamBadgeSettingsStore.snapshot
        let stream = NuvioStream(url: nil, name: nil, description: nil, addonName: nil, filename: filename)
        let chosen = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasChosenPack = !chosen.isEmpty && settings.rules.imports.contains {
            $0.sourceUrl.caseInsensitiveCompare(chosen) == .orderedSame
        }
        if hasChosenPack {
            let rules = settings.rules.settingActive(sourceUrl: chosen)
            return Badges(imported: Array(StreamBadgeMatcher.matchedBadges(for: stream, rules: rules).prefix(limit)))
        }
        // Same as stream badges, also when the chosen pack has been removed.
        if settings.useNuvioBadges {
            return Badges(nuvio: Array(NuvioStreamBadge.badges(for: stream).prefix(limit)))
        }
        return Badges(imported: Array(StreamBadgeMatcher.matchedBadges(for: stream, rules: settings.rules).prefix(limit)))
    }
}
#endif

struct MobileDetailsContent: View {
    let uiState: DetailsUiState
    let onPlayClick: () -> Void
    let onWatchlistClick: () -> Void
    let onWatchedClick: () -> Void
    let onShareClick: () -> Void
    let onBack: () -> Void

    var body: some View {
        guard let meta = uiState.meta else { return AnyView(EmptyView()) }

        return AnyView(
            ZStack(alignment: .top) {
                ScrollView {
                    VStack(spacing: 0) {
                        // Background image with gradient
                        ZStack(alignment: .bottom) {
                            if let backgroundUrl = meta.backgroundUrl ?? meta.posterUrl {
                                AsyncImage(url: URL(string: backgroundUrl)) { image in
                                    image
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                } placeholder: {
                                    Color.black
                                }
                                .frame(height: 400)
                                .clipped()
                            }

                            // Gradient overlay
                            LinearGradient(
                                colors: [
                                    Color.clear,
                                    Color.black.opacity(0.6),
                                    Color.black
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 400)
                        }

                        // Content
                        VStack(alignment: .leading, spacing: 24) {
                            // Metadata info
                            MetadataInfo(meta: meta)

                            // Action buttons
                            ActionButtons(
                                onPlayClick: onPlayClick,
                                onWatchlistClick: onWatchlistClick,
                                onWatchedClick: onWatchedClick,
                                onShareClick: onShareClick,
                                isInWatchlist: uiState.isInWatchlist,
                                isWatched: uiState.isWatched
                            )

                            // Cast and Crew
                            CastCrewSection(
                                cast: meta.cast,
                                director: meta.director,
                                writer: meta.writer
                            )
                        }
                        .padding(24)
                        .background(Color.black)
                    }
                }
                .ignoresSafeArea(edges: .top)

                // Back button overlay
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.title2)
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .background(
                            Circle()
                                .fill(Color.black.opacity(0.5))
                        )
                }
                .buttonStyle(.plain)
                .padding(16)
            }
        )
    }
}

struct ErrorView: View {
    let error: String
    let onRetry: () -> Void
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text(L10n.string("common_error", fallback: "Error"))
                .font(.title)
                .foregroundColor(.red)

            Text(error)
                .font(.body)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 16) {
                Button(L10n.string("action_retry", fallback: "Retry"), action: onRetry)
                    .buttonStyle(.borderedProminent)

                Button(L10n.string("action_go_back", fallback: "Go Back"), action: onBack)
                    .buttonStyle(.bordered)
            }
        }
        .padding(32)
    }
}

/// The country in a title's info line. Metadata gives it as a two-letter code
/// ("US"), a three-letter code ("usa") or a name, sometimes several separated
/// by commas. The first one is shown, and a code is shown as its country's name.
enum DetailsCountryLabel {
    static func text(for raw: String?, locale: Locale = .current) -> String? {
        let parts = (raw ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = parts.first(where: { !$0.isEmpty }) else { return nil }
        guard first.range(of: "^[A-Za-z]{2,3}$", options: .regularExpression) != nil else {
            return first
        }
        let code = first.uppercased()
        return locale.localizedString(forRegionCode: code) ?? code
    }
}

/// The credit line above a title's synopsis, labelled with the role the
/// metadata actually gives.
///
/// A series' creator is only known from TMDB's "created by". Its writer and
/// director lists (from TMDB's crew or the add-on) are people who wrote or
/// directed episodes, so without a known creator they are shown as writers or
/// directors, never as the creator.
enum DetailsCreditLine {
    static let maxNames = 2

    /// Creator names from the TMDB people list: those credited as creator,
    /// never a cast member whose character happens to be called "Creator".
    static func creators(in people: [TmdbPersonMetadata]) -> [String] {
        people.filter { $0.credit == .creator }.map(\.name)
    }

    static func text(for meta: NuvioMeta, creators: [String]) -> String? {
        let creators = names(creators)
        let directors = names(meta.director)
        let writers = names(meta.writer)
        if meta.isSeries {
            if !creators.isEmpty { return line(.creator, creators) }
            if !writers.isEmpty { return line(.writer, writers) }
            if !directors.isEmpty { return line(.director, directors) }
        } else {
            if !directors.isEmpty { return line(.director, directors) }
            if !writers.isEmpty { return line(.writer, writers) }
        }
        return nil
    }

    enum Role { case creator, director, writer }

    private static func names(_ list: [String]?) -> [String] {
        (list ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func line(_ role: Role, _ names: [String]) -> String {
        let list = names.prefix(maxNames).joined(separator: ", ")
        let plural = names.count > 1
        switch (role, plural) {
        case (.creator, false):
            return L10n.format("details_credit_creator", fallback: "Creator: %@", list)
        case (.creator, true):
            return L10n.format("details_credit_creators", fallback: "Creators: %@", list)
        case (.director, false):
            return L10n.format("details_credit_director", fallback: "Director: %@", list)
        case (.director, true):
            return L10n.format("details_credit_directors", fallback: "Directors: %@", list)
        case (.writer, false):
            return L10n.format("details_credit_writer", fallback: "Writer: %@", list)
        case (.writer, true):
            return L10n.format("details_credit_writers", fallback: "Writers: %@", list)
        }
    }
}

enum DetailsSynopsis {
    static let maxLines = 5

    static func normalizedText(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func isTruncated(
        _ text: String,
        maxWidth: CGFloat,
        fontSize: CGFloat,
        font: AppFont = AppFontManager.shared.currentFont,
        maxLines: Int = maxLines
    ) -> Bool {
        guard let text = normalizedText(text), maxWidth > 1, maxLines > 0 else {
            return false
        }
        let uiFont = makeUIFont(size: fontSize, font: font)
        let attributed = NSAttributedString(
            string: text,
            attributes: [.font: uiFont]
        )
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let totalLength = attributed.length
        var startIndex = 0
        var lines = 0
        let width = Double(maxWidth)
        while startIndex < totalLength {
            let count = CTTypesetterSuggestLineBreak(typesetter, startIndex, width)
            guard count > 0 else { break }
            startIndex += count
            lines += 1
            if lines > maxLines {
                return true
            }
        }
        return false
    }

    private static func makeUIFont(size: CGFloat, font: AppFont) -> UIFont {
        switch font {
        case .inter:
            return AppFontManager.interUIFont(size: size, weight: .regular)
        case .rounded:
            let base = UIFont.systemFont(ofSize: size, weight: .regular)
            if let descriptor = base.fontDescriptor.withDesign(.rounded) {
                return UIFont(descriptor: descriptor, size: size)
            }
            return base
        case .system:
            return UIFont.systemFont(ofSize: size, weight: .regular)
        }
    }
}

extension DetailsScreen {
    static func seasonTitle(metaID: String, season: Int, seasonCount: Int) -> String {
        // AniList titles name each tab after its AniList entry; the year is drawn apart.
        if let label = AniListTitleIndex.tabLabel(metaID: metaID, season: season) {
            return label.name
        }
        if AnimeSource.isAnimeTitleID(metaID) {
            // AniList's entries aren't seasons.
            return seasonCount > 1
                ? L10n.format("details_part_format", fallback: "Part %d", season)
                : L10n.string("tmdb_episodes_title", fallback: "Episodes")
        }
        return season <= 0
            ? L10n.string("details_season_specials", fallback: "Specials")
            : L10n.format("season_number_format", fallback: "Season %d", season)
    }
}
