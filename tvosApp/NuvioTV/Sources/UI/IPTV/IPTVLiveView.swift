import SwiftUI
import Combine
import AVKit
import AetherEngine
import Darwin
import ImageIO
import OSLog

struct IPTVLoadedSourcePayload: Sendable {
    let source: IPTVSource
    let loadedAt: Date
    var channels: [IPTVChannel]
    var stalkerChannels: [IPTVStalkerChannel]
    var stalkerClient: IPTVStalkerClient?
    var addonChannels: [IPTVAddonChannel]
    var addonClient: IPTVAddonClient?
    var addonHasGuide: Bool
    var addonSupportsLimit: Bool = false
    var guideURLs: [URL]
    var guideNeedsSameOrigin: Bool

    var hasGuideSource: Bool {
        !guideURLs.isEmpty || (addonHasGuide && addonClient != nil)
    }
}

/// High-fidelity Live TV browsing, EPG guide, and source management.
struct IPTVLiveView: View {
    @MainActor final class LoadedCache {
        struct Entry {
            let profileID: String
            var payloadsBySourceID: [UUID: IPTVLoadedSourcePayload]
            var preparedLineup: IPTVPreparedLineup? = nil
            var preparedSourceIDs: [UUID] = []
            var guideByChannel: [String: [IPTVProgramme]]
            var guideNextRefresh: Date?
            var guideFailures: Int
            var guideUnavailable: Bool
        }

        static let lineupLifetime: TimeInterval = IPTVLineupDiskCache.freshLifetime
        private(set) var entry: Entry?

        func cachedPayload(profileID: String, source: IPTVSource, now: Date = Date()) -> IPTVLoadedSourcePayload? {
            guard let entry, entry.profileID == profileID,
                  let payload = entry.payloadsBySourceID[source.id],
                  payload.source == source,
                  now.timeIntervalSince(payload.loadedAt) < Self.lineupLifetime else {
                return nil
            }
            return payload
        }

        func validEntry(profileID: String, enabledSources: [IPTVSource], now: Date = Date()) -> Entry? {
            guard let entry else { return nil }
            guard entry.profileID == profileID else {
                clear()
                return nil
            }
            var validPayloads: [UUID: IPTVLoadedSourcePayload] = [:]
            var validPrefixes: [String] = []
            for source in enabledSources {
                if let payload = entry.payloadsBySourceID[source.id],
                   payload.source == source,
                   now.timeIntervalSince(payload.loadedAt) < Self.lineupLifetime {
                    validPayloads[source.id] = payload
                    validPrefixes.append(IPTVPreparedLineup.guidePrefix(for: source.id))
                }
            }
            guard !validPayloads.isEmpty else {
                return nil
            }
            let filteredGuide = entry.guideByChannel.filter { key, _ in
                validPrefixes.contains { key.hasPrefix($0) }
            }
            let orderedIDs = enabledSources.map(\.id)
            let matchesPrepared = validPayloads.count == enabledSources.count
                && entry.preparedSourceIDs == orderedIDs
            return Entry(
                profileID: profileID,
                payloadsBySourceID: validPayloads,
                preparedLineup: matchesPrepared ? entry.preparedLineup : nil,
                preparedSourceIDs: matchesPrepared ? entry.preparedSourceIDs : [],
                guideByChannel: filteredGuide,
                guideNextRefresh: validPayloads.count == enabledSources.count ? entry.guideNextRefresh : nil,
                guideFailures: entry.guideFailures,
                guideUnavailable: entry.guideUnavailable
            )
        }

        func store(_ entry: Entry) { self.entry = entry }
        func clear() { entry = nil }

        func updateGuide(
            profileID: String,
            guideByChannel: [String: [IPTVProgramme]],
            nextRefresh: Date?,
            failures: Int,
            unavailable: Bool
        ) {
            guard var entry, entry.profileID == profileID else { return }
            entry.guideByChannel = guideByChannel
            entry.guideNextRefresh = nextRefresh
            entry.guideFailures = failures
            entry.guideUnavailable = unavailable
            self.entry = entry
        }
    }

    let profileID: String
    let isActive: Bool
    let loadedCache: LoadedCache
    let onPlay: (URL, NuvioMeta, [String: String], [IPTVProgramme]) -> Void
    var onPlayVOD: ((URL, NuvioMeta, [String: String], String, NuvioVideo?, [NuvioVideo]) -> Void)? = nil
    var onOpenMultiview: ((IPTVMultiviewLaunchContext) -> Void)? = nil
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.amoledSurfaces) private var amoledSurfaces = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.useTopNavigation) private var useTopNavigation = false
    @State private var inlinePreviewPlayer: AVPlayer?
    @State private var inlinePreviewIsReady = false
    @State private var inlinePreviewChannelID: String?
    @State private var inlinePreviewStartedAt: Date?
    @State private var inlinePreviewTarget: IPTVInlinePreviewTarget?
    @State private var inlinePreviewFailureObserver: NSKeyValueObservation?
    @State private var stalkerPreviewTask: Task<Void, Never>?
    @State private var addonPreviewTask: Task<Void, Never>?
    @State private var inlineAetherPreviewController: IPTVInlineAetherPreviewController?
    @State private var inlineAetherPreviewIsReady = false
    @State private var inlinePreviewErrorMessage: String?
    @State private var fullscreenPreview: IPTVFullscreenPreview?
    @State private var isFullscreenPreviewTransitionActive = false
    @State private var fullscreenReturnChannelID: String?
    @State private var externalFullscreenReturnChannelID: String?
    @State private var sidebarFocusRequestID = UUID()
    @State private var previewFocusRequestID = UUID()
    @State private var searchFocusRequestID = UUID()
    @State private var guideFocusNowRequestID = UUID()
    @State private var vodFocusRequestID = UUID()
    @State private var sportsFocusRequestID = UUID()
    @State private var sourceLoadFocusRequestID = UUID()
    @State private var categoryFocusRequest: IPTVCategoryFocusRequest?
    @State private var favoriteFocusMemory = IPTVFavoriteFocusMemory()
    @State private var channelFocusRequest: IPTVChannelFocusRequest?

    // Portal VOD (Movies & Series) State
    @State private var vodMovies: [IPTVVODItem] = []
    @State private var vodSeries: [IPTVVODItem] = []
    @State private var selectedVODSourceID: UUID? = nil
    @State private var vodLoadedSignatureByKind: [IPTVVODKind: String] = [:]
    @State private var vodLoadingKind: IPTVVODKind?
    @State private var vodLoadingCategoryName: String?
    @State private var vodErrorMessage: String?
    @State private var vodSelectedCategory: String = allCategoriesID
    @State private var vodSearchText = ""
    @State private var vodFocusedItem: IPTVVODItem?
    @State private var activeSeriesItem: IPTVVODItem?
    @State private var activeSeriesDetails: IPTVVODSeriesDetails?
    @State private var activeSeriesLoading = false
    @State private var activeSeriesSelectedSeason: Int = 1
    @State private var vodLoadTask: Task<Void, Never>?
    @State private var vodCategoryLoadTask: Task<Void, Never>?
    @State private var vodAvailabilityProbeTask: Task<Void, Never>?
    @State private var vodSeriesDetailTask: Task<Void, Never>?
    @State private var vodPlayTask: Task<Void, Never>?
    @State private var vodIsResolvingPlayback = false
    @State private var hasAvailableVODMovies = false
    @State private var hasAvailableVODSeries = false
    @State private var vodCategoryPreferencesByKind: [IPTVVODKind: IPTVCategoryPreferences] = [:]
    @State private var showingHiddenVODCategories = false
    @State private var showingVODCategoryManager = false
    @State private var vodCategoryManagerKind: IPTVVODKind = .movie
    @State private var renamingVODCategoryID: String?
    @State private var vodCategoryNameDraft = ""
    @State private var sportsPreferences: IPTVSportsPreferences = .defaults
    @AppStorage(SettingsKey.showLiveTVHomeRow) private var showLiveTVHomeRow = true

    fileprivate static let allCategoriesID = "Alle"
    fileprivate static let combinedCategoryPreferencesID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    // MARK: - Navigation & Filters
    @State private var activeSidebarItem: IPTVNavTab = .liveTV
    @State private var selectedCategory: String = allCategoriesID
    @State private var selectedSourceFilterID: UUID? = nil
    @State private var showingHiddenCategories = false
    @State private var showingHiddenChannels = false
    @State private var renamingCategoryID: String?
    @State private var categoryNameDraft = ""
    @State private var isCategoryNameEditing = false
    @State private var categoryPreferences = IPTVCategoryPreferences.empty
    @State private var channelPreferences = IPTVChannelPreferences.empty
    @State private var renamingChannel: IPTVBaseChannel?
    @State private var channelNameDraft = ""
    @State private var showingCredentialsModal = false
    @State private var showingPhoneSetupSheet = false
    @AppStorage("iptv.groupDuplicateChannels") private var groupDuplicateChannels = true

    // MARK: - Sources & Core Data
    @State private var sources: [IPTVSource] = []
    @State private var sourcesLoaded = false
    @State private var loadedSourcesByID: [UUID: IPTVLoadedSourcePayload] = [:]
    @State private var preparedLineup = IPTVPreparedLineup.empty
    @State private var cachedAllCategories: [String] = [allCategoriesID]
    @State private var cachedCategoryChooserGroups: [String] = []
    @State private var cachedHasHiddenCategoryGroups = false
    @State private var cachedVisibleChannels: [IPTVIndexedChannel] = []
    @State private var loadingSourceIDs: Set<UUID> = []

    // Credentials / Source Editor State
    @State private var editingID: UUID?
    @State private var sourceName = ""
    @State private var sourceURL = ""
    @State private var sourceKind: IPTVSource.Kind = .xtream
    @State private var username = ""
    @State private var password = ""
    @State private var mac = ""
    @State private var addonCatalogID = ""
    @State private var addonCatalogType = ""
    @State private var addonDisplayName = ""
    @State private var discoveredAddonChoices: [IPTVAddonCatalogChoice] = []
    @State private var isDiscoveringAddonChoices = false
    @State private var hasLoadedAddonChoices = false
    @State private var addonDiscoveryTask: Task<Void, Never>?
    @State private var transportPreference: IPTVTransportPreference = .automatic
    @State private var customEPGURL = ""
    @State private var epgTimeOffsetHours: Double = 0
    @State private var customUserAgent = ""
    @State private var epgNameMatchingEnabled = true

    // Network / Async State
    @State private var errorMessage: String?
    @State private var loading = false
    @State private var loadTask: Task<Void, Never>?
    @State private var stalkerPlayTask: Task<Void, Never>?
    @State private var addonPlayTask: Task<Void, Never>?
    @State private var requestID = UUID()
    @State private var latestXtreamDiagnostic: String?
    @State private var sourceLoadStatus: IPTVSourceLoadStatus?
    @State private var guideTask: Task<Void, Never>?
    @State private var guideByChannel: [String: [IPTVProgramme]] = [:]
    @State private var guideRevision = 0
    @State private var guideUnavailable = false
    @State private var guideNow = Date()
    /// When the guide is due to be fetched again (see IPTVGuideRefreshPolicy),
    /// how many loads in a row failed, and the load the guide may still come from.
    @State private var guideNextRefresh: Date?
    @State private var guideFailures = 0
    @State private var guideRequestID: UUID?
    @State private var guidePageStartOverride: Date?
    @State private var selectedGuideProgramme: IPTVProgramme?
    @State private var selectedGuideChannelID: String?
    @State private var guideTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        formatter.locale = AppLocaleManager.shared.locale
        return formatter
    }()
    @State private var guideDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = AppLocaleManager.shared.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    // Channel Selection & Favorites
    @State private var selectedChannelID: String?
    @State private var favorites: Set<String> = []
    @State private var favoriteOrder: [String] = []
    @State private var favoriteKeys: [String: String] = [:]
    @State private var recentChannelKeys: [String] = []
    @State private var searchText = ""

    private let store = IPTVSourceStore()
    private let loader = IPTVPlaylistLoader()
    private let xtream = IPTVXtreamClient()
    private let guideLoader = IPTVGuideLoader()
    private let guideClock = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
    private let guidePageDuration: TimeInterval = 4 * 60 * 60
#if NUVIO_SIDEBAR_WATCHDOG
    private static let sidebarLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pyksel.nuviotvos", category: "SidebarWatchdog")

    private final class GuideLoadWatchdog: @unchecked Sendable {
        private struct Snapshot {
            let baselineMB: Double?
            let latestMB: Double?
            let peakMB: Double?
            let endMB: Double?
            let sampleCount: Int
            let unavailableSamples: Int
            let firstListingsMs: Int?
        }

        private let startedAt: TimeInterval
        private let token: String
        private let cachedGuidePresent: Bool
        private let logger: Logger
        private let lock = NSLock()
        private var timer: DispatchSourceTimer?
        private var baselineMB: Double?
        private var latestMB: Double?
        private var peakMB: Double?
        private var endMB: Double?
        private var sampleCount = 0
        private var unavailableSamples = 0
        private var firstListingsMs: Int?
        private var lastProgressAt: TimeInterval = 0
        private var finished = false

        init(startedAt: TimeInterval, token: String, cachedGuidePresent: Bool, logger: Logger) {
            self.startedAt = startedAt
            self.token = token
            self.cachedGuidePresent = cachedGuidePresent
            self.logger = logger

            let startFootprint = Self.physicalFootprintMB()
            lock.lock()
            baselineMB = startFootprint
            latestMB = startFootprint
            peakMB = startFootprint
            if startFootprint == nil {
                unavailableSamples = 1
            } else {
                sampleCount = 1
            }
            lock.unlock()
            let baseline = startFootprint.map(Self.formattedMB) ?? "unavailable"
            logger.notice("guide watchdog start token=\(self.token, privacy: .public) baselineMiB=\(baseline, privacy: .public) cachedGuide=\(self.cachedGuidePresent, privacy: .public)")

            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.sample() }
            self.timer = timer
            timer.resume()
        }

        deinit {
            timer?.cancel()
        }

        func recordFirstListingsIfNeeded(programmeCount: Int) {
            guard programmeCount > 0 else { return }
            lock.lock()
            if firstListingsMs == nil {
                firstListingsMs = Int(max(0, ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
            }
            lock.unlock()
        }

        func finish(status: String) {
            let endFootprint = Self.physicalFootprintMB()
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startedAt)
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            endMB = endFootprint
            if let endFootprint {
                latestMB = endFootprint
                peakMB = max(peakMB ?? endFootprint, endFootprint)
                sampleCount += 1
            } else {
                unavailableSamples += 1
            }
            finished = true
            let snapshot = makeSnapshotLocked()
            lock.unlock()

            timer?.cancel()
            timer = nil
            let durationMs = Int(elapsed * 1_000)
            let firstListings = snapshot.firstListingsMs.map(String.init) ?? "none"
            let baseline = snapshot.baselineMB.map(Self.formattedMB) ?? "unavailable"
            let peak = snapshot.peakMB.map(Self.formattedMB) ?? "unavailable"
            let end = snapshot.endMB.map(Self.formattedMB) ?? "unavailable"
            let peakDelta = Self.deltaText(peak: snapshot.peakMB, baseline: snapshot.baselineMB)
            logger.notice("guide watchdog summary token=\(self.token, privacy: .public) status=\(status, privacy: .public) cachedGuide=\(self.cachedGuidePresent, privacy: .public) durationMs=\(durationMs, privacy: .public) firstListingsMs=\(firstListings, privacy: .public) baselineMiB=\(baseline, privacy: .public) processWidePeakMiB=\(peak, privacy: .public) endMiB=\(end, privacy: .public) peakMinusBaselineMiB=\(peakDelta, privacy: .public) samples=\(snapshot.sampleCount, privacy: .public) unavailableSamples=\(snapshot.unavailableSamples, privacy: .public)")
        }

        private func sample() {
            let footprint = Self.physicalFootprintMB()
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startedAt)
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            if let footprint {
                latestMB = footprint
                peakMB = max(peakMB ?? footprint, footprint)
                sampleCount += 1
            } else {
                unavailableSamples += 1
            }
            guard elapsed - lastProgressAt >= 5 else {
                lock.unlock()
                return
            }
            lastProgressAt = elapsed
            let snapshot = makeSnapshotLocked()
            lock.unlock()

            let elapsedMs = Int(elapsed * 1_000)
            let current = snapshot.latestMB.map(Self.formattedMB) ?? "unavailable"
            let baseline = snapshot.baselineMB.map(Self.formattedMB) ?? "unavailable"
            let peak = snapshot.peakMB.map(Self.formattedMB) ?? "unavailable"
            let firstListings = snapshot.firstListingsMs.map(String.init) ?? "none"
            let peakDelta = Self.deltaText(peak: snapshot.peakMB, baseline: snapshot.baselineMB)
            logger.notice("guide watchdog progress token=\(self.token, privacy: .public) elapsedMs=\(elapsedMs, privacy: .public) firstListingsMs=\(firstListings, privacy: .public) footprintMiB=\(current, privacy: .public) baselineMiB=\(baseline, privacy: .public) processWidePeakMiB=\(peak, privacy: .public) peakMinusBaselineMiB=\(peakDelta, privacy: .public) samples=\(snapshot.sampleCount, privacy: .public) unavailableSamples=\(snapshot.unavailableSamples, privacy: .public)")
        }

        private func makeSnapshotLocked() -> Snapshot {
            Snapshot(
                baselineMB: baselineMB,
                latestMB: latestMB,
                peakMB: peakMB,
                endMB: endMB,
                sampleCount: sampleCount,
                unavailableSamples: unavailableSamples,
                firstListingsMs: firstListingsMs
            )
        }

        private static func formattedMB(_ value: Double) -> String {
            String(format: "%.1f", value)
        }

        private static func deltaText(peak: Double?, baseline: Double?) -> String {
            guard let peak, let baseline else { return "unavailable" }
            return formattedMB(peak - baseline)
        }

        private static func physicalFootprintMB() -> Double? {
            var vmInfo = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &vmInfo) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            guard result == KERN_SUCCESS else { return nil }
            return Double(vmInfo.phys_footprint) / (1024 * 1024)
        }
    }
#endif

    var body: some View {
        let activeChannel = activeSelectedChannel
        let activeEPG = activeChannel.map { epgSnapshot(for: $0) }
        let previewRequest = activeChannel.flatMap { eligibleInlinePreviewRequest(for: $0) }
        let showSourceBadge = enabledSources.count > 1
        let activeCategoryLabel: String? = activeChannel.map { channel in
            let baseLabel = categoryPreferences.customNames[channel.group] ?? channel.category
            if showSourceBadge,
               !channel.sourceName.isEmpty,
               baseLabel.caseInsensitiveCompare(channel.sourceName) != .orderedSame {
                return "\(baseLabel) • \(channel.sourceName)"
            }
            return baseLabel
        }

        return ZStack {
            // Background
            Self.backgroundColor(amoled: amoled, bodyColor: bodyColor)
                .ignoresSafeArea()

            HStack(alignment: .top, spacing: 28) {
                // MARK: 1. Left Sidebar Navigation
                IPTVSidebarView(
                    visibleTabs: visibleSidebarTabs,
                    activeSidebarItem: activeSidebarItem,
                    loading: loading,
                    loadingText: sidebarLoadingText,
                    isActive: isActive,
                    focusSidebarRequestID: sidebarFocusRequestID,
                    onSelect: { handleSidebarSelection($0, moveFocusToContent: true) }
                )
                .frame(width: 280)
                .frame(maxHeight: .infinity)

                // MARK: 2. Main Content Area
                VStack(alignment: .leading, spacing: 14) {
                    if activeSidebarItem == .movies || activeSidebarItem == .series {
                        let vodKind: IPTVVODKind = activeSidebarItem == .series ? .series : .movie
                        let portals = vodPortalSources
                        let selectedSources = activeVODSources(for: vodKind)
                        let availableCategoryNames = IPTVVODLibraryIndex.shared.categories(
                            for: selectedSources.map(\.id),
                            kind: vodKind,
                            profileID: profileID
                        ).map(\.title)
                        IPTVVODBrowserView(
                            kind: vodKind,
                            portalSources: portals,
                            selectedSourceID: resolvedVODSourceID,
                            allItems: vodKind == .movie ? vodMovies : vodSeries,
                            availableCategoryNames: availableCategoryNames,
                            categoryPreferences: vodCategoryPreferences(for: vodKind),
                            showingHiddenCategories: showingHiddenVODCategories,
                            isLoading: vodLoadingKind == vodKind,
                            loadingCategoryName: vodLoadingCategoryName,
                            errorMessage: vodErrorMessage,
                            isResolvingPlayback: vodIsResolvingPlayback,
                            selectedCategory: $vodSelectedCategory,
                            searchText: $vodSearchText,
                            focusedItem: $vodFocusedItem,
                            activeSeriesItem: activeSeriesItem,
                            activeSeriesDetails: activeSeriesDetails,
                            activeSeriesLoading: activeSeriesLoading,
                            activeSeriesSelectedSeason: $activeSeriesSelectedSeason,
                            allCategoriesID: Self.allCategoriesID,
                            cardSurfaceFill: cardSurfaceFill,
                            focusRequestID: vodFocusRequestID,
                            isActive: isActive,
                            onSelectSource: { sourceID in selectVODSource(sourceID, kind: vodKind) },
                            onSelectCategory: { category in selectVODCategory(category, kind: vodKind) },
                            onMoveCategory: { groupID, offset in moveVODCategory(groupID, by: offset, kind: vodKind) },
                            onSetCategoryHidden: { hidden, groupID in setVODCategoryHidden(hidden, groupID: groupID, kind: vodKind) },
                            onBeginCategoryRename: { groupID in beginVODCategoryRename(groupID, kind: vodKind) },
                            onToggleShowingHiddenCategories: { showingHiddenVODCategories.toggle() },
                            onOpenCategoryManager: {
                                vodCategoryManagerKind = vodKind
                                showingVODCategoryManager = true
                            },
                            onRefresh: { loadActiveVOD(kind: vodKind, force: true) },
                            onSelectItem: handleSelectVODItem,
                            onDismissSeries: dismissActiveSeries,
                            onPlayEpisode: playVODEpisode,
                            onOpenCredentials: {
                                resetSourceEditor()
                                showingCredentialsModal = true
                            },
                            onExitToSidebar: returnToSidebarCurrentTab
                        )
                    } else if activeSidebarItem == .sourceLoad, let status = sourceLoadStatus {
                        IPTVSourceLoadTabView(
                            status: status,
                            focusRequestID: sourceLoadFocusRequestID,
                            onKeepInBackground: {
                                handleSidebarSelection(.liveTV, moveFocusToContent: true)
                            },
                            onDismissResult: {
                                sourceLoadStatus = nil
                                handleSidebarSelection(.liveTV, moveFocusToContent: true)
                            },
                            onEditSource: status.editableSource.map { editable in
                                {
                                    edit(editable)
                                    if !sources.contains(where: { $0.id == editable.id }) {
                                        editingID = nil
                                    }
                                }
                            },
                            onExitToSidebar: returnToSidebarCurrentTab
                        )
                    } else if activeSidebarItem == .sportsNow {
                        IPTVSportsHubView(
                            profileID: profileID,
                            channels: preparedLineup.baseChannels,
                            epgSportsChannels: liveEPGSportsChannels,
                            guideByChannel: guideByChannel,
                            guideNow: guideNow,
                            cardSurfaceFill: cardSurfaceFill,
                            isActive: isActive,
                            focusRequestID: sportsFocusRequestID,
                            sportsPreferences: sportsPreferences,
                            onUpdateSportsPreferences: { updated in
                                sportsPreferences = updated
                                IPTVSportsPreferencesStore.save(
                                    updated,
                                    defaults: ProfileSettings.store(for: profileID),
                                    profileID: profileID
                                )
                            },
                            onOpenSettings: {
                                resetSourceEditor()
                                showingCredentialsModal = true
                            },
                            onTuneChannel: { channel in
                                playChannel(channel)
                            },
                            onExitToSidebar: returnToSidebarCurrentTab
                        )
                    } else {
                    // Top Source & Category Filter Pills (lazy & equatable)
                    if enabledSources.count > 1 && activeSidebarItem != .favorites && activeSidebarItem != .recent {
                        IPTVSourcePillsRow(
                            sources: enabledSources,
                            selectedSourceID: selectedSourceFilterID,
                            onSelect: { sourceID in
                                guard selectedSourceFilterID != sourceID else { return }
                                selectedSourceFilterID = sourceID
                                cancelCategoryRename()
                                if selectedCategory != Self.allCategoriesID,
                                   !activeBaseCategoryGroups.contains(selectedCategory) {
                                    selectedCategory = Self.allCategoriesID
                                }
                                recomputeCategories()
                                recomputeVisibleChannels()
                            }
                        )
                        .equatable()
                    }

                    IPTVCategoryPillsRow(
                        categories: cachedAllCategories,
                        selectedCategory: selectedCategory,
                        customNames: categoryPreferences.customNames,
                        onSelect: selectCategory
                    )
                    .equatable()

                    if activeSidebarItem == .guide {
                        IPTVTimeGuideView(
                            visibleChannels: cachedVisibleChannels,
                            baseChannelsByID: preparedLineup.baseChannelsByID,
                            hasGuideIDs: preparedLineup.hasGuideIDs || !guideByChannel.isEmpty,
                            selectedCategory: selectedCategory,
                            hiddenGroupIDs: categoryPreferences.hiddenGroupIDs,
                            guideByChannel: guideByChannel,
                            guideRevision: guideRevision,
                            guideNow: guideNow,
                            guidePageStart: guidePageStart,
                            guidePageEnd: guidePageEnd,
                            guidePageDuration: guidePageDuration,
                            canBrowseGuideEarlier: canBrowseGuideEarlier,
                            canBrowseGuideLater: canBrowseGuideLater,
                            isLoadingGuide: guideTask != nil,
                            guideFailures: guideFailures,
                            guideUnavailable: guideUnavailable,
                            selectedGuideURLsIsEmpty: !hasConfiguredGuideSource,
                            selectedGuideProgramme: $selectedGuideProgramme,
                            selectedGuideChannelID: $selectedGuideChannelID,
                            guideTimeFormatter: guideTimeFormatter,
                            guideDateFormatter: guideDateFormatter,
                            cardSurfaceFill: cardSurfaceFill,
                            isActive: isActive,
                            focusNowRequestID: guideFocusNowRequestID,
                            onMoveGuidePage: moveGuidePage,
                            onResetGuideNow: { guidePageStartOverride = nil },
                            onRetryGuide: retryGuide,
                            onTuneChannel: { channel in
                                selectChannelForPreview(channel, openFullscreenIfAlreadyPreviewing: false)
                                activeSidebarItem = .liveTV
                                selectedGuideProgramme = nil
                                selectedGuideChannelID = nil
                                recomputeVisibleChannels()
                                focusPreviewAfterGuideTune(channelID: channel.id)
                            },
                            onPlayCatchup: { channel, programme in
                                playCatchup(channel: channel, programme: programme)
                            },
                            onRecord: { channel, programme, toNAS in
                                record(channel: channel, programme: programme, toNAS: toNAS)
                            },
                            onExitToSidebar: returnToSidebarCurrentTab
                        )
                    } else {
                        // Two-column content: Channel List + Detail & Schedule Stack
                        HStack(alignment: .top, spacing: 20) {
                            // Left Column: Channel List Card
                            IPTVChannelListCard(
                                sectionTitle: sectionTitle,
                                emptySectionMessage: emptySectionMessage,
                                activeSidebarItem: activeSidebarItem,
                                selectedCategory: selectedCategory,
                                isChoosingCategory: isChoosingCategory,
                                hasHiddenCategoryGroups: cachedHasHiddenCategoryGroups,
                                showingHiddenCategories: showingHiddenCategories,
                                categoryChooserGroups: cachedCategoryChooserGroups,
                                categoryPreferences: categoryPreferences,
                                renamingCategoryID: renamingCategoryID,
                                categoryNameDraft: $categoryNameDraft,
                                isCategoryNameEditing: $isCategoryNameEditing,
                                searchText: $searchText,
                                visibleChannels: cachedVisibleChannels,
                                selectedChannelID: selectedChannelID,
                                favorites: favorites,
                                favoriteKeys: favoriteKeys,
                                hiddenChannelKeys: channelPreferences.hiddenChannelKeys,
                                sortOrder: channelPreferences.sortOrder,
                                guideByChannel: guideByChannel,
                                guideRevision: guideRevision,
                                guideNow: guideNow,
                                cardSurfaceFill: cardSurfaceFill,
                                isActive: isActive,
                                searchFocusRequestID: searchFocusRequestID,
                                channelFocusRequest: channelFocusRequest,
                                favoriteFocusMemory: favoriteFocusMemory,
                                categoryFocusRequest: categoryFocusRequest,
                                onToggleShowingHiddenCategories: {
                                    showingHiddenCategories.toggle()
                                    recomputeCategories()
                                },
                                onCycleSortOrder: {
                                    setChannelSortOrder(channelPreferences.sortOrder.next)
                                },
                                onCommitCategoryRename: commitCategoryRename,
                                onSelectCategory: selectCategory,
                                onMoveCategory: moveCategory,
                                onSetCategoryHidden: setCategoryHidden,
                                onBeginCategoryRename: beginCategoryRename,
                                onSelectChannel: { channel in selectChannelForPreview(channel) },
                                onPlayChannel: playChannel,
                                onToggleFavorite: toggleFavorite,
                                onMoveFavorite: moveFavorite,
                                onSetChannelHidden: setChannelHidden,
                                onBeginChannelRename: beginChannelRename,
                                onAddToMultiview: { channel in
                                    addToMultiview(channel)
                                }
                            )
                            .frame(width: 415)
                            .frame(maxHeight: .infinity)

                            // Right Column: Preview + Schedule
                            VStack(alignment: .leading, spacing: 14) {
                                let isPreviewActiveForChannel = previewRequest != nil
                                    && inlinePreviewChannelID == activeChannel?.id
                                let isPreviewReady = inlinePreviewIsReady || inlineAetherPreviewIsReady
                                let isPreviewLoading = isPreviewActiveForChannel
                                    && !isPreviewReady
                                    && !isFullscreenPreviewTransitionActive
                                    && inlinePreviewErrorMessage == nil

                                IPTVLivePreviewCard(
                                    activeChannel: activeChannel,
                                    activeEPG: activeEPG,
                                    categoryLabel: activeCategoryLabel,
                                    inlinePreviewPlayer: inlinePreviewPlayer,
                                    inlineAetherPreviewController: inlineAetherPreviewController,
                                    inlineAetherPreviewIsReady: inlineAetherPreviewIsReady,
                                    isPreviewLoading: isPreviewLoading,
                                    previewStartedAt: inlinePreviewStartedAt,
                                    previewErrorMessage: isPreviewActiveForChannel ? inlinePreviewErrorMessage : nil,
                                    isFullscreenPreviewTransitionActive: isFullscreenPreviewTransitionActive,
                                    loading: loading,
                                    sourcesIsEmpty: sources.isEmpty,
                                    errorMessage: errorMessage,
                                    cardSurfaceFill: cardSurfaceFill,
                                    previewBackdropFill: previewBackdropFill,
                                    focusRequestID: previewFocusRequestID,
                                    onPlay: playChannel,
                                    onMarkInlinePreviewReady: markInlinePreviewReady,
                                    onOpenCredentials: {
                                        resetSourceEditor()
                                        showingCredentialsModal = true
                                    },
                                    onOpenAddonImport: openAddonImportModal
                                )
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                                IPTVScheduleEPGCard(
                                    activeChannelName: activeChannel?.name,
                                    activeEPG: activeEPG,
                                    cardSurfaceFill: cardSurfaceFill
                                )
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .focusSection()
                .onExitCommand(perform: (activeSidebarItem == .guide || activeSidebarItem == .movies || activeSidebarItem == .series || activeSidebarItem == .sportsNow || activeSidebarItem == .sourceLoad) ? nil : returnToSidebarCurrentTab)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.leading, 48)
            .padding(.trailing, 48)
            .padding(.top, 22)
            .padding(.bottom, (activeSidebarItem == .sportsNow || activeSidebarItem == .sourceLoad) ? 0 : 22)
            .ignoresSafeArea(.container, edges: (activeSidebarItem == .sportsNow || activeSidebarItem == .sourceLoad) ? .bottom : [])
        }
        .background {
            TopBarEntryFocusObserver(
                isEnabled: isTopBarEntryObserverEnabled,
                onEnterFromTopBar: returnToSidebarCurrentTab
            )
            .frame(width: 0, height: 0)
        }
        .sheet(isPresented: $showingCredentialsModal) {
            credentialsModalView
        }
        .sheet(isPresented: $showingVODCategoryManager) {
            vodCategoryManagerSheetView
        }
        .alert(
            L10n.string("iptv_rename_category_title", fallback: "Rename category"),
            isPresented: Binding(
                get: { renamingVODCategoryID != nil },
                set: { presented in
                    if !presented { renamingVODCategoryID = nil }
                }
            )
        ) {
            TextField(L10n.string("iptv_category_name_placeholder", fallback: "Category name"), text: $vodCategoryNameDraft)
            Button(L10n.string("action_save", fallback: "Save")) {
                commitVODCategoryRename()
            }
            Button(L10n.string("iptv_reset_name", fallback: "Reset"), role: .destructive) {
                if let groupID = renamingVODCategoryID {
                    vodCategoryNameDraft = groupID
                    commitVODCategoryRename()
                }
                renamingVODCategoryID = nil
            }
            Button(L10n.string("action_cancel", fallback: "Cancel"), role: .cancel) {
                renamingVODCategoryID = nil
            }
        }
        .sheet(isPresented: $showingPhoneSetupSheet) {
            IPTVPhoneSetupSheet(
                onSourceImported: { imported in
                    showingPhoneSetupSheet = false
                    if let url = URL(string: imported.playlistURL) {
                        addOrUpdateSource(imported, url: url, showLoadTab: true)
                    }
                },
                onClose: {
                    showingPhoneSetupSheet = false
                }
            )
        }
        .alert(
            L10n.string("iptv_rename_channel_title", fallback: "Rename channel"),
            isPresented: Binding(
                get: { renamingChannel != nil },
                set: { presented in
                    if !presented { renamingChannel = nil }
                }
            )
        ) {
            TextField(L10n.string("iptv_channel_name_placeholder", fallback: "Channel name"), text: $channelNameDraft)
            Button(L10n.string("action_save", fallback: "Save")) {
                commitChannelRename()
            }
            Button(L10n.string("iptv_reset_name", fallback: "Reset"), role: .destructive) {
                if let target = renamingChannel {
                    channelNameDraft = ""
                    commitChannelRename(for: target)
                }
                renamingChannel = nil
            }
            Button(L10n.string("action_cancel", fallback: "Cancel"), role: .cancel) {
                renamingChannel = nil
            }
        }
        .onChange(of: groupDuplicateChannels) { _, _ in
            guard !loadedSourcesByID.isEmpty else { return }
            Task { @MainActor in
                await rebuildLineupFromLoadedSources(preserveSelection: true)
            }
        }
        .onChange(of: showingHiddenChannels) { _, _ in
            recomputeVisibleChannels()
        }
        .onAppear {
            // A local full-screen player can cause this view to reappear while
            // its inline AVPlayer session is still alive. Keep that session and
            // its source state intact on the way back.
            guard !isFullscreenPreviewTransitionActive,
                  inlinePreviewPlayer == nil,
                  inlineAetherPreviewController?.activeChannelID == nil else { return }
            restoreSources()
        }
        .onChange(of: activeCategoryPreferencesScopeID) { _, scopeID in
            selectedCategory = Self.allCategoriesID
            showingHiddenCategories = false
            cancelCategoryRename()
            loadCategoryPreferences(for: scopeID)
        }
        .onChange(of: searchText) { _, _ in
            if activeSidebarItem == .search {
                recomputeVisibleChannels()
            }
        }
        .onReceive(guideClock) { now in
            guard isActive, scenePhase == .active else { return }
            if !guideByChannel.isEmpty || activeSidebarItem == .guide {
                guideNow = now
                if activeSidebarItem == .sportsNow || activeSidebarItem == .search {
                    recomputeVisibleChannels()
                }
            }
            refreshGuideIfDue(now: now)
        }
        .onChange(of: previewRequest, initial: true) { _, request in
            updateInlinePreview(for: request)
        }
        .onReceive(IPTVLivePreviewHandoffStore.shared.$returnGeneration) { _ in
            resumeInlinePreviewAfterFullscreenReturnIfNeeded()
        }
        .onChange(of: enabledSources) { _, _ in
            refreshVODAvailability(probeIfMissing: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: IPTVVODLibraryIndex.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshVODAvailability(probeIfMissing: false)
            refreshLoadedVODItemsFromIndexIfNeeded()
        }
        .onDisappear {
            if isFullscreenPreviewTransitionActive && isActive && scenePhase == .active { return }
            if IPTVLivePreviewHandoffStore.shared.activeFullscreenChannelID == nil {
                externalFullscreenReturnChannelID = nil
                IPTVLivePreviewHandoffStore.shared.discardReturn()
            }
            inlinePreviewChannelID = nil
            stopInlinePreview(releaseAetherEngine: true)
            cancelSourceAndGuideWork()
        }
        .onReceive(NotificationCenter.default.publisher(for: IPTVHomeLiveSnapshotStore.pendingNotification).receive(on: RunLoop.main)) { _ in
            consumePendingAutoTuneIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: IPTVHomeLiveSnapshotStore.favoritesNotification).receive(on: RunLoop.main)) { changed in
            guard changed.object as? String == profileID, sourcesLoaded else { return }
            let store = IPTVFavoritesStore(defaults: ProfileSettings.store(for: profileID))
            favorites = store.load()
            favoriteOrder = store.loadOrder()
            recomputeVisibleChannels()
        }
        .onChange(of: isActive) { _, active in
            if !active {
                discardInlinePreviewForExternalExit()
                cancelSourceAndGuideWork()
                if externalFullscreenReturnChannelID == nil
                    || IPTVLivePreviewHandoffStore.shared.activeFullscreenChannelID != externalFullscreenReturnChannelID {
                    externalFullscreenReturnChannelID = nil
                    IPTVLivePreviewHandoffStore.shared.discardReturn()
                }
            } else if scenePhase == .active {
                restoreSources()
                resumeInlinePreviewAfterFullscreenReturnIfNeeded()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                externalFullscreenReturnChannelID = nil
                IPTVLivePreviewHandoffStore.shared.discardReturn()
                discardInlinePreviewForExternalExit()
                cancelSourceAndGuideWork()
            } else if isActive {
                restoreSources()
                resumeInlinePreviewAfterFullscreenReturnIfNeeded()
            }
        }
        .fullScreenCover(item: $fullscreenPreview, onDismiss: fullscreenPreviewDidDismiss) { preview in
            AVPlayerFullscreenOverlay(
                player: preview.player,
                title: preview.channelTitle,
                year: nil,
                isLive: true,
                isReady: true,
                liveProgrammes: preview.programmes,
                liveStartedAt: preview.startedAt,
                onTrailerReady: {},
                onDismiss: requestFullscreenPreviewDismissal
            )
        }
    }

    // MARK: - Navigation Tabs
    enum IPTVNavTab: String, CaseIterable {
        case search
        case liveTV
        case movies
        case series
        case sportsNow
        case guide
        case channels
        case favorites
        case categories
        case recent
        case sourceLoad
        case settings

        var title: String {
            switch self {
            case .search: return L10n.string("nav_search", fallback: "Search")
            case .liveTV: return L10n.string("nav_live_tv", fallback: "Live TV")
            case .movies: return L10n.string("iptv_vod_movies_title", fallback: "Movies")
            case .series: return L10n.string("iptv_vod_series_title", fallback: "Series")
            case .sportsNow: return L10n.string("iptv_nav_sports_now", fallback: "Sports Hub")
            case .guide: return L10n.string("iptv_nav_guide", fallback: "TV guide")
            case .channels: return L10n.string("iptv_nav_channels", fallback: "Channel list")
            case .favorites: return L10n.string("iptv_nav_favorites", fallback: "Favorites")
            case .categories: return L10n.string("iptv_nav_categories", fallback: "Categories")
            case .recent: return L10n.string("iptv_nav_recent", fallback: "Recently watched")
            case .sourceLoad: return L10n.string("iptv_nav_source_load", fallback: "Source status")
            case .settings: return L10n.string("nav_settings", fallback: "Settings")
            }
        }

        var icon: String {
            switch self {
            case .search: return "magnifyingglass"
            case .liveTV: return "tv"
            case .movies: return "film"
            case .series: return "play.rectangle.on.rectangle"
            case .sportsNow: return "sportscourt"
            case .guide: return "calendar"
            case .channels: return "list.bullet"
            case .favorites: return "heart"
            case .categories: return "square.grid.2x2"
            case .recent: return "clock"
            case .sourceLoad: return "arrow.triangle.2.circlepath"
            case .settings: return "gearshape"
            }
        }
    }

    private var visibleSidebarTabs: [IPTVNavTab] {
        IPTVLiveFocusPolicy.visibleSidebarTabs(
            hasVODMovies: hasAvailableVODMovies,
            hasVODSeries: hasAvailableVODSeries,
            hasSourceLoadStatus: sourceLoadStatus != nil
        )
    }

    private func handleSidebarSelection(_ tab: IPTVNavTab, moveFocusToContent: Bool = true) {
        if tab == .settings {
            cancelCategoryRename()
            resetSourceEditor()
            showingCredentialsModal = true
            return
        }
        activeSidebarItem = IPTVLiveFocusPolicy.activeTabAfterSidebarSelection(
            current: activeSidebarItem,
            selected: tab
        )
        showingHiddenCategories = false
        cancelCategoryRename()
        switch tab {
        case .search:
            selectedCategory = Self.allCategoriesID
            recomputeCategories()
            recomputeVisibleChannels()
            if moveFocusToContent {
                searchFocusRequestID = UUID()
            }
        case .liveTV:
            selectedCategory = Self.allCategoriesID
            recomputeCategories()
            recomputeVisibleChannels()
            if moveFocusToContent {
                focusChannelListAfterPanelSelection(for: .liveTV)
            }
        case .movies:
            inlinePreviewChannelID = nil
            stopInlinePreview(releaseAetherEngine: true)
            vodSelectedCategory = Self.allCategoriesID
            vodSearchText = ""
            vodFocusedItem = nil
            dismissActiveSeries()
            loadActiveVOD(kind: .movie, force: false)
            if moveFocusToContent {
                vodFocusRequestID = UUID()
            }
        case .series:
            inlinePreviewChannelID = nil
            stopInlinePreview(releaseAetherEngine: true)
            vodSelectedCategory = Self.allCategoriesID
            vodSearchText = ""
            vodFocusedItem = nil
            dismissActiveSeries()
            loadActiveVOD(kind: .series, force: false)
            if moveFocusToContent {
                vodFocusRequestID = UUID()
            }
        case .sportsNow:
            inlinePreviewChannelID = nil
            stopInlinePreview(releaseAetherEngine: true)
            selectedCategory = Self.allCategoriesID
            recomputeCategories()
            recomputeVisibleChannels()
            if moveFocusToContent {
                sportsFocusRequestID = UUID()
            }
        case .guide:
            inlinePreviewChannelID = nil
            stopInlinePreview(releaseAetherEngine: true)
            selectedCategory = Self.allCategoriesID
            guidePageStartOverride = nil
            selectedGuideProgramme = nil
            selectedGuideChannelID = nil
            recomputeCategories()
            recomputeVisibleChannels()
            if moveFocusToContent {
                guideFocusNowRequestID = UUID()
            }
        case .channels:
            selectedCategory = Self.allCategoriesID
            recomputeCategories()
            recomputeVisibleChannels()
            if moveFocusToContent {
                focusChannelListAfterPanelSelection(for: .channels)
            }
        case .favorites:
            selectedCategory = Self.allCategoriesID
            recomputeCategories()
            recomputeVisibleChannels()
            if moveFocusToContent {
                focusChannelListAfterPanelSelection(for: .favorites)
            }
        case .categories:
            selectedCategory = Self.allCategoriesID
            recomputeCategories()
            recomputeVisibleChannels()
            if moveFocusToContent {
                focusCategoryListAfterPanelSelection()
            }
        case .recent:
            selectedCategory = Self.allCategoriesID
            recomputeCategories()
            recomputeVisibleChannels()
            if moveFocusToContent {
                focusChannelListAfterPanelSelection(for: .recent)
            }
        case .sourceLoad:
            inlinePreviewChannelID = nil
            stopInlinePreview(releaseAetherEngine: true)
            if moveFocusToContent {
                sourceLoadFocusRequestID = UUID()
            }
        case .settings:
            break
        }
    }

    private func selectCategory(_ category: String) {
        guard selectedCategory != category else { return }
        let wasChoosingCategory = isChoosingCategory
        selectedCategory = category
        recomputeVisibleChannels()
        if wasChoosingCategory && category != Self.allCategoriesID {
            focusChannelListAfterPanelSelection(for: .categories)
        }
    }

    private func focusChannelListAfterPanelSelection(for tab: IPTVNavTab) {
        let visibleIDs = cachedVisibleChannels.map(\.id)
        switch IPTVLiveFocusPolicy.channelListTarget(
            for: tab,
            visibleChannelIDs: visibleIDs,
            selectedChannelID: selectedChannelID,
            lastFocusedFavoriteID: favoriteFocusMemory.lastFocusedID
        ) {
        case .channel(let targetID):
            channelFocusRequest = IPTVChannelFocusRequest(tab: tab, targetID: targetID)
        case .preview:
            previewFocusRequestID = UUID()
        }
    }

    private func focusCategoryListAfterPanelSelection() {
        switch IPTVLiveFocusPolicy.categoryListTarget(
            categoryChooserGroups: cachedCategoryChooserGroups,
            selectedCategory: selectedCategory,
            allCategoriesID: Self.allCategoriesID,
            hasHiddenCategoryGroups: cachedHasHiddenCategoryGroups
        ) {
        case .category(let groupID):
            categoryFocusRequest = IPTVCategoryFocusRequest(groupID: groupID)
        case .showHiddenToggle:
            categoryFocusRequest = IPTVCategoryFocusRequest(target: .showHiddenToggle)
        case .preview:
            previewFocusRequestID = UUID()
        }
    }

    private func categoryDisplayName(_ groupID: String) -> String {
        categoryPreferences.customNames[groupID] ?? groupID
    }

    private func loadCategoryPreferences(for sourceID: UUID?) {
        guard let sourceID else {
            categoryPreferences = .empty
            recomputeCategories()
            recomputeVisibleChannels()
            return
        }
        categoryPreferences = IPTVCategoryPreferencesStore.load(
            defaults: ProfileSettings.store(for: profileID),
            sourceID: sourceID
        )
        recomputeCategories()
        recomputeVisibleChannels()
    }

    // MARK: - Time-based Programme Guide Helpers
    private var guidePageStart: Date {
        let lower = startOfHour(guideNow.addingTimeInterval(-IPTVGuideRefreshPolicy.lookBehind))
        let upper = startOfHour(guideNow.addingTimeInterval(IPTVGuideRefreshPolicy.lookAhead - guidePageDuration))
        return min(max(guidePageStartOverride ?? startOfHour(guideNow), lower), upper)
    }

    private var guidePageEnd: Date {
        min(guidePageStart.addingTimeInterval(guidePageDuration), guideNow.addingTimeInterval(IPTVGuideRefreshPolicy.lookAhead))
    }

    private func startOfHour(_ date: Date) -> Date {
        Calendar.current.dateInterval(of: .hour, for: date)?.start ?? date
    }

    private var canBrowseGuideEarlier: Bool {
        guidePageStart > startOfHour(guideNow.addingTimeInterval(-IPTVGuideRefreshPolicy.lookBehind))
    }

    private var canBrowseGuideLater: Bool {
        guidePageStart < startOfHour(guideNow.addingTimeInterval(IPTVGuideRefreshPolicy.lookAhead - guidePageDuration))
    }

    private func moveGuidePage(by interval: TimeInterval) {
        let lower = startOfHour(guideNow.addingTimeInterval(-IPTVGuideRefreshPolicy.lookBehind))
        let upper = startOfHour(guideNow.addingTimeInterval(IPTVGuideRefreshPolicy.lookAhead - guidePageDuration))
        guidePageStartOverride = min(max(guidePageStart.addingTimeInterval(interval), lower), upper)
    }

    private var isTopBarEntryObserverEnabled: Bool {
        useTopNavigation
            && isActive
            && fullscreenPreview == nil
            && !isFullscreenPreviewTransitionActive
            && !showingCredentialsModal
            && !showingVODCategoryManager
            && !showingPhoneSetupSheet
            && renamingVODCategoryID == nil
    }

    private func returnToSidebarCurrentTab() {
        sidebarFocusRequestID = UUID()
    }

    private func resetToLiveTVSidebar() {
        handleSidebarSelection(.liveTV, moveFocusToContent: false)
        sidebarFocusRequestID = UUID()
    }

    private func focusPreviewAfterGuideTune(channelID: String) {
        Task { @MainActor in
            await Task.yield()
            guard isActive, scenePhase == .active, activeSidebarItem == .liveTV,
                  selectedChannelID == channelID, inlinePreviewChannelID == channelID else { return }
            previewFocusRequestID = UUID()
        }
    }

    static func backgroundColor(amoled: Bool, bodyColor: String) -> Color {
        Color.nuvioBackground(amoled: amoled, body: bodyColor)
    }

    static func surfaceFill(amoled: Bool, amoledSurfaces: Bool, opacity: Double = 0.045) -> Color {
        (amoled && amoledSurfaces) ? .black : Color.white.opacity(opacity)
    }

    private var cardSurfaceFill: Color {
        Self.surfaceFill(amoled: amoled, amoledSurfaces: amoledSurfaces)
    }

    private var previewBackdropFill: Color {
        Self.surfaceFill(amoled: amoled, amoledSurfaces: amoledSurfaces, opacity: 0.06)
    }

    // MARK: - Credentials & Source Configuration Sheet
    private var credentialsModalView: some View {
        ZStack {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(editingID == nil
                        ? L10n.string("iptv_add_iptv_source", fallback: "Add IPTV source")
                        : L10n.string("iptv_edit_iptv_source", fallback: "Edit IPTV source"))
                        .font(.system(size: 36, weight: .bold))
                        .foregroundColor(.white)

                    IPTVSettingsGroup(
                        title: L10n.string("iptv_settings_title", fallback: "Live TV"),
                        subtitle: L10n.string(
                            "iptv_credentials_subtitle_with_addons",
                            fallback: "Enter your M3U playlist, Xtream Codes, or Stalker Portal details, or import Live TV channels directly from an installed add-on."
                        )
                    ) {
                        if editingID == nil || sourceKind != .addon {
                            IPTVChoiceRow(
                                title: L10n.string("iptv_source_type", fallback: "Source type"),
                                selection: sourceKindSelection,
                                options: IPTVSource.Kind.allCases.map { sourceKindLabel($0) }
                            )
                        }

                        if sourceKind != .addon || editingID != nil {
                            IPTVFormTextFieldRow(
                                title: L10n.string("iptv_source_name", fallback: "Source name"),
                                placeholder: L10n.string("iptv_source_name_placeholder", fallback: "Source name (e.g. My IPTV)"),
                                text: $sourceName,
                                autocapitalizationType: .words
                            )
                        }

                        if sourceKind != .addon {
                            IPTVFormTextFieldRow(
                                title: sourceKind == .m3u
                                    ? L10n.string("iptv_source_url", fallback: "Playlist URL")
                                    : (sourceKind == .stalker
                                        ? L10n.string("iptv_portal_endpoint", fallback: "Portal endpoint URL")
                                        : L10n.string("iptv_server_url", fallback: "Server URL")),
                                placeholder: sourceKind == .m3u ? L10n.string("iptv_m3u_url_placeholder", fallback: "M3U URL (e.g. https://.../playlist.m3u)") :
                                    (sourceKind == .stalker
                                        ? L10n.string("iptv_portal_url_placeholder", fallback: "Portal URL")
                                        : L10n.string("iptv_server_url_placeholder", fallback: "Server URL (e.g. http://server.com:8080)")),
                                text: $sourceURL,
                                isSecure: true,
                                keyboardType: .URL
                            )
                        } else if editingID != nil {
                            HStack(spacing: 16) {
                                Text(L10n.string("iptv_addon_linked_catalog", fallback: "Add-on catalog"))
                                    .font(.appFont(size: 22, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)

                                Spacer(minLength: 24)

                                Text(addonDisplayName.isEmpty ? addonCatalogID : "\(addonDisplayName) · \(addonCatalogID)")
                                    .font(.appFont(size: 19, weight: .medium))
                                    .foregroundColor(.white.opacity(0.68))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .frame(minHeight: 74)
                            .iptvSettingsGlass(shape: RoundedRectangle(cornerRadius: 24, style: .continuous), isProminent: false)
                            .overlay(
                                RoundedRectangle(cornerRadius: 24, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                            )
                        }

                        IPTVChoiceRow(
                            title: L10n.string("iptv_transport_preference", fallback: "Stream transport"),
                            selection: transportPreferenceSelection,
                            options: IPTVTransportPreference.allCases.map { transportPreferenceLabel($0) }
                        )
                    }

                    if sourceKind == .addon && editingID == nil {
                        IPTVSettingsGroup(
                            title: L10n.string("iptv_addon_pick_title", fallback: "Choose a channel list"),
                            subtitle: L10n.string(
                                "iptv_addon_pick_hint",
                                fallback: "Each channel list from your installed add-ons (such as Pengu Play) is imported as its own Live TV source."
                            )
                        ) {
                            if isDiscoveringAddonChoices {
                                HStack(spacing: 14) {
                                    ProgressView()
                                    Text(L10n.string("iptv_addon_pick_loading", fallback: "Looking at your installed add-ons…"))
                                        .font(.appFont(size: 20, weight: .medium))
                                        .foregroundColor(.white.opacity(0.75))
                                }
                                .padding(.vertical, 12)
                            } else if discoveredAddonChoices.isEmpty {
                                Text(L10n.string(
                                    "iptv_addon_pick_empty",
                                    fallback: "None of your installed add-ons offer Live TV channels. Install a Live TV add-on (such as Pengu Play) in Settings → Add-ons first."
                                ))
                                .font(.appFont(size: 20, weight: .medium))
                                .foregroundColor(.white.opacity(0.7))
                                .padding(.vertical, 8)
                            } else {
                                ForEach(discoveredAddonChoices) { choice in
                                    let existingSource = sources.first(where: { choice.matches($0) })
                                    IPTVAddonChoiceRow(
                                        choice: choice,
                                        existingSource: existingSource,
                                        onSelect: {
                                            if let existingSource {
                                                toggleSourceEnabled(existingSource)
                                            } else {
                                                importAddonChoice(choice)
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    }

                    if sourceKind == .xtream || sourceKind == .stalker {
                        IPTVSettingsGroup(
                            title: L10n.string("smb_authentication", fallback: "Authentication"),
                            subtitle: L10n.string("tvos_settings_stored_locally_on_this_apple_tv", fallback: "Stored locally on this Apple TV")
                        ) {
                            if sourceKind == .xtream {
                                IPTVFormTextFieldRow(
                                    title: L10n.string("iptv_username", fallback: "Username"),
                                    placeholder: L10n.string("iptv_username", fallback: "Username"),
                                    text: $username
                                )
                                IPTVFormTextFieldRow(
                                    title: L10n.string("iptv_password", fallback: "Password"),
                                    placeholder: L10n.string("iptv_password", fallback: "Password"),
                                    text: $password,
                                    isSecure: true
                                )
                            }

                            if sourceKind == .stalker {
                                IPTVFormTextFieldRow(
                                    title: L10n.string("iptv_stalker_mac", fallback: "MAC address"),
                                    placeholder: L10n.string("iptv_mac_placeholder", fallback: "MAC address (e.g. 00:1A:79:...)"),
                                    text: $mac
                                )
                            }
                        }
                    }

                    if sourceKind != .addon || editingID != nil {
                        IPTVSettingsGroup(
                            title: L10n.string("iptv_epg_playback_options", fallback: "EPG & Playback Options"),
                            subtitle: L10n.string(
                                "iptv_epg_playback_options_subtitle",
                                fallback: "Optional XMLTV override, guide time offset, channel-name matching, and custom HTTP User-Agent."
                            )
                        ) {
                            IPTVFormTextFieldRow(
                                title: L10n.string("iptv_custom_epg_url", fallback: "Custom EPG URL"),
                                placeholder: L10n.string("iptv_custom_epg_url_placeholder", fallback: "Optional XMLTV URL (https://.../epg.xml.gz)"),
                                text: $customEPGURL,
                                keyboardType: .URL
                            )

                            IPTVChoiceRow(
                                title: L10n.string("iptv_epg_offset", fallback: "EPG time offset"),
                                selection: epgTimeOffsetSelection,
                                options: Self.epgOffsetOptions.map { formatEPGOffsetLabel($0) }
                            )

                            IPTVChoiceRow(
                                title: L10n.string("iptv_epg_name_matching", fallback: "Match EPG by name"),
                                selection: epgNameMatchingSelection,
                                options: [
                                    L10n.string("option_enabled", fallback: "Enabled"),
                                    L10n.string("option_disabled", fallback: "Disabled")
                                ]
                            )

                            IPTVFormTextFieldRow(
                                title: L10n.string("iptv_custom_user_agent", fallback: "Custom User-Agent"),
                                placeholder: L10n.string("iptv_custom_user_agent_placeholder", fallback: "Optional HTTP User-Agent"),
                                text: $customUserAgent
                            )
                        }
                    }

                    IPTVSettingsGroup(
                        title: L10n.string("iptv_lineup_preferences", fallback: "Lineup Preferences"),
                        subtitle: L10n.string(
                            "iptv_lineup_preferences_subtitle",
                            fallback: "Control duplicate channel grouping and hidden channels across your Live TV sources."
                        )
                    ) {
                        IPTVChoiceRow(
                            title: L10n.string("iptv_group_duplicates", fallback: "Group duplicate channels"),
                            selection: groupDuplicateChannelsSelection,
                            options: [
                                L10n.string("option_enabled", fallback: "Enabled"),
                                L10n.string("option_disabled", fallback: "Disabled")
                            ]
                        )

                        IPTVChoiceRow(
                            title: L10n.string("iptv_channel_sort_order", fallback: "Channel sort order"),
                            selection: channelSortOrderSelection,
                            options: IPTVChannelSortOrder.allCases.map(\.shortLabel)
                        )

                        IPTVChoiceRow(
                            title: L10n.string("iptv_show_home_row", fallback: "Show Live TV on Home"),
                            selection: showLiveTVHomeRowSelection,
                            options: [
                                L10n.string("option_enabled", fallback: "Enabled"),
                                L10n.string("option_disabled", fallback: "Disabled")
                            ]
                        )

                        if !channelPreferences.hiddenChannelKeys.isEmpty {
                            IPTVChoiceRow(
                                title: L10n.string("iptv_hidden_channels", fallback: "Hidden channels"),
                                selection: showHiddenChannelsSelection,
                                options: [
                                    L10n.string("iptv_hidden_hide", fallback: "Hide"),
                                    L10n.string("iptv_hidden_show", fallback: "Show all")
                                ]
                            )

                            HStack {
                                IPTVDialogButton(
                                    title: L10n.format("iptv_unhide_all_channels", fallback: "Unhide all (%d)", channelPreferences.hiddenChannelKeys.count),
                                    isPrimary: false
                                ) {
                                    unhideAllChannels()
                                }
                                Spacer()
                            }
                        }
                    }

                    HStack(spacing: 16) {
                        IPTVDialogButton(
                            title: L10n.string("action_close", fallback: "Close"),
                            isPrimary: false
                        ) {
                            showingCredentialsModal = false
                        }

                        if editingID != nil {
                            IPTVDialogButton(
                                title: L10n.string("iptv_add_new_source", fallback: "Add new"),
                                isPrimary: false
                            ) {
                                resetSourceEditor()
                            }
                        } else if sourceKind != .addon {
                            IPTVDialogButton(
                                title: L10n.string("iptv_phone_setup_button", fallback: "Add from phone (QR)"),
                                isPrimary: false
                            ) {
                                showingCredentialsModal = false
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 250_000_000)
                                    showingPhoneSetupSheet = true
                                }
                            }

                            IPTVDialogButton(
                                title: L10n.string("iptv_addon_add_title", fallback: "Add channels from add-on"),
                                isPrimary: false
                            ) {
                                sourceKind = .addon
                                discoverAddonChannelLists()
                            }
                        }

                        Spacer()

                        if sourceKind == .addon && editingID == nil {
                            IPTVDialogButton(
                                title: L10n.string("iptv_addon_refresh", fallback: "Refresh add-ons"),
                                isPrimary: false,
                                enabled: !isDiscoveringAddonChoices
                            ) {
                                discoverAddonChannelLists(force: true)
                            }
                        } else {
                            IPTVDialogButton(
                                title: editingID == nil
                                    ? L10n.string("iptv_save_and_load_source", fallback: "Save & load source")
                                    : L10n.string("iptv_save_changes", fallback: "Save changes"),
                                isPrimary: true,
                                enabled: canSaveCurrentSourceDraft
                            ) {
                                if addSource() {
                                    showingCredentialsModal = false
                                }
                            }
                        }
                    }
                    .focusSection()

                    if !sources.isEmpty {
                        IPTVSettingsGroup(
                            title: L10n.string("iptv_configured_sources", fallback: "Configured sources"),
                            subtitle: L10n.string(
                                "iptv_toggle_sources_subtitle",
                                fallback: "Enable multiple sources or add-ons at the same time, or edit and remove saved sources."
                            )
                        ) {
                            ForEach(Array(sources.enumerated()), id: \.element.id) { index, src in
                                IPTVConfiguredSourceRow(
                                    source: src,
                                    kindLabel: configuredSourceKindLabel(for: src),
                                    isEnabled: src.isEnabled,
                                    canMoveUp: index > 0,
                                    canMoveDown: index < sources.count - 1,
                                    onToggle: { toggleSourceEnabled(src) },
                                    onEdit: { edit(src) },
                                    onDelete: { remove(src) },
                                    onMove: { delta in moveSource(src, delta: delta) }
                                )
                            }

                            if !enabledSources.isEmpty {
                                HStack {
                                    IPTVDialogButton(
                                        title: L10n.string("iptv_refresh_channels", fallback: "Refresh channels"),
                                        isPrimary: false
                                    ) {
                                        showingCredentialsModal = false
                                        forceRefreshEnabledSources()
                                    }
                                    Spacer()
                                }
                                .padding(.top, 6)
                            }
                        }
                    }

                    if let latestXtreamDiagnostic {
                        IPTVSettingsGroup(
                            title: L10n.string("iptv_xtream_diagnostic_title", fallback: "Latest Xtream channel load"),
                            subtitle: L10n.string("iptv_xtream_diagnostic_subtitle", fallback: "Safe request results for the latest Xtream setup or refresh attempt.")
                        ) {
                            Text(latestXtreamDiagnostic)
                                .font(.appFont(size: 19, weight: .medium))
                                .foregroundColor(.white.opacity(0.78))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .focusable()
                                .padding(.vertical, 8)
                        }
                    }
                }
                .padding(40)
            }
        }
        .onAppear {
            if sourceKind == .addon && editingID == nil {
                discoverAddonChannelLists()
            }
        }
        .onDisappear {
            addonDiscoveryTask?.cancel()
            addonDiscoveryTask = nil
            isDiscoveringAddonChoices = false
        }
    }

    private var canSaveCurrentSourceDraft: Bool {
        let trimmedName = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !sourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if sourceKind == .addon {
            return !addonCatalogID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !addonCatalogType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    private func openAddonImportModal() {
        resetSourceEditor()
        sourceKind = .addon
        showingCredentialsModal = true
        discoverAddonChannelLists(force: true)
    }

    private func discoverAddonChannelLists(force: Bool = false) {
        if isDiscoveringAddonChoices && !force { return }
        if hasLoadedAddonChoices && !force { return }
        addonDiscoveryTask?.cancel()
        isDiscoveringAddonChoices = true
        let settings = ProfileSettings.store(for: profileID)
        let manifestURLs = CinemetaCatalogRepository.configuredStreamAddonManifestURLs(in: settings)
        addonDiscoveryTask = Task { @MainActor in
            let choices = await IPTVAddonDiscovery.discoverChannelLists(manifestURLs: manifestURLs)
            guard !Task.isCancelled else { return }
            discoveredAddonChoices = choices
            hasLoadedAddonChoices = true
            isDiscoveringAddonChoices = false
            addonDiscoveryTask = nil
        }
    }

    private func importAddonChoice(_ choice: IPTVAddonCatalogChoice) {
        let source = IPTVSource(
            id: UUID(),
            name: choice.suggestedSourceName,
            playlistURL: choice.manifestURL.absoluteString,
            kind: .addon,
            addonCatalogID: choice.catalogID,
            addonCatalogType: choice.catalogType,
            addonName: choice.addonName,
            xtreamOutput: transportPreference.xtreamOutput,
            transportPreference: transportPreference,
            isEnabled: true
        )
        showingCredentialsModal = false
        resetSourceEditor()
        addOrUpdateSource(source, url: choice.manifestURL, showLoadTab: true)
    }

    private func configuredSourceKindLabel(for source: IPTVSource) -> String {
        let base = sourceKindLabel(source.kind)
        if source.kind == .addon,
           let addonName = source.addonName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !addonName.isEmpty,
           addonName.caseInsensitiveCompare(source.name) != .orderedSame {
            return "\(base) · \(addonName)"
        }
        return base
    }

    private func sourceKindLabel(_ kind: IPTVSource.Kind) -> String {
        switch kind {
        case .xtream: return "Xtream Codes"
        case .m3u: return L10n.string("iptv_source_type_m3u", fallback: "M3U Playlist")
        case .stalker: return "Stalker Portal"
        case .addon: return L10n.string("iptv_source_type_addon", fallback: "Installed Add-on")
        }
    }

    private func transportPreferenceLabel(_ preference: IPTVTransportPreference) -> String {
        switch preference {
        case .automatic: return L10n.string("iptv_transport_automatic", fallback: "Automatic")
        case .hls: return "HLS"
        case .mpegTS: return "MPEG-TS"
        }
    }

    private var sourceKindSelection: Binding<String> {
        Binding(
            get: { sourceKindLabel(sourceKind) },
            set: { label in
                let nextKind = IPTVSource.Kind.allCases.first { sourceKindLabel($0) == label } ?? .xtream
                sourceKind = nextKind
                if nextKind == .addon && editingID == nil {
                    discoverAddonChannelLists()
                }
            }
        )
    }

    private var transportPreferenceSelection: Binding<String> {
        Binding(
            get: { transportPreferenceLabel(transportPreference) },
            set: { label in
                transportPreference = IPTVTransportPreference.allCases.first {
                    transportPreferenceLabel($0) == label
                } ?? .automatic
            }
        )
    }

    private static let epgOffsetOptions: [Double] = Array(-12...12).map { Double($0) }

    private func formatEPGOffsetLabel(_ hours: Double) -> String {
        let intHours = Int(hours.rounded())
        if intHours == 0 { return "0h" }
        return intHours > 0 ? "+\(intHours)h" : "\(intHours)h"
    }

    private var epgTimeOffsetSelection: Binding<String> {
        Binding(
            get: { formatEPGOffsetLabel(epgTimeOffsetHours) },
            set: { label in
                epgTimeOffsetHours = Self.epgOffsetOptions.first { formatEPGOffsetLabel($0) == label } ?? 0
            }
        )
    }

    private var epgNameMatchingSelection: Binding<String> {
        let enabledLabel = L10n.string("option_enabled", fallback: "Enabled")
        let disabledLabel = L10n.string("option_disabled", fallback: "Disabled")
        return Binding(
            get: { epgNameMatchingEnabled ? enabledLabel : disabledLabel },
            set: { epgNameMatchingEnabled = ($0 == enabledLabel) }
        )
    }

    private var groupDuplicateChannelsSelection: Binding<String> {
        let enabledLabel = L10n.string("option_enabled", fallback: "Enabled")
        let disabledLabel = L10n.string("option_disabled", fallback: "Disabled")
        return Binding(
            get: { groupDuplicateChannels ? enabledLabel : disabledLabel },
            set: { groupDuplicateChannels = ($0 == enabledLabel) }
        )
    }

    private var showLiveTVHomeRowSelection: Binding<String> {
        let enabledLabel = L10n.string("option_enabled", fallback: "Enabled")
        let disabledLabel = L10n.string("option_disabled", fallback: "Disabled")
        return Binding(
            get: { showLiveTVHomeRow ? enabledLabel : disabledLabel },
            set: { showLiveTVHomeRow = ($0 == enabledLabel) }
        )
    }

    private var showHiddenChannelsSelection: Binding<String> {
        let hideLabel = L10n.string("iptv_hidden_hide", fallback: "Hide")
        let showLabel = L10n.string("iptv_hidden_show", fallback: "Show all")
        return Binding(
            get: { showingHiddenChannels ? showLabel : hideLabel },
            set: { showingHiddenChannels = ($0 == showLabel) }
        )
    }

    private var channelSortOrderSelection: Binding<String> {
        Binding(
            get: { channelPreferences.sortOrder.shortLabel },
            set: { label in
                if let matched = IPTVChannelSortOrder.allCases.first(where: { $0.shortLabel == label }) {
                    setChannelSortOrder(matched)
                }
            }
        )
    }

    private func setChannelSortOrder(_ sortOrder: IPTVChannelSortOrder) {
        channelPreferences = IPTVChannelPreferencesStore.setSortOrder(
            sortOrder,
            defaults: ProfileSettings.store(for: profileID),
            profileID: profileID
        )
        recomputeVisibleChannels()
    }

    private func setChannelHidden(_ hidden: Bool, channel: IPTVBaseChannel) {
        channelPreferences = IPTVChannelPreferencesStore.setHidden(
            hidden,
            channelKey: channel.id,
            defaults: ProfileSettings.store(for: profileID),
            profileID: profileID
        )
        recomputeVisibleChannels()
    }

    private func unhideAllChannels() {
        channelPreferences = IPTVChannelPreferencesStore.unhideAll(
            defaults: ProfileSettings.store(for: profileID),
            profileID: profileID
        )
        showingHiddenChannels = false
        recomputeVisibleChannels()
    }

    private var liveEPGSportsChannels: [IPTVBaseChannel] {
        guard !guideByChannel.isEmpty else { return [] }
        return preparedLineup.baseChannels.filter { channel in
            guard channel.streamURL != nil else { return false }
            let progs = programmes(for: channel)
            guard !progs.isEmpty,
                  let current = IPTVChannelGuideLookup.currentProgramme(in: progs, at: guideNow) else {
                return false
            }
            return IPTVChannelFilter.isSportsEventTitle(current.title)
        }
    }

    private func addToMultiview(_ channel: IPTVBaseChannel) {
        guard channel.streamURL != nil else { return }
        launchMultiview(startingWith: channel)
    }

    private func launchMultiview(startingWith channel: IPTVBaseChannel?) {
        let initialChannel = channel
            ?? selectedChannelID.flatMap { preparedLineup.baseChannelsByID[$0] }
            ?? preparedLineup.baseChannels.first
        configureLivePlaybackBridge(currentChannelID: initialChannel?.id ?? "")

        var adoptedSession: IPTVMultiviewHandoffSession?
        if let targetChannel = initialChannel,
           inlineAetherPreviewIsReady,
           let controller = inlineAetherPreviewController,
           controller.activeChannelID == targetChannel.id,
           let target = inlinePreviewTarget,
           target.channelID == targetChannel.id,
           target.backend == .aether,
           controller.engine.hasFirstFrameReadyForDisplay,
           controller.engine.errorInfo == nil,
           controller.engine.playbackPhase != .ended {
            let startedAt = inlinePreviewStartedAt ?? Date()
            let detached = controller.detachForFullscreenHandoff()
            inlineAetherPreviewController = nil
            inlinePreviewChannelID = nil
            inlinePreviewTarget = nil
            inlineAetherPreviewIsReady = false
            inlinePreviewIsReady = false
            inlinePreviewStartedAt = nil
            inlinePreviewErrorMessage = nil
            adoptedSession = IPTVMultiviewHandoffSession(
                channel: targetChannel,
                engine: detached.engine,
                url: target.url,
                headers: target.headers,
                probe: detached.probe,
                startedAt: startedAt
            )
        } else {
            inlinePreviewChannelID = nil
            stopInlinePreview(releaseAetherEngine: true)
        }

        if let targetChannel = initialChannel {
            externalFullscreenReturnChannelID = targetChannel.id
            IPTVLivePreviewHandoffStore.shared.beginFullscreenSession(channelID: targetChannel.id)
        }
        onOpenMultiview?(IPTVMultiviewLaunchContext(
            adoptedSession: adoptedSession,
            initialChannel: initialChannel,
            entersFromFullScreen: false
        ))
    }

    private func beginChannelRename(_ channel: IPTVBaseChannel) {
        renamingChannel = channel
        channelNameDraft = channel.name
    }

    private func commitChannelRename(for target: IPTVBaseChannel? = nil) {
        guard let channel = target ?? renamingChannel else { return }
        channelPreferences = IPTVChannelPreferencesStore.rename(
            channelKey: channel.id,
            to: channelNameDraft,
            defaults: ProfileSettings.store(for: profileID),
            profileID: profileID
        )
        renamingChannel = nil
        channelNameDraft = ""
        Task { @MainActor in
            await rebuildLineupFromLoadedSources(preserveSelection: true)
        }
    }

    // MARK: - Display Model & Cached Data Mapping
    private var activeSelectedChannel: IPTVBaseChannel? {
        if let selectedChannelID, let found = preparedLineup.baseChannelsByID[selectedChannelID] {
            return found
        }
        return preparedLineup.baseChannels.first
    }

    private var sectionTitle: String {
        switch activeSidebarItem {
        case .search: return L10n.string("nav_search", fallback: "Search")
        case .sportsNow: return L10n.string("iptv_nav_sports_now", fallback: "Sports now")
        case .favorites: return L10n.string("iptv_nav_favorites", fallback: "Favorites")
        case .recent: return L10n.string("iptv_nav_recent", fallback: "Recently watched")
        case .categories where selectedCategory == Self.allCategoriesID: return L10n.string("iptv_nav_categories", fallback: "Categories")
        default: return selectedCategory == Self.allCategoriesID
            ? L10n.string("iptv_all_channels", fallback: "All channels")
            : categoryDisplayName(selectedCategory)
        }
    }

    private var isChoosingCategory: Bool {
        activeSidebarItem == .categories && selectedCategory == Self.allCategoriesID
    }

    private var activeBaseCategoryGroups: [String] {
        if let filterID = selectedSourceFilterID,
           enabledSources.contains(where: { $0.id == filterID }),
           activeSidebarItem != .favorites && activeSidebarItem != .recent {
            return preparedLineup.baseCategoryGroupsBySourceID[filterID] ?? []
        }
        return preparedLineup.baseCategoryGroups
    }

    private func recomputeCategories() {
        let base = activeBaseCategoryGroups
        let orderedVisible = IPTVCategoryPreferencesStore.orderedGroups(
            base,
            preferences: categoryPreferences
        )
        let newAll = [Self.allCategoriesID] + orderedVisible
        if cachedAllCategories != newAll {
            cachedAllCategories = newAll
        }
        let newChooser = showingHiddenCategories
            ? IPTVCategoryPreferencesStore.orderedGroups(
                base,
                preferences: categoryPreferences,
                includingHidden: true
            )
            : orderedVisible
        if cachedCategoryChooserGroups != newChooser {
            cachedCategoryChooserGroups = newChooser
        }
        let newHasHidden = !categoryPreferences.hiddenGroupIDs.isEmpty
            && base.contains { categoryPreferences.hiddenGroupIDs.contains($0) }
        if cachedHasHiddenCategoryGroups != newHasHidden {
            cachedHasHiddenCategoryGroups = newHasHidden
        }
    }

    private func recomputeVisibleChannels() {
        if isChoosingCategory {
            if !cachedVisibleChannels.isEmpty { cachedVisibleChannels = [] }
            return
        }
        let query = channelSearchQuery
        if activeSidebarItem == .search && query.isEmpty {
            if !cachedVisibleChannels.isEmpty { cachedVisibleChannels = [] }
            return
        }

        let all = preparedLineup.baseChannels
        var result: [IPTVBaseChannel]

        switch activeSidebarItem {
        case .favorites:
            result = all.filter { isFavorite(channelID: $0.id) }
        case .recent:
            var channelsByKey: [String: IPTVBaseChannel] = [:]
            for channel in all where channel.streamURL != nil {
                if let key = favoriteKeys[channel.id], channelsByKey[key] == nil {
                    channelsByKey[key] = channel
                }
            }
            result = recentChannelKeys.compactMap { channelsByKey[$0] }
        default:
            result = all
        }

        if let filterID = selectedSourceFilterID,
           enabledSources.contains(where: { $0.id == filterID }),
           activeSidebarItem != .favorites && activeSidebarItem != .recent {
            result = result.filter { $0.sourceID == filterID || $0.memberSourceIDs.contains(filterID) }
        }

        if !showingHiddenChannels && activeSidebarItem != .favorites && activeSidebarItem != .recent {
            let hiddenChannelKeys = channelPreferences.hiddenChannelKeys
            if !hiddenChannelKeys.isEmpty {
                result = result.filter { !hiddenChannelKeys.contains($0.id) }
            }
        }

        if selectedCategory != Self.allCategoriesID {
            result = result.filter { $0.group == selectedCategory }
        }

        // Hidden groups stay available through explicit Favorites and Recent
        // navigation, while ordinary browsing, search, and the guide omit them.
        if activeSidebarItem != .favorites && activeSidebarItem != .recent {
            let hiddenGroupIDs = categoryPreferences.hiddenGroupIDs
            if !hiddenGroupIDs.isEmpty {
                result = result.filter { !hiddenGroupIDs.contains($0.group) }
            }
        }

        // Use only the current EPG programme, never an upcoming listing or the static playlist group.
        if activeSidebarItem == .sportsNow {
            if guideByChannel.isEmpty {
                result = []
            } else {
                result = result.filter { channel in
                    guard channel.streamURL != nil else { return false }
                    let programmes = self.programmes(for: channel)
                    guard !programmes.isEmpty,
                          let current = IPTVChannelGuideLookup.currentProgramme(in: programmes, at: guideNow) else {
                        return false
                    }
                    return IPTVChannelFilter.isSportsEventTitle(current.title)
                }
            }
        }

        if activeSidebarItem == .search {
            let hasGuide = !guideByChannel.isEmpty
            result = result.filter { channel in
                let currentTitle: String?
                if hasGuide {
                    let programmes = self.programmes(for: channel)
                    currentTitle = programmes.isEmpty ? nil : IPTVChannelGuideLookup.currentProgramme(in: programmes, at: guideNow)?.title
                } else {
                    currentTitle = nil
                }
                return IPTVChannelFilter.matches(
                    name: channel.name,
                    group: channel.group,
                    query: query,
                    selectedGroup: nil,
                    currentProgrammeTitle: currentTitle
                )
            }
        }

        if activeSidebarItem == .favorites {
            var positions: [String: Int] = [:]
            positions.reserveCapacity(favoriteOrder.count)
            for (index, key) in favoriteOrder.enumerated() where positions[key] == nil {
                positions[key] = index
            }
            result = result.enumerated().sorted { lhs, rhs in
                let lhsPosition = positions[favoriteKeys[lhs.element.id] ?? lhs.element.id] ?? Int.max
                let rhsPosition = positions[favoriteKeys[rhs.element.id] ?? rhs.element.id] ?? Int.max
                return lhsPosition == rhsPosition ? lhs.offset < rhs.offset : lhsPosition < rhsPosition
            }.map(\.element)
        } else if activeSidebarItem != .recent {
            result = IPTVChannelPreferencesStore.sortedChannels(result, order: channelPreferences.sortOrder)
        }

        var indexed: [IPTVIndexedChannel] = []
        indexed.reserveCapacity(result.count)
        for (offset, channel) in result.enumerated() {
            indexed.append(IPTVIndexedChannel(number: offset + 1, channel: channel))
        }
        cachedVisibleChannels = indexed
    }

    private func programmes(for channel: IPTVBaseChannel) -> [IPTVProgramme] {
        for key in channel.guideLookupKeys() {
            if let entries = guideByChannel[key], !entries.isEmpty {
                return entries
            }
        }
        return []
    }

    private func epgSnapshot(for channel: IPTVBaseChannel) -> IPTVChannelEPGSnapshot {
        let liveBadge = L10n.string("iptv_live_badge", fallback: "Live")
        let nextProgramTitle = L10n.string("iptv_next_program", fallback: "Next program")
        let followingProgramTitle = L10n.string("iptv_following_program", fallback: "Following program")

        let programmes = programmes(for: channel)
        guard !programmes.isEmpty else {
            return IPTVChannelEPGSnapshot(
                programTitle: channel.name,
                programTime: liveBadge,
                programProgress: nil,
                nextShow1Title: nextProgramTitle,
                nextShow1Time: "--:--",
                nextShow2Title: followingProgramTitle,
                nextShow2Time: "--:--"
            )
        }

        let prog = IPTVChannelGuideLookup.currentProgramme(in: programmes, at: guideNow)
        let upcoming = IPTVChannelGuideLookup.upcomingProgrammes(in: programmes, at: guideNow, limit: 2)
        let next1 = upcoming.first
        let next2 = upcoming.count > 1 ? upcoming[upcoming.index(after: upcoming.startIndex)] : nil

        return IPTVChannelEPGSnapshot(
            programTitle: prog?.title ?? channel.name,
            programTime: prog != nil ? formatTimeRange(start: prog!.start, end: prog!.end) : liveBadge,
            programProgress: prog.map { calculateProgress(start: $0.start, end: $0.end) },
            nextShow1Title: next1?.title ?? nextProgramTitle,
            nextShow1Time: next1 != nil ? formatTimeRange(start: next1!.start, end: next1!.end) : "--:--",
            nextShow2Title: next2?.title ?? followingProgramTitle,
            nextShow2Time: next2 != nil ? formatTimeRange(start: next2!.start, end: next2!.end) : "--:--"
        )
    }

    private var enabledSources: [IPTVSource] {
        sources.filter(\.isEnabled)
    }

    private var activeCategoryPreferencesScopeID: UUID? {
        let active = enabledSources
        if active.isEmpty { return nil }
        if let filterID = selectedSourceFilterID,
           active.contains(where: { $0.id == filterID }),
           activeSidebarItem != .favorites && activeSidebarItem != .recent {
            return filterID
        }
        return active.count == 1 ? active[0].id : Self.combinedCategoryPreferencesID
    }

    private func moveCategory(_ groupID: String, by offset: Int) {
        guard let scopeID = activeCategoryPreferencesScopeID else { return }
        IPTVCategoryPreferencesStore.move(
            groupID: groupID,
            by: offset,
            among: activeBaseCategoryGroups,
            visibleGroupIDs: cachedCategoryChooserGroups,
            defaults: ProfileSettings.store(for: profileID),
            sourceID: scopeID
        )
        loadCategoryPreferences(for: scopeID)
    }

    private func setCategoryHidden(_ hidden: Bool, groupID: String) {
        guard let scopeID = activeCategoryPreferencesScopeID else { return }
        IPTVCategoryPreferencesStore.setHidden(
            hidden,
            for: groupID,
            defaults: ProfileSettings.store(for: profileID),
            sourceID: scopeID
        )
        if hidden && selectedCategory == groupID {
            selectedCategory = Self.allCategoriesID
        }
        loadCategoryPreferences(for: scopeID)
    }

    private func beginCategoryRename(_ groupID: String) {
        renamingCategoryID = groupID
        categoryNameDraft = categoryDisplayName(groupID)
        isCategoryNameEditing = true
    }

    private func commitCategoryRename() {
        guard let groupID = renamingCategoryID else {
            isCategoryNameEditing = false
            return
        }
        if !saveCategoryRename(for: groupID) {
            cancelCategoryRename(restoreFocus: true)
        }
    }

    @discardableResult
    private func saveCategoryRename(for groupID: String) -> Bool {
        guard let scopeID = activeCategoryPreferencesScopeID,
              IPTVCategoryPreferencesStore.rename(
                categoryNameDraft,
                for: groupID,
                defaults: ProfileSettings.store(for: profileID),
                sourceID: scopeID
              ) else { return false }
        loadCategoryPreferences(for: scopeID)
        cancelCategoryRename(restoreFocus: true)
        return true
    }

    private func cancelCategoryRename(restoreFocus: Bool = false) {
        let groupID = renamingCategoryID
        let scopeID = activeCategoryPreferencesScopeID
        isCategoryNameEditing = false
        renamingCategoryID = nil
        categoryNameDraft = ""
        guard restoreFocus, let groupID else { return }
        Task { @MainActor in
            await Task.yield()
            guard isChoosingCategory,
                  activeCategoryPreferencesScopeID == scopeID,
                  cachedCategoryChooserGroups.contains(groupID) else { return }
            categoryFocusRequest = IPTVCategoryFocusRequest(groupID: groupID)
        }
    }

    private var emptySectionMessage: String {
        switch activeSidebarItem {
        case .search:
            return channelSearchQuery.isEmpty
                ? L10n.string("iptv_search_empty_prompt", fallback: "Enter channel or program")
                : L10n.string("iptv_no_matches", fallback: "No matching channels.")
        case .sportsNow: return L10n.string("iptv_empty_sports_now", fallback: "No sports programs on now")
        case .favorites: return L10n.string("iptv_empty_favorites", fallback: "No favorite channels")
        case .recent: return L10n.string("iptv_empty_recent", fallback: "No recently watched channels")
        case .categories where selectedCategory == Self.allCategoriesID: return L10n.string("iptv_choose_category", fallback: "Choose a category")
        default:
            if sources.isEmpty {
                return L10n.string("iptv_no_sources_added", fallback: "No IPTV sources added")
            }
            if enabledSources.isEmpty {
                return L10n.string("iptv_all_sources_disabled", fallback: "All IPTV sources are disabled")
            }
            return L10n.string("iptv_empty_category", fallback: "No channels in this category")
        }
    }

    private var channelSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var vodPortalSources: [IPTVSource] {
        enabledSources.filter { $0.kind == .xtream || $0.kind == .stalker }
    }

    private var resolvedVODSourceID: UUID? {
        guard let selectedVODSourceID,
              vodPortalSources.contains(where: { $0.id == selectedVODSourceID }) else { return nil }
        return selectedVODSourceID
    }

    private func activeVODSources(for kind: IPTVVODKind) -> [IPTVSource] {
        let portals = vodPortalSources
        if let selectedID = resolvedVODSourceID,
           let matched = portals.first(where: { $0.id == selectedID }) {
            return [matched]
        }
        return portals
    }

    private var activeVODCategoryScopeID: UUID {
        resolvedVODSourceID ?? Self.combinedCategoryPreferencesID
    }

    private func categoryScope(for kind: IPTVVODKind) -> IPTVCategoryScope {
        kind == .movie ? .vodMovies : .vodSeries
    }

    private func vodCategoryPreferences(for kind: IPTVVODKind) -> IPTVCategoryPreferences {
        vodCategoryPreferencesByKind[kind] ?? .empty
    }

    private func loadVODCategoryPreferences(for kind: IPTVVODKind) {
        let scopeID = activeVODCategoryScopeID
        vodCategoryPreferencesByKind[kind] = IPTVCategoryPreferencesStore.load(
            defaults: ProfileSettings.store(for: profileID),
            sourceID: scopeID,
            scope: categoryScope(for: kind)
        )
    }

    private func selectVODSource(_ sourceID: UUID?, kind: IPTVVODKind) {
        guard resolvedVODSourceID != sourceID else { return }
        selectedVODSourceID = sourceID
        vodSelectedCategory = Self.allCategoriesID
        showingHiddenVODCategories = false
        renamingVODCategoryID = nil
        vodFocusedItem = nil
        dismissActiveSeries()
        loadVODCategoryPreferences(for: kind)
        loadActiveVOD(kind: kind, force: false)
    }

    private func selectVODCategory(_ category: String, kind: IPTVVODKind) {
        vodSelectedCategory = category
        guard category != Self.allCategoriesID else { return }
        let sources = activeVODSources(for: kind).filter { $0.kind == .stalker }
        guard !sources.isEmpty else { return }

        vodCategoryLoadTask?.cancel()
        vodLoadingCategoryName = category
        let currentProfileID = profileID
        let clientsBySource = sources.reduce(into: [UUID: IPTVStalkerClient]()) { result, src in
            if let client = loadedSourcesByID[src.id]?.stalkerClient {
                result[src.id] = client
            }
        }
        let targetSignature = vodLoadSignature(for: kind, sources: activeVODSources(for: kind))
        let categoryName = category

        vodCategoryLoadTask = Task { @MainActor in
            defer {
                if vodLoadingCategoryName == categoryName {
                    vodLoadingCategoryName = nil
                }
            }
            let merged = await IPTVVODLibraryIndex.shared.loadCategory(
                categoryTitle: categoryName,
                for: activeVODSources(for: kind),
                profileID: currentProfileID,
                kind: kind,
                stalkerClientsBySource: clientsBySource
            )
            guard !Task.isCancelled,
                  vodLoadedSignatureByKind[kind] == targetSignature else { return }
            switch kind {
            case .movie: vodMovies = merged
            case .series: vodSeries = merged
            }
        }
    }

    private func allRawVODCategories(for kind: IPTVVODKind) -> [String] {
        let selectedSources = activeVODSources(for: kind)
        let indexTitles = IPTVVODLibraryIndex.shared.categories(
            for: selectedSources.map(\.id),
            kind: kind,
            profileID: profileID
        ).map(\.title)
        let items = kind == .movie ? vodMovies : vodSeries
        let itemTitles = items.compactMap { $0.category?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        var combined: [String] = []
        for title in (indexTitles + itemTitles) where title != Self.allCategoriesID {
            if seen.insert(title).inserted {
                combined.append(title)
            }
        }
        return combined
    }

    private func moveVODCategory(_ groupID: String, by offset: Int, kind: IPTVVODKind) {
        let raw = allRawVODCategories(for: kind)
        let prefs = vodCategoryPreferences(for: kind)
        let visible = IPTVCategoryPreferencesStore.orderedGroups(
            raw,
            preferences: prefs,
            includingHidden: showingHiddenVODCategories
        )
        IPTVCategoryPreferencesStore.move(
            groupID: groupID,
            by: offset,
            among: raw,
            visibleGroupIDs: visible,
            defaults: ProfileSettings.store(for: profileID),
            sourceID: activeVODCategoryScopeID,
            scope: categoryScope(for: kind)
        )
        loadVODCategoryPreferences(for: kind)
    }

    private func setVODCategoryHidden(_ hidden: Bool, groupID: String, kind: IPTVVODKind) {
        IPTVCategoryPreferencesStore.setHidden(
            hidden,
            for: groupID,
            defaults: ProfileSettings.store(for: profileID),
            sourceID: activeVODCategoryScopeID,
            scope: categoryScope(for: kind)
        )
        if hidden && vodSelectedCategory == groupID {
            vodSelectedCategory = Self.allCategoriesID
        }
        loadVODCategoryPreferences(for: kind)
    }

    private func setAllVODCategoriesHidden(_ hidden: Bool, kind: IPTVVODKind) {
        let raw = allRawVODCategories(for: kind)
        IPTVCategoryPreferencesStore.setAllHidden(
            hidden,
            groupIDs: raw,
            defaults: ProfileSettings.store(for: profileID),
            sourceID: activeVODCategoryScopeID,
            scope: categoryScope(for: kind)
        )
        if hidden {
            vodSelectedCategory = Self.allCategoriesID
        }
        loadVODCategoryPreferences(for: kind)
    }

    private func beginVODCategoryRename(_ groupID: String, kind: IPTVVODKind) {
        vodCategoryManagerKind = kind
        renamingVODCategoryID = groupID
        vodCategoryNameDraft = vodCategoryPreferences(for: kind).customNames[groupID] ?? groupID
    }

    private func commitVODCategoryRename() {
        guard let groupID = renamingVODCategoryID else { return }
        let kind = vodCategoryManagerKind
        _ = IPTVCategoryPreferencesStore.rename(
            vodCategoryNameDraft,
            for: groupID,
            defaults: ProfileSettings.store(for: profileID),
            sourceID: activeVODCategoryScopeID,
            scope: categoryScope(for: kind)
        )
        renamingVODCategoryID = nil
        loadVODCategoryPreferences(for: kind)
    }

    @ViewBuilder
    private var vodCategoryManagerSheetView: some View {
        let kind = vodCategoryManagerKind
        let raw = allRawVODCategories(for: kind)
        let prefs = vodCategoryPreferences(for: kind)
        let ordered = IPTVCategoryPreferencesStore.orderedGroups(
            raw,
            preferences: prefs,
            includingHidden: true
        )
        IPTVVODCategoryManagerSheet(
            kind: kind,
            categories: ordered,
            preferences: prefs,
            onToggleHidden: { groupID in
                let isHidden = prefs.hiddenGroupIDs.contains(groupID)
                setVODCategoryHidden(!isHidden, groupID: groupID, kind: kind)
            },
            onMove: { groupID, offset in
                moveVODCategory(groupID, by: offset, kind: kind)
            },
            onRename: { groupID in
                showingVODCategoryManager = false
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    beginVODCategoryRename(groupID, kind: kind)
                }
            },
            onShowAll: { setAllVODCategoriesHidden(false, kind: kind) },
            onHideAll: { setAllVODCategoriesHidden(true, kind: kind) },
            onClose: { showingVODCategoryManager = false }
        )
    }

    private func refreshVODAvailability(probeIfMissing: Bool = true) {
        let portalSources = vodPortalSources
        guard !portalSources.isEmpty else {
            vodAvailabilityProbeTask?.cancel()
            vodAvailabilityProbeTask = nil
            hasAvailableVODMovies = false
            hasAvailableVODSeries = false
            if activeSidebarItem == .movies || activeSidebarItem == .series {
                resetToLiveTVSidebar()
            }
            return
        }

        let portalIDs = portalSources.map(\.id)
        let indexed = IPTVVODLibraryIndex.shared.availability(for: portalIDs, profileID: profileID)
        let hasMovies = indexed.hasMovies || !vodMovies.isEmpty
        let hasSeries = indexed.hasSeries || !vodSeries.isEmpty
        hasAvailableVODMovies = hasMovies
        hasAvailableVODSeries = hasSeries

        if (activeSidebarItem == .movies && !hasMovies) || (activeSidebarItem == .series && !hasSeries) {
            resetToLiveTVSidebar()
        }

        guard probeIfMissing, isActive, scenePhase == .active else { return }
        let needsProbe = portalSources.contains { source in
            !IPTVVODLibraryIndex.shared.hasCachedCatalog(for: source.id, kind: .movie, profileID: profileID)
                || !IPTVVODLibraryIndex.shared.hasCachedCatalog(for: source.id, kind: .series, profileID: profileID)
        }
        guard needsProbe else { return }

        vodAvailabilityProbeTask?.cancel()
        let currentProfileID = profileID
        let clientsBySource = portalSources.reduce(into: [UUID: IPTVStalkerClient]()) { result, src in
            if let client = loadedSourcesByID[src.id]?.stalkerClient {
                result[src.id] = client
            }
        }
        vodAvailabilityProbeTask = Task { @MainActor in
            for source in portalSources {
                if Task.isCancelled { return }
                let stalker = clientsBySource[source.id]
                if !IPTVVODLibraryIndex.shared.hasCachedCatalog(for: source.id, kind: .movie, profileID: currentProfileID) {
                    _ = try? await IPTVVODLibraryIndex.shared.loadCatalog(
                        for: source,
                        profileID: currentProfileID,
                        kind: .movie,
                        stalkerClient: stalker,
                        force: false
                    )
                }
                if Task.isCancelled { return }
                if !IPTVVODLibraryIndex.shared.hasCachedCatalog(for: source.id, kind: .series, profileID: currentProfileID) {
                    _ = try? await IPTVVODLibraryIndex.shared.loadCatalog(
                        for: source,
                        profileID: currentProfileID,
                        kind: .series,
                        stalkerClient: stalker,
                        force: false
                    )
                }
            }
            guard !Task.isCancelled else { return }
            refreshVODAvailability(probeIfMissing: false)
        }
    }

    // MARK: - Playback Execution
    private var activeSourceRecord: IPTVSource? {
        enabledSources.first(where: { $0.kind == .xtream || $0.kind == .stalker })
            ?? enabledSources.first
    }

    private func sourceRecord(for sourceID: UUID?) -> IPTVSource? {
        guard let sourceID else { return activeSourceRecord }
        return sources.first(where: { $0.id == sourceID }) ?? loadedSourcesByID[sourceID]?.source
    }

    private func transportPreference(for sourceID: UUID?) -> IPTVTransportPreference {
        sourceRecord(for: sourceID)?.transportPreference ?? .automatic
    }

    private func resolvedLiveStreamURL(_ url: URL, sourceID: UUID?) -> URL {
        transportPreference(for: sourceID).resolvedStreamURL(from: url)
    }

    private func playbackHeaders(for sourceID: UUID?, merging baseHeaders: [String: String] = [:]) -> [String: String] {
        var headers = baseHeaders
        if let customUA = sourceRecord(for: sourceID)?.customUserAgent?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customUA.isEmpty,
           headers.keys.first(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) == nil {
            headers["User-Agent"] = customUA
        }
        return headers
    }

    private func resolvePlayableChannel(
        _ channel: IPTVBaseChannel,
        backupIndex: Int = 0,
        addonAttempt: Int = 0
    ) async throws -> IPTVResolvedLiveStream? {
        let targetSourceID: UUID
        let targetSourceName: String
        let targetRawChannelID: String
        let targetURL: URL?
        let backupLabel: String?

        if backupIndex == 0 {
            targetSourceID = channel.sourceID
            targetSourceName = channel.sourceName
            targetRawChannelID = channel.rawChannelID
            targetURL = channel.streamURL
            backupLabel = nil
        } else {
            let arrayIndex = backupIndex - 1
            guard channel.backups.indices.contains(arrayIndex) else { return nil }
            let backup = channel.backups[arrayIndex]
            targetSourceID = backup.sourceID
            targetSourceName = backup.sourceName
            targetRawChannelID = backup.rawChannelID
            targetURL = backup.streamURL
            backupLabel = L10n.format("iptv_backup_source_label", fallback: "Backup · %@", backup.sourceName)
        }

        guard let targetURL else { return nil }
        let programmes = programmes(for: channel)
        let scheme = targetURL.scheme?.lowercased()

        if scheme == IPTVAddonProtocol.channelURLScheme {
            guard let payload = loadedSourcesByID[targetSourceID],
                  let addonChannel = payload.addonChannels.first(where: { $0.id == targetRawChannelID }),
                  let client = payload.addonClient else { return nil }
            let playback = try await client.resolve(addonChannel, attempt: addonAttempt)
            let resolvedURL = resolvedLiveStreamURL(playback.url, sourceID: targetSourceID)
            let mergedHeaders = playbackHeaders(for: targetSourceID, merging: playback.headers)
            let label = addonAttempt > 0
                ? (backupLabel ?? L10n.format("iptv_addon_backup_attempt", fallback: "Link #%d", addonAttempt + 1))
                : backupLabel
            return IPTVResolvedLiveStream(
                url: resolvedURL,
                headers: mergedHeaders,
                channel: channel,
                backupIndex: backupIndex,
                addonAttempt: addonAttempt,
                backupLabel: label,
                programmes: programmes
            )
        }

        if scheme == "stalker" {
            guard let payload = loadedSourcesByID[targetSourceID],
                  let stalker = payload.stalkerChannels.first(where: { $0.id == targetRawChannelID }),
                  let client = payload.stalkerClient else { return nil }
            let playback = try await client.resolve(stalker)
            let resolvedURL = resolvedLiveStreamURL(playback.url, sourceID: targetSourceID)
            let mergedHeaders = playbackHeaders(for: targetSourceID, merging: playback.headers)
            return IPTVResolvedLiveStream(
                url: resolvedURL,
                headers: mergedHeaders,
                channel: channel,
                backupIndex: backupIndex,
                addonAttempt: addonAttempt,
                backupLabel: backupLabel,
                programmes: programmes
            )
        }

        let resolvedURL = resolvedLiveStreamURL(targetURL, sourceID: targetSourceID)
        let mergedHeaders = playbackHeaders(for: targetSourceID)
        return IPTVResolvedLiveStream(
            url: resolvedURL,
            headers: mergedHeaders,
            channel: channel,
            backupIndex: backupIndex,
            addonAttempt: addonAttempt,
            backupLabel: backupLabel ?? (backupIndex > 0 ? targetSourceName : nil),
            programmes: programmes
        )
    }

    private func selectChannelForPreview(_ channel: IPTVBaseChannel, openFullscreenIfAlreadyPreviewing: Bool = true) {
        if openFullscreenIfAlreadyPreviewing,
           selectedChannelID == channel.id,
           inlinePreviewChannelID == channel.id,
           channel.streamURL != nil {
            playChannel(channel)
            return
        }
        let isSwitchingPreviewChannel = inlinePreviewChannelID != channel.id
        selectedChannelID = channel.id
        inlinePreviewChannelID = channel.streamURL == nil ? nil : channel.id
        if isSwitchingPreviewChannel {
            inlinePreviewIsReady = false
            inlineAetherPreviewIsReady = false
            inlinePreviewErrorMessage = nil
            inlinePreviewStartedAt = channel.streamURL == nil ? nil : Date()
        }
        if inlinePreviewIsReady,
           let player = inlinePreviewPlayer,
           inlinePreviewItemMatches(for: channel, player: player),
           player.rate == 0 {
            player.play()
        }
    }

    private func playChannel(_ channel: IPTVBaseChannel) {
        let programmes = programmes(for: channel)
        stalkerPlayTask?.cancel()
        stalkerPlayTask = nil
        addonPlayTask?.cancel()
        addonPlayTask = nil
        vodLoadTask?.cancel()
        vodLoadTask = nil
        vodSeriesDetailTask?.cancel()
        vodSeriesDetailTask = nil
        vodPlayTask?.cancel()
        vodPlayTask = nil
        vodLoadingKind = nil
        vodIsResolvingPlayback = false
        activeSeriesLoading = false

        // When the inline Aether preview for this channel has already loaded and is
        // actively rendering live frames, hand off the running AetherEngine directly
        // to fullscreen PlayerView with zero reconnect and no second loading screen.
        if inlineAetherPreviewIsReady,
           let controller = inlineAetherPreviewController,
           controller.activeChannelID == channel.id,
           let target = inlinePreviewTarget,
           target.channelID == channel.id,
           target.backend == .aether,
           controller.engine.hasFirstFrameReadyForDisplay,
           controller.engine.errorInfo == nil,
           controller.engine.playbackPhase != .ended {
            let handoffStartedAt = inlinePreviewStartedAt ?? Date()
            let detached = controller.detachForFullscreenHandoff()
            inlineAetherPreviewController = nil
            inlinePreviewChannelID = nil
            inlinePreviewTarget = nil
            inlineAetherPreviewIsReady = false
            inlinePreviewIsReady = false
            inlinePreviewStartedAt = nil
            inlinePreviewErrorMessage = nil
            IPTVLivePreviewHandoffStore.shared.stage(
                IPTVLivePreviewHandoffStore.Session(
                    engine: detached.engine,
                    url: target.url,
                    headers: target.headers,
                    probe: detached.probe,
                    startedAt: handoffStartedAt
                )
            )
            selectedChannelID = channel.id
            recordRecent(channelID: channel.id)
            play(
                url: target.url,
                id: channel.id,
                sourceID: channel.sourceID,
                name: channel.name,
                logo: channel.logoURL?.absoluteString,
                headers: target.headers,
                programmes: programmes
            )
            return
        }

        // Otherwise release the inline preview engine before opening fullscreen
        // playback so previews and fullscreen never hold two live connections.
        IPTVLivePreviewHandoffStore.shared.discard()
        inlinePreviewChannelID = nil
        stopInlinePreview(releaseAetherEngine: true)
        if let streamURL = channel.streamURL,
           streamURL.scheme != "stalker",
           streamURL.scheme != IPTVAddonProtocol.channelURLScheme {
            let resolvedURL = resolvedLiveStreamURL(streamURL, sourceID: channel.sourceID)
            let headers = playbackHeaders(for: channel.sourceID)
            selectedChannelID = channel.id
            recordRecent(channelID: channel.id)
            play(
                url: resolvedURL,
                id: channel.id,
                sourceID: channel.sourceID,
                name: channel.name,
                logo: channel.logoURL?.absoluteString,
                headers: headers,
                programmes: programmes
            )
            return
        }
        if channel.streamURL?.scheme == IPTVAddonProtocol.channelURLScheme {
            guard let payload = loadedSourcesByID[channel.sourceID],
                  let addonChannel = payload.addonChannels.first(where: { $0.id == channel.rawChannelID }),
                  let client = payload.addonClient else { return }
            let targetChannelID = channel.id
            let targetSourceID = channel.sourceID
            selectedChannelID = targetChannelID
            addonPlayTask = Task { @MainActor in
                defer {
                    if selectedChannelID == targetChannelID {
                        addonPlayTask = nil
                    }
                }
                do {
                    let playback = try await client.resolve(addonChannel)
                    guard !Task.isCancelled, isActive, selectedChannelID == targetChannelID else { return }
                    let resolvedURL = resolvedLiveStreamURL(playback.url, sourceID: targetSourceID)
                    let headers = playbackHeaders(for: targetSourceID, merging: playback.headers)
                    recordRecent(channelID: targetChannelID)
                    play(
                        url: resolvedURL,
                        id: targetChannelID,
                        sourceID: targetSourceID,
                        name: channel.name,
                        logo: addonChannel.logoURL?.absoluteString,
                        headers: headers,
                        programmes: programmes
                    )
                } catch is CancellationError {
                    return
                } catch IPTVAddonError.noPlayableStream {
                    guard !Task.isCancelled, isActive, selectedChannelID == targetChannelID else { return }
                    errorMessage = L10n.string(
                        "iptv_addon_no_stream",
                        fallback: "This channel has no stream available right now. Try again later or pick another channel."
                    )
                } catch {
                    guard !Task.isCancelled, isActive, selectedChannelID == targetChannelID else { return }
                    errorMessage = L10n.string("iptv_play_error", fallback: "Could not open this channel. Try loading the source again.")
                }
            }
            return
        }
        guard let payload = loadedSourcesByID[channel.sourceID],
              let stalker = payload.stalkerChannels.first(where: { $0.id == channel.rawChannelID }),
              let client = payload.stalkerClient else { return }
        let targetChannelID = channel.id
        let targetSourceID = channel.sourceID
        selectedChannelID = targetChannelID
        stalkerPlayTask = Task { @MainActor in
            defer {
                if selectedChannelID == targetChannelID {
                    stalkerPlayTask = nil
                }
            }
            do {
                let playback = try await client.resolve(stalker)
                guard !Task.isCancelled, isActive, selectedChannelID == targetChannelID else { return }
                let resolvedURL = resolvedLiveStreamURL(playback.url, sourceID: targetSourceID)
                let headers = playbackHeaders(for: targetSourceID, merging: playback.headers)
                recordRecent(channelID: targetChannelID)
                play(
                    url: resolvedURL,
                    id: targetChannelID,
                    sourceID: targetSourceID,
                    name: channel.name,
                    logo: stalker.logo,
                    headers: headers,
                    programmes: programmes
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isActive, selectedChannelID == targetChannelID else { return }
                errorMessage = L10n.string("iptv_play_error", fallback: "Could not open this channel. Try loading the source again.")
            }
        }
    }

    private func eligibleInlinePreviewRequest(for channel: IPTVBaseChannel) -> IPTVInlinePreviewRequestKey? {
        guard isActive, !loading,
              IPTVLiveFocusPolicy.showsInlinePreview(for: activeSidebarItem),
              inlinePreviewChannelID == channel.id,
              selectedChannelID == channel.id, scenePhase == .active, !showingCredentialsModal,
              !PictureInPictureManager.shared.isPictureInPictureActive,
              let url = channel.streamURL,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || scheme == "stalker" || scheme == IPTVAddonProtocol.channelURLScheme else { return nil }
        return IPTVInlinePreviewRequestKey(channelID: channel.id, streamURL: url, sourceID: channel.sourceID)
    }

    private func updateInlinePreview(for request: IPTVInlinePreviewRequestKey?) {
        guard let request else {
            stopInlinePreview()
            return
        }
        if inlinePreviewTarget?.channelID == request.channelID,
           (inlinePreviewPlayer != nil || inlineAetherPreviewController?.activeChannelID == request.channelID) {
            return
        }
        let scheme = request.streamURL.scheme?.lowercased()
        if stalkerPreviewTask != nil, inlinePreviewChannelID == request.channelID,
           scheme == "stalker" {
            return
        }
        if addonPreviewTask != nil, inlinePreviewChannelID == request.channelID,
           scheme == IPTVAddonProtocol.channelURLScheme {
            return
        }

        stopInlinePreview()
        let previewStartedAt = Date()
        inlinePreviewStartedAt = previewStartedAt
        if scheme == "http" || scheme == "https" {
            let source = sourceRecord(for: request.sourceID)
            let resolvedURL = resolvedLiveStreamURL(request.streamURL, sourceID: request.sourceID)
            let backend = IPTVInlinePreviewPolicy.backend(
                for: resolvedURL,
                sourceKind: source?.kind,
                xtreamOutput: source?.xtreamOutput
            )
            startInlinePreview(
                channelID: request.channelID,
                sourceID: request.sourceID,
                url: resolvedURL,
                headers: playbackHeaders(for: request.sourceID),
                backend: backend,
                startedAt: previewStartedAt
            )
            return
        }

        if scheme == IPTVAddonProtocol.channelURLScheme {
            guard let sourceID = request.sourceID,
                  let payload = loadedSourcesByID[sourceID],
                  let baseChannel = preparedLineup.baseChannelsByID[request.channelID],
                  let addonChannel = payload.addonChannels.first(where: { $0.id == baseChannel.rawChannelID }),
                  let client = payload.addonClient else { return }
            let targetChannelID = request.channelID
            addonPreviewTask = Task { @MainActor in
                defer {
                    if inlinePreviewChannelID == targetChannelID {
                        addonPreviewTask = nil
                    }
                }
                do {
                    let playback = try await client.resolve(addonChannel)
                    guard !Task.isCancelled,
                          isActive,
                          !loading,
                          scenePhase == .active,
                          !showingCredentialsModal,
                          selectedChannelID == targetChannelID,
                          inlinePreviewChannelID == targetChannelID else { return }
                    let resolvedURL = resolvedLiveStreamURL(playback.url, sourceID: sourceID)
                    let backend = IPTVInlinePreviewPolicy.backend(
                        for: resolvedURL,
                        sourceKind: .addon,
                        xtreamOutput: nil
                    )
                    startInlinePreview(
                        channelID: targetChannelID,
                        sourceID: sourceID,
                        url: resolvedURL,
                        headers: playbackHeaders(for: sourceID, merging: playback.headers),
                        backend: backend,
                        startedAt: previewStartedAt
                    )
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled,
                          selectedChannelID == targetChannelID,
                          inlinePreviewChannelID == targetChannelID else { return }
                    inlinePreviewErrorMessage = L10n.string("iptv_preview_error", fallback: "Preview unavailable")
                    return
                }
            }
            return
        }

        guard scheme == "stalker",
              let sourceID = request.sourceID,
              let payload = loadedSourcesByID[sourceID],
              let baseChannel = preparedLineup.baseChannelsByID[request.channelID],
              let stalker = payload.stalkerChannels.first(where: { $0.id == baseChannel.rawChannelID }),
              let client = payload.stalkerClient else { return }

        let targetChannelID = request.channelID
        stalkerPreviewTask = Task { @MainActor in
            defer {
                if inlinePreviewChannelID == targetChannelID {
                    stalkerPreviewTask = nil
                }
            }
            do {
                let playback = try await client.resolve(stalker)
                guard !Task.isCancelled,
                      isActive,
                      !loading,
                      scenePhase == .active,
                      !showingCredentialsModal,
                      selectedChannelID == targetChannelID,
                      inlinePreviewChannelID == targetChannelID else { return }
                let resolvedURL = resolvedLiveStreamURL(playback.url, sourceID: sourceID)
                let backend = IPTVInlinePreviewPolicy.backend(
                    for: resolvedURL,
                    sourceKind: .stalker,
                    xtreamOutput: nil
                )
                startInlinePreview(
                    channelID: targetChannelID,
                    sourceID: sourceID,
                    url: resolvedURL,
                    headers: playbackHeaders(for: sourceID, merging: playback.headers),
                    backend: backend,
                    startedAt: previewStartedAt
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      selectedChannelID == targetChannelID,
                      inlinePreviewChannelID == targetChannelID else { return }
                inlinePreviewErrorMessage = L10n.string("iptv_preview_error", fallback: "Preview unavailable")
                return
            }
        }
    }

    private func startInlinePreview(
        channelID: String,
        sourceID: UUID?,
        url: URL,
        headers: [String: String],
        backend: IPTVInlinePreviewBackend,
        startedAt: Date = Date()
    ) {
        inlinePreviewFailureObserver?.invalidate()
        inlinePreviewFailureObserver = nil
        inlinePreviewPlayer?.pause()
        inlinePreviewPlayer?.replaceCurrentItem(with: nil)
        inlinePreviewPlayer = nil
        inlinePreviewIsReady = false
        inlineAetherPreviewController?.stop()
        inlineAetherPreviewIsReady = false
        inlinePreviewErrorMessage = nil

        inlinePreviewTarget = IPTVInlinePreviewTarget(
            channelID: channelID,
            url: url,
            headers: headers,
            backend: backend
        )
        inlinePreviewStartedAt = startedAt

        switch backend {
        case .avPlayer:
            let assetOptions: [String: Any]? = headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers]
            let asset = AVURLAsset(url: url, options: assetOptions)
            let item = AVPlayerItem(asset: asset)
            let player = AVPlayer(playerItem: item)
            PlaybackAudioSession.activateMoviePlayback()
            player.isMuted = false
            inlinePreviewPlayer = player
            inlinePreviewFailureObserver = item.observe(\.status, options: [.new]) { observedItem, _ in
                guard observedItem.status == .failed else { return }
                Task { @MainActor in
                    guard inlinePreviewPlayer === player,
                          inlinePreviewChannelID == channelID,
                          selectedChannelID == channelID,
                          isActive,
                          scenePhase == .active,
                          !showingCredentialsModal else { return }
                    startInlinePreview(
                        channelID: channelID,
                        sourceID: sourceID,
                        url: url,
                        headers: headers,
                        backend: .aether,
                        startedAt: inlinePreviewStartedAt ?? startedAt
                    )
                }
            }
            player.play()

        case .aether:
            PlaybackDiagnosticsSnapshotStore.shared.setActiveTransportPreference(transportPreference(for: sourceID).rawValue)
            let controller = inlineAetherPreviewController ?? IPTVInlineAetherPreviewController()
            guard let controller else {
                inlinePreviewErrorMessage = L10n.string("iptv_preview_error", fallback: "Preview unavailable")
                return
            }
            inlineAetherPreviewController = controller
            controller.load(
                url: url,
                headers: headers,
                channelID: channelID,
                onFirstFrame: {
                    guard inlinePreviewChannelID == channelID,
                          selectedChannelID == channelID,
                          inlineAetherPreviewController === controller else { return }
                    inlinePreviewErrorMessage = nil
                    inlineAetherPreviewIsReady = true
                    recordRecent(channelID: channelID)
                },
                onError: {
                    guard inlinePreviewChannelID == channelID,
                          selectedChannelID == channelID,
                          inlineAetherPreviewController === controller,
                          !inlineAetherPreviewIsReady else { return }
                    inlinePreviewErrorMessage = L10n.string("iptv_preview_error", fallback: "Preview unavailable")
                }
            )
        }
    }

    private func inlinePreviewItemMatches(for channel: IPTVBaseChannel, player: AVPlayer) -> Bool {
        guard inlinePreviewPlayer === player,
              inlinePreviewChannelID == channel.id,
              selectedChannelID == channel.id,
              eligibleInlinePreviewRequest(for: channel) != nil,
              let expectedURL = inlinePreviewTarget?.channelID == channel.id ? inlinePreviewTarget?.url : channel.streamURL,
              let item = player.currentItem,
              item.status == .readyToPlay,
              item.error == nil,
              let asset = item.asset as? AVURLAsset,
              asset.url == expectedURL else { return false }
        return true
    }

    private func markInlinePreviewReady(for player: AVPlayer, channelID: String) {
        guard !inlinePreviewIsReady,
              inlinePreviewPlayer === player,
              selectedChannelID == channelID,
              inlinePreviewChannelID == channelID else { return }
        inlinePreviewErrorMessage = nil
        inlinePreviewIsReady = true
        recordRecent(channelID: channelID)
    }

    private func presentInlinePreviewFullscreen(for channel: IPTVBaseChannel, programmes: [IPTVProgramme]) -> Bool {
        guard inlinePreviewIsReady,
              let player = inlinePreviewPlayer,
              inlinePreviewItemMatches(for: channel, player: player) else { return false }

        // Retain the exact player and current item while its AVPlayerLayer
        // temporarily moves to fullscreen with zero reconnect or loading screen.
        fullscreenReturnChannelID = channel.id
        isFullscreenPreviewTransitionActive = true
        fullscreenPreview = IPTVFullscreenPreview(
            player: player,
            channelTitle: channel.name,
            programmes: programmes,
            startedAt: inlinePreviewStartedAt ?? Date()
        )
        return true
    }

    private func requestFullscreenPreviewDismissal() {
        fullscreenPreview = nil
    }

    private func fullscreenPreviewDidDismiss() {
        let returnChannelID = fullscreenReturnChannelID
        fullscreenReturnChannelID = nil
        isFullscreenPreviewTransitionActive = false

        guard isActive, scenePhase == .active,
              let returnChannelID,
              selectedChannelID == returnChannelID,
              let player = inlinePreviewPlayer,
              inlinePreviewChannelID == returnChannelID,
              inlinePreviewIsReady,
              let channel = preparedLineup.baseChannelsByID[returnChannelID],
              inlinePreviewItemMatches(for: channel, player: player) else { return }

        Task { @MainActor in
            await Task.yield()
            guard isActive, scenePhase == .active, selectedChannelID == returnChannelID else { return }
            previewFocusRequestID = UUID()
        }
    }

    private func discardInlinePreviewForExternalExit() {
        fullscreenPreview = nil
        inlinePreviewChannelID = nil
        stopInlinePreview(releaseAetherEngine: true)
    }

    private func stopInlinePreview(releaseAetherEngine: Bool = false) {
        stalkerPreviewTask?.cancel()
        stalkerPreviewTask = nil
        addonPreviewTask?.cancel()
        addonPreviewTask = nil
        inlinePreviewFailureObserver?.invalidate()
        inlinePreviewFailureObserver = nil
        inlinePreviewTarget = nil
        inlinePreviewPlayer?.pause()
        inlinePreviewPlayer?.replaceCurrentItem(with: nil)
        inlinePreviewPlayer = nil
        inlinePreviewIsReady = false
        inlineAetherPreviewController?.stop()
        if releaseAetherEngine {
            inlineAetherPreviewController = nil
        }
        inlineAetherPreviewIsReady = false
        inlinePreviewStartedAt = nil
        inlinePreviewErrorMessage = nil
    }

    private func resumeInlinePreviewAfterFullscreenReturnIfNeeded() {
        guard isActive, scenePhase == .active, !showingCredentialsModal else { return }
        guard IPTVLiveFocusPolicy.showsInlinePreview(for: activeSidebarItem) else {
            externalFullscreenReturnChannelID = nil
            inlinePreviewChannelID = nil
            IPTVLivePreviewHandoffStore.shared.endFullscreenSessionWithoutReturn()
            IPTVLivePreviewHandoffStore.shared.discardReturn(notify: false)
            stopInlinePreview(releaseAetherEngine: true)
            return
        }
        guard let channelID = externalFullscreenReturnChannelID else { return }

        if PictureInPictureManager.shared.isPictureInPictureActive {
            externalFullscreenReturnChannelID = nil
            return
        }

        if let returned = IPTVLivePreviewHandoffStore.shared.consumeReturn(for: channelID) {
            externalFullscreenReturnChannelID = nil
            selectedChannelID = channelID
            inlinePreviewChannelID = channelID
            inlinePreviewErrorMessage = nil
            inlinePreviewFailureObserver?.invalidate()
            inlinePreviewFailureObserver = nil
            inlinePreviewPlayer?.pause()
            inlinePreviewPlayer?.replaceCurrentItem(with: nil)
            inlinePreviewPlayer = nil
            inlinePreviewIsReady = false
            inlineAetherPreviewController?.stop()

            let adopted = IPTVInlineAetherPreviewController(
                adopting: returned.engine,
                probe: returned.probe,
                channelID: channelID,
                onError: {
                    guard inlinePreviewChannelID == channelID,
                          selectedChannelID == channelID else { return }
                    inlinePreviewErrorMessage = L10n.string("iptv_preview_error", fallback: "Preview unavailable")
                }
            )
            inlineAetherPreviewController = adopted
            inlinePreviewTarget = IPTVInlinePreviewTarget(
                channelID: channelID,
                url: returned.url,
                headers: returned.headers,
                backend: .aether
            )
            inlinePreviewStartedAt = returned.startedAt
            inlineAetherPreviewIsReady = true
            Task { @MainActor in
                await Task.yield()
                guard isActive, scenePhase == .active, selectedChannelID == channelID else { return }
                previewFocusRequestID = UUID()
            }
            return
        }

        // Fullscreen PlayerView is still completing its dismissal transition; wait for
        // its onDisappear -> returnGeneration update rather than opening a duplicate stream.
        if IPTVLivePreviewHandoffStore.shared.activeFullscreenChannelID == channelID {
            return
        }

        // Fullscreen exited without handing back an AetherEngine (e.g. MPV fallback or error);
        // resume the inline preview cleanly for this channel instead of leaving it stopped.
        externalFullscreenReturnChannelID = nil
        guard preparedLineup.channel(matchingID: channelID)?.streamURL != nil else { return }
        selectedChannelID = channelID
        inlinePreviewChannelID = channelID
        Task { @MainActor in
            await Task.yield()
            guard isActive, scenePhase == .active, selectedChannelID == channelID else { return }
            previewFocusRequestID = UUID()
        }
    }

    private func xtreamCredentials(for channel: IPTVBaseChannel) -> IPTVXtreamCredentials? {
        guard let source = sourceRecord(for: channel.sourceID),
              source.kind == .xtream,
              let server = URL(string: source.playlistURL),
              let username = source.username,
              let password = source.password else { return nil }
        return IPTVXtreamCredentials(
            server: server,
            username: username,
            password: password,
            output: source.xtreamOutput,
            userAgent: source.customUserAgent
        )
    }

    private func catchupMeta(channel: IPTVBaseChannel, programme: IPTVProgramme) -> NuvioMeta {
        NuvioMeta(
            id: Recording.metaID(channelID: channel.id, start: programme.start),
            name: "\(programme.title) · \(channel.name)",
            description: "\(channel.name)  •  \(formatTimeRange(start: programme.start, end: programme.end))",
            posterUrl: channel.logoURL?.absoluteString,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: "movie",
            year: nil,
            genres: nil,
            rating: nil,
            releaseInfo: formatTimeRange(start: programme.start, end: programme.end),
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )
    }

    /// Hands the programme to tvOS (`DownloadManager`), which records it with Nuvio closed too.
    private func record(channel: IPTVBaseChannel, programme: IPTVProgramme, toNAS: Bool) {
        Task { @MainActor in
            var stream = channel.streamURL, headers = playbackHeaders(for: channel.sourceID)
            if let scheme = stream?.scheme?.lowercased(), scheme == "stalker" || scheme == IPTVAddonProtocol.channelURLScheme {
                // These hand out a link only for a short while.
                let isOn = programme.start <= Date() && Date() < programme.end
                let resolved = isOn ? try? await resolvePlayableChannel(channel) : nil
                stream = resolved?.url
                headers = resolved?.headers ?? headers
            }
            let plan = RecordingPlan.make(
                programme, channel: channel.name, stream: stream, isXtream: sourceRecord(for: channel.sourceID)?.kind == .xtream,
                catchup: channel.catchupInfo, credentials: xtreamCredentials(for: channel)
            )
            switch plan {
            case let .success((url, recording)):
                DownloadManager.shared.record(
                    catchupMeta(channel: channel, programme: programme), title: programme.title, from: url, headers: headers, recording, toNAS: toNAS
                )
            case .failure(.over):
                DownloadManager.shared.show(L10n.string("recording_error_over", fallback: "It is over, and the channel's archive doesn't offer it as a file."))
            case .failure(.hls):
                DownloadManager.shared.show(L10n.string("recording_error_hls", fallback: "This channel comes as HLS, which can't be recorded."))
            case .failure(.onlyWhileOn):
                DownloadManager.shared.show(L10n.string("recording_error_only_on", fallback: "This source's programs can be recorded only while they are on."))
            }
        }
    }

    private func playCatchup(channel: IPTVBaseChannel, programme: IPTVProgramme) {
        guard let streamURL = channel.streamURL,
              let catchup = channel.catchupInfo else { return }

        guard let builtURL = IPTVCatchupURLBuilder.buildURL(
            channelStreamURL: streamURL,
            catchup: catchup,
            programme: programme,
            xtreamCredentials: xtreamCredentials(for: channel)
        ) else {
            errorMessage = L10n.string("iptv_catchup_unavailable", fallback: "Catch-up replay is unavailable for this program.")
            return
        }

        let resolvedURL = resolvedLiveStreamURL(builtURL, sourceID: channel.sourceID)
        let headers = playbackHeaders(for: channel.sourceID)
        stopInlinePreview(releaseAetherEngine: true)
        inlinePreviewChannelID = nil
        IPTVLivePreviewHandoffStore.shared.discard()
        IPTVLivePlaybackBridge.shared.clear()
        externalFullscreenReturnChannelID = nil

        onPlay(resolvedURL, catchupMeta(channel: channel, programme: programme), headers, [])
    }

    private func play(
        url: URL,
        id: String,
        sourceID: UUID?,
        name: String,
        logo: String?,
        headers: [String: String] = [:],
        programmes: [IPTVProgramme] = []
    ) {
        if IPTVLiveFocusPolicy.showsInlinePreview(for: activeSidebarItem) {
            externalFullscreenReturnChannelID = id
            IPTVLivePreviewHandoffStore.shared.beginFullscreenSession(channelID: id)
        } else {
            externalFullscreenReturnChannelID = nil
            inlinePreviewChannelID = nil
            IPTVLivePreviewHandoffStore.shared.endFullscreenSessionWithoutReturn()
            IPTVLivePreviewHandoffStore.shared.discardReturn(notify: false)
            stopInlinePreview(releaseAetherEngine: true)
        }
        PlaybackDiagnosticsSnapshotStore.shared.setActiveTransportPreference(transportPreference(for: sourceID).rawValue)
        configureLivePlaybackBridge(currentChannelID: id)
        onPlay(url, NuvioMeta(
            id: "iptv:\(id)", name: name, description: nil, posterUrl: logo, backgroundUrl: nil, logoUrl: nil,
            imdbId: nil, tmdbId: nil, type: "channel", year: nil, genres: nil,
            rating: nil, releaseInfo: nil, runtime: nil, cast: nil, director: nil,
            writer: nil, certification: nil, country: nil, released: nil
        ), headers, programmes)
    }

    private func configureLivePlaybackBridge(currentChannelID: String) {
        let orderedChannels = cachedVisibleChannels.isEmpty
            ? preparedLineup.baseChannels
            : cachedVisibleChannels.map(\.channel)
        let favIDs = Set(preparedLineup.baseChannels.compactMap { channel in
            isFavorite(channelID: channel.id) ? channel.id : nil
        })
        let recIDs: [String] = recentChannelKeys.compactMap { key in
            preparedLineup.baseChannels.first(where: { favoriteKeys[$0.id] == key })?.id
        }
        IPTVLivePlaybackBridge.shared.configure(
            channels: orderedChannels,
            favoriteChannelIDs: favIDs,
            recentChannelIDs: recIDs,
            currentChannelID: currentChannelID,
            guideProvider: { channel in
                programmes(for: channel)
            },
            resolveStream: { channel, backupIndex, addonAttempt in
                try await resolvePlayableChannel(channel, backupIndex: backupIndex, addonAttempt: addonAttempt)
            },
            onChannelTuned: { tunedChannel in
                selectedChannelID = tunedChannel.id
                if IPTVLiveFocusPolicy.showsInlinePreview(for: activeSidebarItem) {
                    externalFullscreenReturnChannelID = tunedChannel.id
                    IPTVLivePreviewHandoffStore.shared.beginFullscreenSession(channelID: tunedChannel.id)
                } else {
                    externalFullscreenReturnChannelID = nil
                    IPTVLivePreviewHandoffStore.shared.endFullscreenSessionWithoutReturn()
                }
                recordRecent(channelID: tunedChannel.id)
            }
        )
    }

    // MARK: - Portal VOD (Movies & Series)
    private func resetVODState() {
        vodLoadTask?.cancel()
        vodLoadTask = nil
        vodCategoryLoadTask?.cancel()
        vodCategoryLoadTask = nil
        vodAvailabilityProbeTask?.cancel()
        vodAvailabilityProbeTask = nil
        vodSeriesDetailTask?.cancel()
        vodSeriesDetailTask = nil
        vodPlayTask?.cancel()
        vodPlayTask = nil
        vodMovies = []
        vodSeries = []
        vodLoadedSignatureByKind.removeAll()
        vodLoadingKind = nil
        vodLoadingCategoryName = nil
        vodErrorMessage = nil
        vodSelectedCategory = Self.allCategoriesID
        vodSearchText = ""
        vodFocusedItem = nil
        activeSeriesItem = nil
        activeSeriesDetails = nil
        activeSeriesLoading = false
        activeSeriesSelectedSeason = 1
        vodIsResolvingPlayback = false
    }

    private func vodLoadSignature(for kind: IPTVVODKind, sources: [IPTVSource]) -> String {
        "\(profileID)|\(kind.rawValue)|\(resolvedVODSourceID?.uuidString ?? "all")|\(sources.map(\.id.uuidString).joined(separator: ","))"
    }

    private func refreshLoadedVODItemsFromIndexIfNeeded() {
        for kind in [IPTVVODKind.movie, IPTVVODKind.series] {
            let sources = activeVODSources(for: kind)
            guard !sources.isEmpty else { continue }
            let signature = vodLoadSignature(for: kind, sources: sources)
            guard vodLoadedSignatureByKind[kind] == signature else { continue }
            let updated = IPTVVODLibraryIndex.shared.cachedItems(
                for: sources.map(\.id),
                kind: kind,
                profileID: profileID
            )
            switch kind {
            case .movie:
                if updated != vodMovies && !updated.isEmpty { vodMovies = updated }
            case .series:
                if updated != vodSeries && !updated.isEmpty { vodSeries = updated }
            }
        }
    }

    private func loadActiveVOD(kind: IPTVVODKind, force: Bool) {
        let targets = activeVODSources(for: kind)
        guard !targets.isEmpty else {
            vodErrorMessage = nil
            vodLoadingKind = nil
            refreshVODAvailability(probeIfMissing: false)
            return
        }

        loadVODCategoryPreferences(for: kind)
        let signature = vodLoadSignature(for: kind, sources: targets)
        if vodLoadedSignatureByKind[kind] != signature {
            switch kind {
            case .movie: vodMovies = []
            case .series: vodSeries = []
            }
            vodLoadedSignatureByKind[kind] = signature
            vodSelectedCategory = Self.allCategoriesID
            vodSearchText = ""
            vodFocusedItem = nil
            dismissActiveSeries()
        }

        let targetIDs = targets.map(\.id)
        let allCached = targets.allSatisfy {
            IPTVVODLibraryIndex.shared.hasCachedCatalog(for: $0.id, kind: kind, profileID: profileID)
        }
        if !force && allCached {
            let merged = IPTVVODLibraryIndex.shared.cachedItems(for: targetIDs, kind: kind, profileID: profileID)
            switch kind {
            case .movie: vodMovies = merged
            case .series: vodSeries = merged
            }
            vodErrorMessage = nil
            vodLoadingKind = nil
            refreshVODAvailability(probeIfMissing: false)
            return
        }

        vodLoadTask?.cancel()
        vodLoadingKind = kind
        vodErrorMessage = nil
        let currentProfileID = profileID
        let clientsBySource = targets.reduce(into: [UUID: IPTVStalkerClient]()) { result, src in
            if let client = loadedSourcesByID[src.id]?.stalkerClient {
                result[src.id] = client
            }
        }

        vodLoadTask = Task { @MainActor in
            defer {
                if vodLoadedSignatureByKind[kind] == signature && vodLoadingKind == kind {
                    vodLoadingKind = nil
                }
            }
            var anySuccess = false
            await withTaskGroup(of: Bool.self) { group in
                for source in targets {
                    let stalker = clientsBySource[source.id]
                    group.addTask {
                        do {
                            _ = try await IPTVVODLibraryIndex.shared.loadCatalog(
                                for: source,
                                profileID: currentProfileID,
                                kind: kind,
                                stalkerClient: stalker,
                                force: force
                            )
                            return true
                        } catch {
                            return false
                        }
                    }
                }
                for await succeeded in group {
                    if succeeded {
                        anySuccess = true
                    }
                    guard !Task.isCancelled, vodLoadedSignatureByKind[kind] == signature else { continue }
                    let currentMerged = IPTVVODLibraryIndex.shared.cachedItems(
                        for: targetIDs,
                        kind: kind,
                        profileID: currentProfileID
                    )
                    if !currentMerged.isEmpty {
                        switch kind {
                        case .movie: vodMovies = currentMerged
                        case .series: vodSeries = currentMerged
                        }
                    }
                }
            }

            guard !Task.isCancelled, vodLoadedSignatureByKind[kind] == signature else { return }
            let finalMerged = IPTVVODLibraryIndex.shared.cachedItems(
                for: targetIDs,
                kind: kind,
                profileID: currentProfileID
            )
            switch kind {
            case .movie: vodMovies = finalMerged
            case .series: vodSeries = finalMerged
            }
            if !anySuccess && finalMerged.isEmpty {
                vodErrorMessage = L10n.string(
                    "iptv_vod_load_error",
                    fallback: "Could not load portal VOD items. Check your portal login or try refreshing."
                )
            } else {
                vodErrorMessage = nil
            }
            refreshVODAvailability(probeIfMissing: false)
        }
    }

    private func handleSelectVODItem(_ item: IPTVVODItem) {
        switch item.kind {
        case .movie:
            playVODMovie(item)
        case .series:
            openVODSeries(item)
        }
    }

    private func dismissActiveSeries() {
        vodSeriesDetailTask?.cancel()
        vodSeriesDetailTask = nil
        activeSeriesItem = nil
        activeSeriesDetails = nil
        activeSeriesLoading = false
        activeSeriesSelectedSeason = 1
    }

    private func openVODSeries(_ series: IPTVVODItem) {
        vodSeriesDetailTask?.cancel()
        activeSeriesItem = series
        activeSeriesDetails = IPTVVODLibraryIndex.shared.cachedSeriesDetails(for: series.id)
        if let firstSeason = activeSeriesDetails?.seasons.first {
            activeSeriesSelectedSeason = firstSeason
        } else {
            activeSeriesSelectedSeason = 1
        }
        guard activeSeriesDetails == nil else {
            activeSeriesLoading = false
            return
        }
        activeSeriesLoading = true
        let source = sourceRecord(for: series.sourceID) ?? activeSourceRecord
        let activeStalker = source.flatMap { loadedSourcesByID[$0.id]?.stalkerClient }
        let currentProfileID = profileID
        vodSeriesDetailTask = Task { @MainActor in
            defer {
                if activeSeriesItem?.id == series.id {
                    activeSeriesLoading = false
                }
            }
            do {
                let details = try await IPTVVODLibraryIndex.shared.loadSeriesDetails(
                    for: series,
                    source: source,
                    profileID: currentProfileID,
                    stalkerClient: activeStalker
                )
                guard !Task.isCancelled, activeSeriesItem?.id == series.id else { return }
                activeSeriesDetails = details
                if let firstSeason = details.seasons.first {
                    activeSeriesSelectedSeason = firstSeason
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, activeSeriesItem?.id == series.id else { return }
                vodErrorMessage = L10n.string(
                    "iptv_vod_series_error",
                    fallback: "Could not load seasons and episodes from the portal."
                )
            }
        }
    }

    private func playVODMovie(_ item: IPTVVODItem) {
        inlinePreviewChannelID = nil
        stopInlinePreview(releaseAetherEngine: true)
        vodPlayTask?.cancel()
        vodErrorMessage = nil
        let meta = IPTVVODLibraryIndex.meta(for: item, details: nil)

        if let directURL = item.streamURL {
            dispatchVODPlayback(url: directURL, meta: meta, headers: [:], subtitle: "", currentEpisode: nil, episodes: [])
            return
        }
        let commandToResolve: String? = {
            if let cmd = item.stalkerCommand, !cmd.isEmpty { return cmd }
            if item.sourceKind == .stalker { return "movie_id:\(item.providerID)" }
            return nil
        }()
        guard let cmd = commandToResolve,
              let deferred = IPTVVODLibraryIndex.stalkerDeferredURL(
                  sourceID: item.sourceID,
                  kind: .movie,
                  command: cmd,
                  episodeNumber: nil
              ) else { return }

        vodIsResolvingPlayback = true
        vodPlayTask = Task { @MainActor in
            defer { vodIsResolvingPlayback = false }
            do {
                let playback = try await IPTVVODLibraryIndex.shared.resolveStalkerPlayback(from: deferred)
                guard !Task.isCancelled, isActive else { return }
                dispatchVODPlayback(url: playback.url, meta: meta, headers: playback.headers, subtitle: "", currentEpisode: nil, episodes: [])
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                vodErrorMessage = L10n.string("iptv_play_error", fallback: "Could not open this title from the portal.")
            }
        }
    }

    private func playVODEpisode(_ episode: IPTVVODEpisode) {
        guard let series = activeSeriesItem else { return }
        inlinePreviewChannelID = nil
        stopInlinePreview(releaseAetherEngine: true)
        vodPlayTask?.cancel()
        vodErrorMessage = nil

        let meta = IPTVVODLibraryIndex.meta(for: series, details: activeSeriesDetails)
        let videos = meta.videos ?? []
        let currentVideo = videos.first(where: { $0.season == episode.season && $0.episode == episode.episode })
            ?? NuvioVideo(
                id: episode.id,
                title: episode.title,
                season: episode.season,
                episode: episode.episode,
                thumbnail: episode.posterURL?.absoluteString,
                overview: episode.plot,
                released: nil,
                rating: nil
            )
        let subtitle = "S\(episode.season) · E\(episode.episode) · \(episode.title)"

        if let directURL = episode.streamURL {
            dispatchVODPlayback(url: directURL, meta: meta, headers: [:], subtitle: subtitle, currentEpisode: currentVideo, episodes: videos)
            return
        }
        guard let cmd = episode.stalkerCommand, !cmd.isEmpty,
              let deferred = IPTVVODLibraryIndex.stalkerDeferredURL(
                  sourceID: series.sourceID,
                  kind: .series,
                  command: cmd,
                  episodeNumber: episode.stalkerEpisodeNumber
              ) else { return }

        vodIsResolvingPlayback = true
        vodPlayTask = Task { @MainActor in
            defer { vodIsResolvingPlayback = false }
            do {
                let playback = try await IPTVVODLibraryIndex.shared.resolveStalkerPlayback(from: deferred)
                guard !Task.isCancelled, isActive else { return }
                dispatchVODPlayback(url: playback.url, meta: meta, headers: playback.headers, subtitle: subtitle, currentEpisode: currentVideo, episodes: videos)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                vodErrorMessage = L10n.string("iptv_play_error", fallback: "Could not open this episode from the portal.")
            }
        }
    }

    private func dispatchVODPlayback(
        url: URL,
        meta: NuvioMeta,
        headers: [String: String],
        subtitle: String,
        currentEpisode: NuvioVideo?,
        episodes: [NuvioVideo]
    ) {
        if let onPlayVOD {
            onPlayVOD(url, meta, headers, subtitle, currentEpisode, episodes)
        } else {
            onPlay(url, meta, headers, [])
        }
    }

    // MARK: - Favorites & Recents
    private func isFavorite(channelID: String) -> Bool {
        if let key = favoriteKeys[channelID] {
            return favorites.contains(key)
        }
        return favorites.contains(channelID)
    }

    private func toggleFavorite(channelID: String) {
        let key = favoriteKeys[channelID] ?? channelID
        if favorites.contains(key) {
            favorites.remove(key)
            favoriteOrder.removeAll { $0 == key }
        } else {
            favorites.insert(key)
            if !favoriteOrder.contains(key) { favoriteOrder.append(key) }
        }
        let store = IPTVFavoritesStore(defaults: ProfileSettings.store(for: profileID))
        store.save(favorites)
        store.saveOrder(favoriteOrder)
        if activeSidebarItem == .favorites {
            recomputeVisibleChannels()
        }
        publishHomeLiveSnapshot()
    }

    private func visibleFavoriteKeys() -> [String] {
        cachedVisibleChannels.map { favoriteKeys[$0.id] ?? $0.id }
    }

    private func moveFavorite(channelID: String, direction: Int) {
        let key = favoriteKeys[channelID] ?? channelID
        let visible = visibleFavoriteKeys()
        guard let index = visible.firstIndex(of: key), visible.indices.contains(index + direction) else { return }
        let visibleSet = Set(visible)
        let slots = favoriteOrder.indices.filter { visibleSet.contains(favoriteOrder[$0]) }
        guard slots.count == visible.count else { return }
        var reorderedVisible = slots.map { favoriteOrder[$0] }
        reorderedVisible.swapAt(index, index + direction)
        for (slot, reorderedKey) in zip(slots, reorderedVisible) { favoriteOrder[slot] = reorderedKey }
        IPTVFavoritesStore(defaults: ProfileSettings.store(for: profileID)).saveOrder(favoriteOrder)
        if activeSidebarItem == .favorites {
            recomputeVisibleChannels()
        }
    }

    private func recordRecent(channelID: String) {
        guard let key = favoriteKeys[channelID], recentChannelKeys.first != key else { return }
        let recent = IPTVRecentChannelStore(defaults: ProfileSettings.store(for: profileID))
        recent.save(key)
        recentChannelKeys = recent.loadAll()
        if activeSidebarItem == .recent {
            recomputeVisibleChannels()
        }
        publishHomeLiveSnapshot()
    }

    private func publishHomeLiveSnapshot() {
        guard !profileID.isEmpty else { return }
        let items = IPTVHomeLiveSnapshotStore.buildSnapshotItems(
            lineup: preparedLineup,
            favorites: favorites,
            recentKeys: recentChannelKeys,
            guideByChannel: guideByChannel,
            now: guideNow
        )
        IPTVHomeLiveSnapshotStore.shared.update(profileID: profileID, items: items)
    }

    private func consumePendingAutoTuneIfNeeded() {
        guard isActive, scenePhase == .active, !loading,
              let pendingID = IPTVHomeLiveSnapshotStore.shared.consumePendingAutoTuneChannelID(),
              let targetChannel = preparedLineup.channel(matchingID: pendingID) else { return }
        playChannel(targetChannel)
    }

    // MARK: - Guide & EPG Calculation Helpers
    private func formatTimeRange(start: Date, end: Date) -> String {
        "\(guideTimeFormatter.string(from: start)) – \(guideTimeFormatter.string(from: end))"
    }

    private func calculateProgress(start: Date, end: Date) -> CGFloat {
        let total = end.timeIntervalSince(start)
        guard total > 0 else { return 0 }
        let elapsed = guideNow.timeIntervalSince(start)
        return CGFloat(min(max(elapsed / total, 0.0), 1.0))
    }

    // MARK: - Source Management & Lifecycle
    private func restoreSources() {
        guard isActive, scenePhase == .active else { return }
        do {
            sources = try store.load(profileID: profileID)
            sourcesLoaded = true
            let settings = ProfileSettings.store(for: profileID)
            favorites = IPTVFavoritesStore(defaults: settings).load()
            favoriteOrder = IPTVFavoritesStore(defaults: settings).loadOrder()
            channelPreferences = IPTVChannelPreferencesStore.load(defaults: settings, profileID: profileID)
            sportsPreferences = IPTVSportsPreferencesStore.load(defaults: settings, profileID: profileID)
            let recent = IPTVRecentChannelStore(defaults: settings)
            recentChannelKeys = recent.loadAll()

            let enabled = enabledSources
            refreshVODAvailability(probeIfMissing: false)
            guard !enabled.isEmpty else {
                resetLoadedStateForEmptySources()
                return
            }

            if !loadingSourceIDs.isEmpty, loadTask != nil { return }

            let now = Date()
            let enabledIDs = Set(enabled.map(\.id))
            // 1. Check fresh in-memory payloads (current view state + tab-level LoadedCache).
            var validPayloads: [UUID: IPTVLoadedSourcePayload] = [:]
            for source in enabled {
                if let existing = loadedSourcesByID[source.id],
                   existing.source == source,
                   now.timeIntervalSince(existing.loadedAt) < LoadedCache.lineupLifetime {
                    validPayloads[source.id] = existing
                }
            }

            let cached = loadedCache.validEntry(profileID: profileID, enabledSources: enabled, now: now)
            if let cached {
                for (id, payload) in cached.payloadsBySourceID where validPayloads[id] == nil && enabledIDs.contains(id) {
                    validPayloads[id] = payload
                }
                if guideByChannel.isEmpty && !cached.guideByChannel.isEmpty {
                    guideByChannel = cached.guideByChannel
                    guideRevision &+= 1
                    guideNextRefresh = cached.guideNextRefresh
                    guideFailures = cached.guideFailures
                    guideUnavailable = cached.guideUnavailable
                }
            }

            let missingFromMemory = enabled.filter { validPayloads[$0.id] == nil }
            if missingFromMemory.isEmpty {
                loadedSourcesByID = validPayloads
                for payload in validPayloads.values {
                    if let stalkerClient = payload.stalkerClient {
                        IPTVVODLibraryIndex.shared.registerStalkerClient(
                            stalkerClient,
                            for: payload.source.id,
                            profileID: profileID
                        )
                    }
                }
                guideNow = now
                // Fast synchronous path when TabView recreated IPTVLiveView but LoadedCache already
                // holds the matching preparedLineup: zero async delay and zero empty flash.
                if preparedLineup.baseChannels.isEmpty, let cachedLineup = cached?.preparedLineup {
                    preparedLineup = cachedLineup
                    favoriteKeys = cachedLineup.favoriteKeys
                    if selectedChannelID.flatMap({ cachedLineup.baseChannelsByID[$0] }) == nil {
                        selectedChannelID = cachedLineup.baseChannels.first?.id
                    }
                    loadCategoryPreferences(for: activeCategoryPreferencesScopeID)
                    refreshGuideIfDue(now: now)
                    consumePendingAutoTuneIfNeeded()
                } else if Set(loadedSourcesByID.keys) != enabledIDs || preparedLineup.baseChannels.isEmpty {
                    Task { @MainActor in
                        await rebuildLineupFromLoadedSources(preserveSelection: true)
                        refreshGuideIfDue(now: Date())
                    }
                } else {
                    if loadedCache.entry == nil { storeLoadedCache() }
                    recomputeCategories()
                    recomputeVisibleChannels()
                    refreshGuideIfDue(now: now)
                    consumePendingAutoTuneIfNeeded()
                }
                refreshVODAvailability(probeIfMissing: true)
                return
            }

            // 2. Cold launch or evicted memory: hydrate from persistent disk cache before hitting the network.
            loadedSourcesByID = validPayloads
            restoreFromDiskCacheAndRefreshIfNeeded(
                missingSources: missingFromMemory,
                existingPayloads: validPayloads
            )
        } catch {
            sourcesLoaded = false
            resetLoadedStateForEmptySources()
        }
    }

    private func restoreFromDiskCacheAndRefreshIfNeeded(
        missingSources: [IPTVSource],
        existingPayloads: [UUID: IPTVLoadedSourcePayload]
    ) {
        loadTask?.cancel()
        let token = UUID()
        requestID = token
        loadingSourceIDs = Set(missingSources.map(\.id))
        let currentProfileID = profileID
        let shouldShowBlockingSpinner = preparedLineup.baseChannels.isEmpty
        if shouldShowBlockingSpinner {
            loading = true
        }
        errorMessage = nil

        loadTask = Task { @MainActor in
            let now = Date()
            let diskResult = await Task.detached(priority: .userInitiated) {
                var restoredPayloads: [IPTVLoadedSourcePayload] = []
                var staleSources: [IPTVSource] = []
                var uncachedSources: [IPTVSource] = []
                var restoredProgrammes: [IPTVProgramme] = []
                var restoredGuideSourceCount = 0

                for source in missingSources {
                    if let cached = IPTVLineupDiskCache.shared.loadLineup(
                        profileID: currentProfileID,
                        source: source,
                        now: now
                    ) {
                        let payload = Self.makePayloadFromDiskSnapshot(cached.snapshot, source: source)
                        restoredPayloads.append(payload)
                        if !cached.isFresh {
                            staleSources.append(source)
                        }
                        if let cachedGuide = IPTVLineupDiskCache.shared.loadGuide(
                            profileID: currentProfileID,
                            source: source,
                            now: now
                        ) {
                            restoredGuideSourceCount += 1
                            restoredProgrammes.append(contentsOf: cachedGuide)
                        }
                    } else {
                        uncachedSources.append(source)
                    }
                }
                return (restoredPayloads, staleSources, uncachedSources, restoredProgrammes, restoredGuideSourceCount)
            }.value

            guard !Task.isCancelled, requestID == token else { return }
            let (restoredPayloads, staleSources, uncachedSources, restoredProgrammes, restoredGuideSourceCount) = diskResult

            if !restoredPayloads.isEmpty {
                for payload in restoredPayloads {
                    loadedSourcesByID[payload.source.id] = payload
                    if let stalkerClient = payload.stalkerClient {
                        IPTVVODLibraryIndex.shared.registerStalkerClient(
                            stalkerClient,
                            for: payload.source.id,
                            profileID: profileID
                        )
                    }
                }
                if !restoredProgrammes.isEmpty {
                    let merged = await mergedGuide(restoredProgrammes, retaining: guideByChannel, at: now)
                    guard !Task.isCancelled, requestID == token else { return }
                    guideByChannel = merged
                    guideRevision &+= 1
                    guideUnavailable = false
                    let guideCapableCount = restoredPayloads.filter(\.hasGuideSource).count
                    if guideCapableCount > 0 && restoredGuideSourceCount >= guideCapableCount && guideNextRefresh == nil {
                        guideNextRefresh = IPTVGuideRefreshPolicy.nextRefresh(after: restoredProgrammes, loadedAt: now)
                    }
                }
                await rebuildLineupFromLoadedSources(preserveSelection: true)
                guard !Task.isCancelled, requestID == token else { return }
                loading = false
            }

            let sourcesToFetch = uncachedSources + staleSources
            if sourcesToFetch.isEmpty {
                if requestID == token {
                    loading = false
                    loadTask = nil
                    loadingSourceIDs = []
                }
                refreshGuideIfDue(now: Date())
                refreshVODAvailability(probeIfMissing: true)
                return
            }

            // If we already have channels on screen from memory or disk cache, refresh
            // stale/missing sources silently in the background without blanking the UI.
            let showSpinner = preparedLineup.baseChannels.isEmpty && existingPayloads.isEmpty
            loadEnabledSources(sourcesToFetch, showLoadingSpinner: showSpinner)
        }
    }

    private nonisolated static func makePayloadFromDiskSnapshot(
        _ snapshot: IPTVLineupDiskCache.LineupSnapshot,
        source: IPTVSource
    ) -> IPTVLoadedSourcePayload {
        var stalkerClient: IPTVStalkerClient?
        var addonClient: IPTVAddonClient?
        if let url = URL(string: source.playlistURL) {
            if source.kind == .stalker, let mac = source.mac {
                stalkerClient = try? IPTVStalkerClient(portal: url, mac: mac, customUserAgent: source.customUserAgent)
            } else if source.kind == .addon,
                      let catalogID = source.addonCatalogID,
                      let catalogType = source.addonCatalogType {
                addonClient = try? IPTVAddonClient(
                    manifestURL: url,
                    catalogID: catalogID,
                    catalogType: catalogType,
                    sourceID: source.id.uuidString,
                    sourceName: source.name,
                    initialHasGuide: snapshot.addonHasGuide,
                    initialSupportsLimit: snapshot.addonSupportsLimit
                )
            }
        }
        let resolvedGuideURLs = Self.mergedGuideURLs(snapshot.guideURLs, customEPGURL: source.customEPGURL)
        return IPTVLoadedSourcePayload(
            source: source,
            loadedAt: snapshot.savedAt,
            channels: snapshot.channels,
            stalkerChannels: snapshot.stalkerChannels,
            stalkerClient: stalkerClient,
            addonChannels: snapshot.addonChannels,
            addonClient: addonClient,
            addonHasGuide: snapshot.addonHasGuide,
            addonSupportsLimit: snapshot.addonSupportsLimit,
            guideURLs: resolvedGuideURLs,
            guideNeedsSameOrigin: snapshot.guideNeedsSameOrigin
        )
    }

    private func persistLineupToDisk(_ payload: IPTVLoadedSourcePayload) {
        let currentProfileID = profileID
        Task.detached(priority: .utility) {
            IPTVLineupDiskCache.shared.saveLineup(
                profileID: currentProfileID,
                source: payload.source,
                channels: payload.channels,
                stalkerChannels: payload.stalkerChannels,
                addonChannels: payload.addonChannels,
                addonHasGuide: payload.addonHasGuide,
                addonSupportsLimit: payload.addonSupportsLimit,
                guideURLs: payload.guideURLs,
                guideNeedsSameOrigin: payload.guideNeedsSameOrigin,
                savedAt: payload.loadedAt
            )
        }
    }

    private func forceRefreshEnabledSources() {
        let targets = enabledSources
        guard !targets.isEmpty else { return }
        guideNextRefresh = nil
        loadEnabledSources(targets, showLoadingSpinner: true, showLoadTab: true)
    }

    private func resetLoadedStateForEmptySources() {
        cancelSourceAndGuideWork()
        loadedCache.clear()
        clearLoadedContent()
        hasAvailableVODMovies = false
        hasAvailableVODSeries = false
        if activeSidebarItem == .movies || activeSidebarItem == .series {
            activeSidebarItem = .liveTV
        }
        inlinePreviewChannelID = nil
        stopInlinePreview(releaseAetherEngine: true)
        selectedChannelID = nil
        loadCategoryPreferences(for: nil)
    }

    private func clearLoadedContent() {
        stalkerPlayTask?.cancel()
        stalkerPlayTask = nil
        addonPlayTask?.cancel()
        addonPlayTask = nil
        vodLoadTask?.cancel()
        vodLoadTask = nil
        vodSeriesDetailTask?.cancel()
        vodSeriesDetailTask = nil
        vodPlayTask?.cancel()
        vodPlayTask = nil
        vodLoadingKind = nil
        vodIsResolvingPlayback = false
        activeSeriesLoading = false
        loadedSourcesByID = [:]
        preparedLineup = .empty
        favoriteKeys = [:]
        guideByChannel = [:]
        guideRevision &+= 1
        guideUnavailable = false
        guideNextRefresh = nil
        guideFailures = 0
        selectedGuideProgramme = nil
        selectedGuideChannelID = nil
        selectedChannelID = nil
        resetVODState()
        recomputeCategories()
        recomputeVisibleChannels()
    }

    private func storeLoadedCache() {
        guard !loadedSourcesByID.isEmpty else {
            loadedCache.clear()
            return
        }
        let orderedEnabledIDs = enabledSources.map(\.id)
        let hasCompleteLineup = orderedEnabledIDs.allSatisfy { loadedSourcesByID[$0] != nil }
        loadedCache.store(.init(
            profileID: profileID,
            payloadsBySourceID: loadedSourcesByID,
            preparedLineup: hasCompleteLineup ? preparedLineup : nil,
            preparedSourceIDs: hasCompleteLineup ? orderedEnabledIDs : [],
            guideByChannel: guideByChannel,
            guideNextRefresh: guideNextRefresh,
            guideFailures: guideFailures,
            guideUnavailable: guideUnavailable
        ))
    }

    private func storeGuideCache() {
        guard !loadedSourcesByID.isEmpty else { return }
        loadedCache.updateGuide(
            profileID: profileID,
            guideByChannel: guideByChannel,
            nextRefresh: guideNextRefresh,
            failures: guideFailures,
            unavailable: guideUnavailable
        )
    }

    private func cancelSourceAndGuideWork() {
        requestID = UUID()
        loadTask?.cancel()
        loadTask = nil
        stalkerPlayTask?.cancel()
        stalkerPlayTask = nil
        addonPlayTask?.cancel()
        addonPlayTask = nil
        vodLoadTask?.cancel()
        vodLoadTask = nil
        vodAvailabilityProbeTask?.cancel()
        vodAvailabilityProbeTask = nil
        vodSeriesDetailTask?.cancel()
        vodSeriesDetailTask = nil
        vodPlayTask?.cancel()
        vodPlayTask = nil
        vodLoadingKind = nil
        vodIsResolvingPlayback = false
        activeSeriesLoading = false
        loadingSourceIDs = []
        loading = false
        if guideTask != nil { guideNextRefresh = nil }
        guideTask?.cancel()
        guideTask = nil
        guideRequestID = nil
    }

    private nonisolated static func mergedGuideURLs(_ detected: [URL], customEPGURL: String?) -> [URL] {
        var urls: [URL] = []
        var seen = Set<String>()
        if let rawCustom = customEPGURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawCustom.isEmpty,
           let customURL = URL(string: rawCustom),
           let scheme = customURL.scheme?.lowercased(), ["http", "https"].contains(scheme),
           let host = customURL.host, !host.isEmpty,
           seen.insert(customURL.absoluteString).inserted {
            urls.append(customURL)
        }
        for url in detected where seen.insert(url.absoluteString).inserted {
            urls.append(url)
        }
        return urls
    }

    @discardableResult
    private func addSource() -> Bool {
        let name = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawURL = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: rawURL) else {
            errorMessage = L10n.string("iptv_invalid_url", fallback: "Enter a valid playlist URL.")
            return false
        }
        let existingEnabled = editingID.flatMap { id in sources.first(where: { $0.id == id })?.isEnabled } ?? true
        let trimmedEPG = customEPGURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUA = customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = IPTVSource(
            id: editingID ?? UUID(),
            name: name,
            playlistURL: rawURL,
            kind: sourceKind,
            username: sourceKind == .xtream ? username : nil,
            password: sourceKind == .xtream ? password : nil,
            mac: sourceKind == .stalker ? mac : nil,
            addonCatalogID: sourceKind == .addon ? addonCatalogID : nil,
            addonCatalogType: sourceKind == .addon ? addonCatalogType : nil,
            addonName: sourceKind == .addon ? (addonDisplayName.isEmpty ? nil : addonDisplayName) : nil,
            xtreamOutput: transportPreference.xtreamOutput,
            transportPreference: transportPreference,
            isEnabled: existingEnabled,
            customEPGURL: trimmedEPG.isEmpty ? nil : trimmedEPG,
            epgTimeOffsetHours: abs(epgTimeOffsetHours) < 0.01 ? nil : epgTimeOffsetHours,
            customUserAgent: trimmedUA.isEmpty ? nil : trimmedUA,
            epgNameMatchingEnabled: epgNameMatchingEnabled
        )
        addOrUpdateSource(source, url: url, showLoadTab: true)
        return true
    }

    private func fetchSourcePayload(for source: IPTVSource, url: URL, diagnostic: IPTVXtreamLoadDiagnostic? = nil) async throws -> IPTVLoadedSourcePayload {
        var loaded: [IPTVChannel] = []
        var loadedStalkerChannels: [IPTVStalkerChannel] = []
        var loadedStalkerClient: IPTVStalkerClient?
        var loadedAddonChannels: [IPTVAddonChannel] = []
        var loadedAddonClient: IPTVAddonClient?
        var loadedAddonHasGuide = false
        var loadedAddonSupportsLimit = false
        var guideURLs: [URL] = []
        var guideNeedsSameOrigin = false

        switch source.kind {
        case .m3u:
            let playlist = try await loader.loadPlaylist(url: url, sourceID: source.id.uuidString, userAgent: source.customUserAgent)
            loaded = playlist.channels
            guideURLs = playlist.guideURLs
        case .xtream:
            guard let u = source.username, let p = source.password else { throw IPTVSourceStoreError.invalidSource }
            let credentials = IPTVXtreamCredentials(
                server: url,
                username: u,
                password: p,
                output: source.xtreamOutput,
                userAgent: source.customUserAgent
            )
            loaded = try await xtream.loadChannels(credentials: credentials, sourceID: source.id.uuidString, diagnostic: diagnostic)
            if let guideURL = IPTVXtreamClient.guideURL(credentials: credentials) {
                guideURLs = [guideURL]
            }
            guideNeedsSameOrigin = true
        case .stalker:
            guard let m = source.mac else { throw IPTVSourceStoreError.invalidSource }
            let client = try IPTVStalkerClient(portal: url, mac: m, customUserAgent: source.customUserAgent)
            let portalChannels = try await client.loadChannels()
            loadedStalkerChannels = portalChannels
            loadedStalkerClient = client
        case .addon:
            guard let catalogID = source.addonCatalogID,
                  let catalogType = source.addonCatalogType else {
                throw IPTVSourceStoreError.invalidSource
            }
            let client = try IPTVAddonClient(
                manifestURL: url,
                catalogID: catalogID,
                catalogType: catalogType,
                sourceID: source.id.uuidString,
                sourceName: source.name
            )
            let addonLineup = try await client.loadLineup()
            loadedAddonChannels = addonLineup.channels
            loadedAddonClient = client
            loadedAddonHasGuide = addonLineup.hasGuide
            loadedAddonSupportsLimit = addonLineup.supportsLimit
        }

        return IPTVLoadedSourcePayload(
            source: source,
            loadedAt: Date(),
            channels: loaded,
            stalkerChannels: loadedStalkerChannels,
            stalkerClient: loadedStalkerClient,
            addonChannels: loadedAddonChannels,
            addonClient: loadedAddonClient,
            addonHasGuide: loadedAddonHasGuide,
            addonSupportsLimit: loadedAddonSupportsLimit,
            guideURLs: Self.mergedGuideURLs(guideURLs, customEPGURL: source.customEPGURL),
            guideNeedsSameOrigin: guideNeedsSameOrigin
        )
    }

    private func rebuildLineupFromLoadedSources(preserveSelection: Bool) async {
        let liveBadge = L10n.string("iptv_live_badge", fallback: "Live")
        let miscCategory = L10n.string("iptv_category_misc", fallback: "Other")
        let shouldGroupDuplicates = groupDuplicateChannels
        let preferencesSnapshot = channelPreferences
        let orderedInputs: [IPTVPreparedSourceInput] = enabledSources.compactMap { source in
            guard let payload = loadedSourcesByID[source.id] else { return nil }
            return IPTVPreparedSourceInput(
                source: payload.source,
                channels: payload.channels,
                stalkerChannels: payload.stalkerChannels,
                addonChannels: payload.addonChannels
            )
        }
        let lineup = await Task.detached(priority: .userInitiated) {
            IPTVPreparedLineup.build(
                sources: orderedInputs,
                liveBadge: liveBadge,
                miscCategory: miscCategory,
                groupDuplicates: shouldGroupDuplicates,
                channelPreferences: preferencesSnapshot
            )
        }.value

        preparedLineup = lineup
        favoriteKeys = lineup.favoriteKeys
        if let filterID = selectedSourceFilterID, !enabledSources.contains(where: { $0.id == filterID }) {
            selectedSourceFilterID = nil
        }
        let favoriteStore = IPTVFavoritesStore(defaults: ProfileSettings.store(for: profileID))
        favoriteOrder = favoriteStore.reconciledOrder(favoriteOrder, playlistOrder: lineup.orderedFavoriteKeys, favorites: favorites)
        favoriteStore.saveOrder(favoriteOrder)

        if preserveSelection,
           let currentID = selectedChannelID,
           lineup.baseChannelsByID[currentID] != nil {
            // Keep current channel selection intact.
        } else {
            selectedChannelID = lineup.baseChannels.first?.id
        }

        if let previewID = inlinePreviewChannelID, lineup.baseChannelsByID[previewID] == nil {
            inlinePreviewChannelID = nil
            stopInlinePreview()
        }

        loadCategoryPreferences(for: activeCategoryPreferencesScopeID)
        storeLoadedCache()
        publishHomeLiveSnapshot()
        consumePendingAutoTuneIfNeeded()
    }

    private var sidebarLoadingText: String? {
        guard let status = sourceLoadStatus,
              case .loading = status.phase,
              !status.sourceName.isEmpty else { return nil }
        return L10n.format("iptv_loading_named_source", fallback: "Loading %@…", status.sourceName)
    }

    private func displayName(for source: IPTVSource, url: URL? = nil) -> String {
        let trimmed = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let host = url?.host, !host.isEmpty { return host }
        return sourceKindLabel(source.kind)
    }

    private func userFacingErrorMessage(for error: Error) -> String {
        if case IPTVXtreamError.blockedRedirect(let status, let detail) = error {
            return L10n.format(
                "iptv_error_redirect_detail",
                fallback: "Blocked HTTP %d redirect to %@. Enter that server URL directly if you trust it.",
                status,
                detail
            )
        }
        let failure = IPTVFailureKind.classify(error)
        return L10n.string(failure.localizationKey, fallback: failure.fallbackMessage)
    }

    private func showSourceLoadTab() {
        handleSidebarSelection(.sourceLoad, moveFocusToContent: true)
    }

    private func addOrUpdateSource(
        _ source: IPTVSource,
        url: URL,
        showLoadTab: Bool = false
    ) {
        loadTask?.cancel()
        let token = UUID()
        requestID = token
        loadingSourceIDs = [source.id]
        // Captured before loading: if the profile is deleted meanwhile, the save below does nothing.
        let sourcesGeneration = IPTVSourceStore.generation(for: profileID)
        let diagnosticProfileID = profileID
        let diagnostic = source.kind == .xtream ? IPTVXtreamLoadDiagnostic() : nil
        if diagnostic != nil { latestXtreamDiagnostic = nil }
        let startedAt = ProcessInfo.processInfo.systemUptime
        let statusStart = Date()
        if showLoadTab {
            sourceLoadStatus = IPTVSourceLoadStatus(
                requestID: token,
                sourceName: displayName(for: source, url: url),
                kindLabel: configuredSourceKindLabel(for: source),
                isRefresh: false,
                editableSource: source,
                phase: .loading(startedAt: statusStart),
                diagnostic: nil
            )
            showSourceLoadTab()
        }
        loading = true
        errorMessage = nil
#if NUVIO_SIDEBAR_WATCHDOG
        Self.sidebarLogger.notice("playlist load started kind=\(source.kind.rawValue, privacy: .public)")
#endif
        loadTask = Task { @MainActor in
            do {
                let payload = try await fetchSourcePayload(for: source, url: url, diagnostic: diagnostic)
                guard !Task.isCancelled, requestID == token else { return }
                if let diagnostic, profileID == diagnosticProfileID { latestXtreamDiagnostic = diagnostic.summary }

                var updated = sources
                if let index = updated.firstIndex(where: { $0.id == source.id }) {
                    updated[index] = source
                } else {
                    updated.append(source)
                }
                guard try store.save(updated, profileID: profileID, ifGeneration: sourcesGeneration) else {
                    loading = false
                    loadTask = nil
                    loadingSourceIDs = []
                    return
                }
                sources = updated

                if source.isEnabled {
                    loadedSourcesByID[source.id] = payload
                    persistLineupToDisk(payload)
                    if let stalkerClient = payload.stalkerClient {
                        IPTVVODLibraryIndex.shared.registerStalkerClient(
                            stalkerClient,
                            for: source.id,
                            profileID: profileID
                        )
                    }
                } else {
                    loadedSourcesByID.removeValue(forKey: source.id)
                }

                // Clear any stale EPG entries for this source before reloading its guide.
                let prefix = IPTVPreparedLineup.guidePrefix(for: source.id)
                guideByChannel = guideByChannel.filter { !$0.key.hasPrefix(prefix) }
                guideRevision &+= 1
                selectedGuideProgramme = nil
                selectedGuideChannelID = nil

                await rebuildLineupFromLoadedSources(preserveSelection: false)
                guard !Task.isCancelled, requestID == token else { return }

                let totalChannels = payload.channels.count + payload.stalkerChannels.count + payload.addonChannels.count
                if sourceLoadStatus?.requestID == token {
                    sourceLoadStatus?.diagnostic = diagnostic?.summary
                    sourceLoadStatus?.phase = .succeeded(
                        channelCount: totalChannels,
                        hasGuide: payload.hasGuideSource,
                        failedSourceCount: 0
                    )
                }

                if activeSidebarItem == .movies {
                    loadActiveVOD(kind: .movie, force: false)
                } else if activeSidebarItem == .series {
                    loadActiveVOD(kind: .series, force: false)
                }
                searchText = ""
#if NUVIO_SIDEBAR_WATCHDOG
                Self.sidebarLogger.notice("playlist load finished kind=\(source.kind.rawValue, privacy: .public) channels=\(payload.channels.count) stalkerChannels=\(payload.stalkerChannels.count) addonChannels=\(payload.addonChannels.count) durationMs=\(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000))")
#endif
                if source.isEnabled && payload.hasGuideSource {
                    loadGuides(for: [payload], replaceAll: false)
                }
            } catch {
                guard !Task.isCancelled, requestID == token else { return }
                if let diagnostic, profileID == diagnosticProfileID { latestXtreamDiagnostic = diagnostic.summary }
                let message = userFacingErrorMessage(for: error)
                errorMessage = message
                if sourceLoadStatus?.requestID == token {
                    sourceLoadStatus?.diagnostic = diagnostic?.summary
                    sourceLoadStatus?.phase = .failed(message: message)
                }
#if NUVIO_SIDEBAR_WATCHDOG
                Self.sidebarLogger.warning("playlist load failed kind=\(source.kind.rawValue, privacy: .public) durationMs=\(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000))")
#endif
            }
            if requestID == token {
                loading = false
                loadTask = nil
                loadingSourceIDs = []
            }
        }
    }

    private func loadEnabledSources(
        _ targets: [IPTVSource],
        showLoadingSpinner: Bool = true,
        showLoadTab: Bool = false
    ) {
        guard !targets.isEmpty else { return }
        loadTask?.cancel()
        let token = UUID()
        requestID = token
        let diagnosticProfileID = profileID
        if targets.contains(where: { $0.kind == .xtream }) { latestXtreamDiagnostic = nil }
        loadingSourceIDs = Set(targets.map(\.id))
        let startedAt = ProcessInfo.processInfo.systemUptime
        if showLoadTab {
            let single = targets.count == 1 ? targets.first : nil
            let title = single.map { displayName(for: $0, url: URL(string: $0.playlistURL)) }
                ?? L10n.format("iptv_multiple_sources_count", fallback: "%d sources", targets.count)
            let kindLabel = single.map { configuredSourceKindLabel(for: $0) }
                ?? L10n.string("iptv_refresh_channels", fallback: "Refresh channels")
            sourceLoadStatus = IPTVSourceLoadStatus(
                requestID: token,
                sourceName: title,
                kindLabel: kindLabel,
                isRefresh: true,
                editableSource: single,
                phase: .loading(startedAt: Date()),
                diagnostic: nil
            )
            showSourceLoadTab()
        }
        if showLoadingSpinner || showLoadTab {
            loading = true
        }
        errorMessage = nil

        loadTask = Task { @MainActor in
            var loadedPayloads: [IPTVLoadedSourcePayload] = []
            var firstError: Error?
            var xtreamDiagnosticsBySourceID: [UUID: (IPTVXtreamLoadDiagnostic, Bool)] = [:]

            await withTaskGroup(of: (IPTVSource, Result<IPTVLoadedSourcePayload, Error>, IPTVXtreamLoadDiagnostic?).self) { group in
                let maxConcurrent = 4
                var nextIndex = 0

                func enqueue(_ index: Int) {
                    let source = targets[index]
                    let diagnostic = source.kind == .xtream ? IPTVXtreamLoadDiagnostic() : nil
                    group.addTask {
                        do {
                            guard let url = URL(string: source.playlistURL) else {
                                throw IPTVSourceStoreError.invalidSource
                            }
                            let payload = try await fetchSourcePayload(for: source, url: url, diagnostic: diagnostic)
                            return (source, .success(payload), diagnostic)
                        } catch {
                            return (source, .failure(error), diagnostic)
                        }
                    }
                }

                while nextIndex < min(targets.count, maxConcurrent) {
                    enqueue(nextIndex)
                    nextIndex += 1
                }

                while let (completedSource, result, diagnostic) = await group.next() {
                    if let diagnostic {
                        let failed: Bool
                        if case .failure = result { failed = true } else { failed = false }
                        xtreamDiagnosticsBySourceID[completedSource.id] = (diagnostic, failed)
                    }
                    loadingSourceIDs.remove(completedSource.id)
                    switch result {
                    case .success(let payload):
                        loadedPayloads.append(payload)
                        if !Task.isCancelled && requestID == token {
                            loadedSourcesByID[payload.source.id] = payload
                            persistLineupToDisk(payload)
                            if let stalkerClient = payload.stalkerClient {
                                IPTVVODLibraryIndex.shared.registerStalkerClient(
                                    stalkerClient,
                                    for: payload.source.id,
                                    profileID: profileID
                                )
                            }
                            errorMessage = nil
                            await rebuildLineupFromLoadedSources(preserveSelection: true)
                            if !showLoadTab && preparedLineup.baseChannels.isEmpty == false {
                                loading = false
                            }
                        }
                    case .failure(let error):
                        if !(error is CancellationError), firstError == nil {
                            firstError = error
                        }
                    }
                    if nextIndex < targets.count {
                        enqueue(nextIndex)
                        nextIndex += 1
                    }
                }
            }

            guard !Task.isCancelled, requestID == token else { return }

            let selectedXtreamTarget = targets.first(where: { target in
                target.kind == .xtream && xtreamDiagnosticsBySourceID[target.id]?.1 == true
            }) ?? targets.first(where: { $0.kind == .xtream })
            var resolvedXtreamDiagnostic: String?
            if profileID == diagnosticProfileID,
               let selectedXtreamTarget,
               let diagnostic = xtreamDiagnosticsBySourceID[selectedXtreamTarget.id]?.0 {
                let xtreamTargets = targets.filter { $0.kind == .xtream }
                if xtreamTargets.count > 1,
                   let sourceIndex = xtreamTargets.firstIndex(where: { $0.id == selectedXtreamTarget.id }) {
                    resolvedXtreamDiagnostic = "Xtream source \(sourceIndex + 1):\n\(diagnostic.summary)"
                } else {
                    resolvedXtreamDiagnostic = diagnostic.summary
                }
                latestXtreamDiagnostic = resolvedXtreamDiagnostic
            }

            if loadedPayloads.isEmpty && loadedSourcesByID.isEmpty, let firstError {
                errorMessage = userFacingErrorMessage(for: firstError)
            } else {
                errorMessage = nil
            }

            await rebuildLineupFromLoadedSources(preserveSelection: true)
            guard !Task.isCancelled, requestID == token else { return }

            if sourceLoadStatus?.requestID == token {
                sourceLoadStatus?.diagnostic = resolvedXtreamDiagnostic
                if loadedPayloads.isEmpty, let firstError {
                    sourceLoadStatus?.phase = .failed(message: userFacingErrorMessage(for: firstError))
                } else {
                    let loadedCount = loadedPayloads.reduce(0) { total, payload in
                        total + payload.channels.count + payload.stalkerChannels.count + payload.addonChannels.count
                    }
                    sourceLoadStatus?.phase = .succeeded(
                        channelCount: loadedCount,
                        hasGuide: loadedPayloads.contains(where: \.hasGuideSource),
                        failedSourceCount: max(0, targets.count - loadedPayloads.count)
                    )
                }
            }
            refreshVODAvailability(probeIfMissing: true)

            if activeSidebarItem == .movies {
                loadActiveVOD(kind: .movie, force: false)
            } else if activeSidebarItem == .series {
                loadActiveVOD(kind: .series, force: false)
            }
#if NUVIO_SIDEBAR_WATCHDOG
            Self.sidebarLogger.notice("multi-source load finished loaded=\(loadedPayloads.count)/\(targets.count) totalChannels=\(preparedLineup.baseChannels.count) durationMs=\(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000))")
#endif
            let guideTargets = loadedPayloads.filter(\.hasGuideSource)
            if !guideTargets.isEmpty {
                loadGuides(for: guideTargets, replaceAll: guideByChannel.isEmpty)
            } else {
                refreshGuideIfDue(now: Date())
            }

            if requestID == token {
                loading = false
                loadTask = nil
                loadingSourceIDs = []
            }
        }
    }

    private func moveSource(_ source: IPTVSource, delta: Int) {
        guard delta != 0,
              let currentIndex = sources.firstIndex(where: { $0.id == source.id }) else { return }
        let targetIndex = currentIndex + delta
        guard sources.indices.contains(targetIndex) else { return }
        var updated = sources
        let moved = updated.remove(at: currentIndex)
        updated.insert(moved, at: targetIndex)
        do {
            try store.save(updated, profileID: profileID)
            withAnimation(.easeInOut(duration: 0.2)) {
                sources = updated
            }
        } catch {
            errorMessage = L10n.string("iptv_error_storage", fallback: "Could not save this source securely on this device.")
            return
        }
        if moved.isEnabled {
            Task { @MainActor in
                await rebuildLineupFromLoadedSources(preserveSelection: true)
            }
        }
    }

    private func toggleSourceEnabled(_ source: IPTVSource) {
        guard let index = sources.firstIndex(where: { $0.id == source.id }) else { return }
        var updated = sources
        updated[index].isEnabled.toggle()
        let toggledSource = updated[index]
        do {
            try store.save(updated, profileID: profileID)
            sources = updated
        } catch {
            errorMessage = L10n.string("iptv_error_storage", fallback: "Could not save this source securely on this device.")
            return
        }

        if toggledSource.isEnabled {
            if let cachedPayload = loadedCache.cachedPayload(profileID: profileID, source: toggledSource) {
                loadedSourcesByID[toggledSource.id] = cachedPayload
                Task { @MainActor in
                    await rebuildLineupFromLoadedSources(preserveSelection: true)
                    if cachedPayload.hasGuideSource {
                        loadGuides(for: [cachedPayload], replaceAll: false)
                    }
                }
            } else {
                restoreFromDiskCacheAndRefreshIfNeeded(
                    missingSources: [toggledSource],
                    existingPayloads: loadedSourcesByID
                )
            }
        } else {
            loadedSourcesByID.removeValue(forKey: toggledSource.id)
            let prefix = IPTVPreparedLineup.guidePrefix(for: toggledSource.id)
            guideByChannel = guideByChannel.filter { !$0.key.hasPrefix(prefix) }
            guideRevision &+= 1
            if enabledSources.isEmpty {
                resetLoadedStateForEmptySources()
            } else {
                Task { @MainActor in
                    await rebuildLineupFromLoadedSources(preserveSelection: true)
                    if activeSidebarItem == .movies {
                        loadActiveVOD(kind: .movie, force: false)
                    } else if activeSidebarItem == .series {
                        loadActiveVOD(kind: .series, force: false)
                    }
                }
            }
        }
    }

    private func remove(_ source: IPTVSource) {
        let updated = sources.filter { $0.id != source.id }
        do {
            try store.save(updated, profileID: profileID)
            sources = updated
            loadedSourcesByID.removeValue(forKey: source.id)
            IPTVLineupDiskCache.shared.removeSource(profileID: profileID, sourceID: source.id)
            let prefix = IPTVPreparedLineup.guidePrefix(for: source.id)
            guideByChannel = guideByChannel.filter { !$0.key.hasPrefix(prefix) }
            guideRevision &+= 1
            let settings = ProfileSettings.store(for: profileID)
            IPTVCategoryPreferencesStore.remove(sourceID: source.id, defaults: settings)
            favorites = IPTVFavoritesStore.removingSource(source.id, from: favorites)
            let favoriteStore = IPTVFavoritesStore(defaults: settings)
            favoriteStore.save(favorites)
            favoriteOrder = favoriteOrder.filter { favorites.contains($0) }
            favoriteStore.saveOrder(favoriteOrder)
            let recent = IPTVRecentChannelStore(defaults: settings)
            recent.removeIfOwned(by: source.id)
            recentChannelKeys = recent.loadAll()
            if enabledSources.isEmpty {
                resetLoadedStateForEmptySources()
            } else {
                Task { @MainActor in
                    await rebuildLineupFromLoadedSources(preserveSelection: true)
                }
            }
        } catch {
            errorMessage = L10n.string("iptv_delete_error", fallback: "Could not delete this source.")
        }
    }

    private func resetSourceEditor() {
        editingID = nil
        sourceName = ""
        sourceURL = ""
        sourceKind = .xtream
        username = ""
        password = ""
        mac = ""
        addonCatalogID = ""
        addonCatalogType = ""
        addonDisplayName = ""
        hasLoadedAddonChoices = false
        transportPreference = .automatic
        customEPGURL = ""
        epgTimeOffsetHours = 0
        customUserAgent = ""
        epgNameMatchingEnabled = true
    }

    private func edit(_ source: IPTVSource) {
        editingID = source.id
        sourceName = source.name
        sourceURL = source.playlistURL
        sourceKind = source.kind
        username = source.username ?? ""
        password = source.password ?? ""
        mac = source.mac ?? ""
        addonCatalogID = source.addonCatalogID ?? ""
        addonCatalogType = source.addonCatalogType ?? ""
        addonDisplayName = source.addonName ?? ""
        transportPreference = source.transportPreference
        customEPGURL = source.customEPGURL ?? ""
        epgTimeOffsetHours = source.epgTimeOffsetHours ?? 0
        customUserAgent = source.customUserAgent ?? ""
        epgNameMatchingEnabled = source.epgNameMatchingEnabled
        showingCredentialsModal = true
    }

    private var activeGuidePayloads: [IPTVLoadedSourcePayload] {
        enabledSources.compactMap { source in
            guard let payload = loadedSourcesByID[source.id], payload.hasGuideSource else { return nil }
            return payload
        }
    }

    private var hasConfiguredGuideSource: Bool {
        !activeGuidePayloads.isEmpty
    }

    /// Fetches guides across all enabled sources when IPTVGuideRefreshPolicy.shouldLoad says so.
    private func refreshGuideIfDue(now: Date) {
        let payloads = activeGuidePayloads
        let hasMatchableChannels = preparedLineup.hasGuideIDs || payloads.contains { $0.source.epgNameMatchingEnabled }
        guard isActive, scenePhase == .active, !loading,
              !payloads.isEmpty,
              hasMatchableChannels,
              IPTVGuideRefreshPolicy.shouldLoad(isLoading: guideTask != nil, nextRefresh: guideNextRefresh, now: now)
        else { return }
        loadGuides(for: payloads, replaceAll: true)
    }

    private func retryGuide() {
        guideNextRefresh = nil
        refreshGuideIfDue(now: Date())
    }

    /// Loads XMLTV and native add-on EPG feeds across one or more enabled sources.
    /// Every programme's channelID is scoped by its sourceID so multiple sources
    /// coexist in `guideByChannel` without colliding.
    private func loadGuides(for payloads: [IPTVLoadedSourcePayload], replaceAll: Bool) {
        let validPayloads = payloads.filter(\.hasGuideSource)
        guard !validPayloads.isEmpty else { return }
        let now = Date()
        let window = IPTVGuideRefreshPolicy.window(around: now)
        let previousGuideByChannel = guideByChannel
        let token = UUID()
        let startedAt = ProcessInfo.processInfo.systemUptime
#if NUVIO_SIDEBAR_WATCHDOG
        let cachedGuidePresent = !guideByChannel.isEmpty
        let watchdogToken = String(token.uuidString.prefix(8)).lowercased()
        let guideWatchdog = GuideLoadWatchdog(
            startedAt: startedAt,
            token: watchdogToken,
            cachedGuidePresent: cachedGuidePresent,
            logger: Self.sidebarLogger
        )
#endif
        guideRequestID = token
        guideTask?.cancel()
        let targetSourceIDs = Set(validPayloads.map(\.source.id))

        guideTask = Task { @MainActor in
#if NUVIO_SIDEBAR_WATCHDOG
            var watchdogStatus = "stale"
            defer { guideWatchdog.finish(status: Task.isCancelled ? "cancelled" : watchdogStatus) }
#endif
            @MainActor func stillCurrent() -> Bool {
                !Task.isCancelled && guideRequestID == token
                    && ProfileSettings.activeProfileID == profileID
            }

            var accumulatedScopedProgrammes: [IPTVProgramme] = []
            var totalFailedFeeds = 0
            var succeededSources = 0

            await withTaskGroup(of: (UUID, Result<IPTVGuideBatch, Error>).self) { group in
                let maxConcurrentSources = 2
                var nextIndex = 0

                func enqueue(_ index: Int) {
                    let payload = validPayloads[index]
                    let sourceID = payload.source.id
                    group.addTask {
                        do {
                            let batch: IPTVGuideBatch
                            let timeOffsetSeconds = (payload.source.epgTimeOffsetHours ?? 0) * 3600
                            let nameMatchingEnabled = payload.source.epgNameMatchingEnabled
                            if !payload.guideURLs.isEmpty {
                                let explicitIDs = Set(
                                    payload.channels.compactMap(\.guideID) + payload.addonChannels.compactMap(\.guideID)
                                )
                                var channelNamesByID: [String: [String]] = [:]
                                if nameMatchingEnabled {
                                    for ch in payload.channels {
                                        let key = IPTVChannelNameNormalizer.normalizeForEPG(ch.name)
                                        guard !key.isEmpty else { continue }
                                        let rawKey = ch.guideID ?? "name:\(ch.id)"
                                        var list = channelNamesByID[key] ?? []
                                        if !list.contains(rawKey) { list.append(rawKey) }
                                        channelNamesByID[key] = list
                                    }
                                    for stk in payload.stalkerChannels {
                                        let key = IPTVChannelNameNormalizer.normalizeForEPG(stk.name)
                                        guard !key.isEmpty else { continue }
                                        let rawKey = "name:\(stk.id)"
                                        var list = channelNamesByID[key] ?? []
                                        if !list.contains(rawKey) { list.append(rawKey) }
                                        channelNamesByID[key] = list
                                    }
                                    for addon in payload.addonChannels {
                                        let key = IPTVChannelNameNormalizer.normalizeForEPG(addon.name)
                                        guard !key.isEmpty else { continue }
                                        let rawKey = addon.guideID ?? "name:\(addon.id)"
                                        var list = channelNamesByID[key] ?? []
                                        if !list.contains(rawKey) { list.append(rawKey) }
                                        channelNamesByID[key] = list
                                    }
                                }
                                guard !explicitIDs.isEmpty || !channelNamesByID.isEmpty else {
                                    return (sourceID, .success(IPTVGuideBatch(programmes: [], failedFeedCount: 0)))
                                }
                                let reader = payload.guideNeedsSameOrigin
                                    ? IPTVGuideLoader(session: IPTVAuthenticatedSession.shared)
                                    : guideLoader
                                batch = try await reader.load(
                                    urls: payload.guideURLs,
                                    channelIDs: explicitIDs,
                                    window: window,
                                    userAgent: payload.source.customUserAgent,
                                    channelNamesByID: channelNamesByID,
                                    timeOffsetSeconds: timeOffsetSeconds
                                ) { programmes in
                                    guard stillCurrent() else { return }
                                    let scoped = programmes.map {
                                        IPTVProgramme(
                                            channelID: IPTVPreparedLineup.scopedGuideID(sourceID: sourceID, rawGuideID: $0.channelID),
                                            title: $0.title,
                                            start: $0.start,
                                            end: $0.end
                                        )
                                    }
                                    let merged = await mergedGuide(scoped, retaining: guideByChannel, at: Date())
                                    guard stillCurrent() else { return }
                                    guideByChannel = merged
                                    guideRevision &+= 1
                                    if activeSidebarItem == .sportsNow || activeSidebarItem == .search {
                                        recomputeVisibleChannels()
                                    }
#if NUVIO_SIDEBAR_WATCHDOG
                                    guideWatchdog.recordFirstListingsIfNeeded(programmeCount: merged.isEmpty ? 0 : scoped.count)
#endif
                                    if !guideByChannel.isEmpty { guideUnavailable = false }
                                    storeGuideCache()
                                }
                            } else if payload.addonHasGuide, let client = payload.addonClient {
                                let rawIDs = Set(payload.addonChannels.compactMap(\.guideID))
                                guard !rawIDs.isEmpty else {
                                    return (sourceID, .success(IPTVGuideBatch(programmes: [], failedFeedCount: 0)))
                                }
                                batch = try await client.loadGuide(channelIDs: rawIDs, window: window) { programmes in
                                    guard stillCurrent() else { return }
                                    let scoped = programmes.map {
                                        IPTVProgramme(
                                            channelID: IPTVPreparedLineup.scopedGuideID(sourceID: sourceID, rawGuideID: $0.channelID),
                                            title: $0.title,
                                            start: $0.start,
                                            end: $0.end
                                        )
                                    }
                                    let merged = await mergedGuide(scoped, retaining: guideByChannel, at: Date())
                                    guard stillCurrent() else { return }
                                    guideByChannel = merged
                                    guideRevision &+= 1
                                    if activeSidebarItem == .sportsNow || activeSidebarItem == .search {
                                        recomputeVisibleChannels()
                                    }
                                    if !guideByChannel.isEmpty { guideUnavailable = false }
                                    storeGuideCache()
                                }
                            } else {
                                return (sourceID, .success(IPTVGuideBatch(programmes: [], failedFeedCount: 0)))
                            }
                            let scopedProgrammes = batch.programmes.map {
                                IPTVProgramme(
                                    channelID: IPTVPreparedLineup.scopedGuideID(sourceID: sourceID, rawGuideID: $0.channelID),
                                    title: $0.title,
                                    start: $0.start,
                                    end: $0.end
                                )
                            }
                            return (sourceID, .success(IPTVGuideBatch(programmes: scopedProgrammes, failedFeedCount: batch.failedFeedCount)))
                        } catch {
                            return (sourceID, .failure(error))
                        }
                    }
                }

                while nextIndex < min(validPayloads.count, maxConcurrentSources) {
                    enqueue(nextIndex)
                    nextIndex += 1
                }

                while let (sourceID, result) = await group.next() {
                    switch result {
                    case .success(let batch):
                        succeededSources += 1
                        totalFailedFeeds += batch.failedFeedCount
                        accumulatedScopedProgrammes.append(contentsOf: batch.programmes)
                        if let payload = validPayloads.first(where: { $0.source.id == sourceID }),
                           !batch.programmes.isEmpty {
                            let currentProfileID = profileID
                            let source = payload.source
                            let programmesToCache = batch.programmes
                            Task.detached(priority: .utility) {
                                IPTVLineupDiskCache.shared.saveGuide(
                                    profileID: currentProfileID,
                                    source: source,
                                    programmes: programmesToCache
                                )
                            }
                        }
                    case .failure(let error):
                        if !(error is CancellationError) {
                            totalFailedFeeds += 1
                        }
                    }
                    if nextIndex < validPayloads.count {
                        enqueue(nextIndex)
                        nextIndex += 1
                    }
                }
            }

            guard stillCurrent() else { return }
            let finishedAt = Date()
            guideNow = finishedAt

            if succeededSources == 0 {
                guideFailures += 1
                guideNextRefresh = IPTVGuideRefreshPolicy.retry(afterFailures: guideFailures, at: finishedAt)
                guideUnavailable = guideByChannel.isEmpty
                storeGuideCache()
#if NUVIO_SIDEBAR_WATCHDOG
                watchdogStatus = "error"
#endif
                guideTask = nil
                return
            }

            let retainedBase: [String: [IPTVProgramme]]
            if replaceAll && totalFailedFeeds == 0 {
                retainedBase = [:]
            } else if !replaceAll && totalFailedFeeds == 0 {
                let targetPrefixes = targetSourceIDs.map { IPTVPreparedLineup.guidePrefix(for: $0) }
                retainedBase = previousGuideByChannel.filter { key, _ in
                    !targetPrefixes.contains { key.hasPrefix($0) }
                }
            } else {
                retainedBase = previousGuideByChannel
            }

            let updatedGuide = retainedBase.isEmpty
                ? await groupedGuide(accumulatedScopedProgrammes)
                : await mergedGuide(accumulatedScopedProgrammes, retaining: retainedBase, at: finishedAt)
            guard stillCurrent() else { return }
            guideByChannel = updatedGuide
            guideRevision &+= 1
#if NUVIO_SIDEBAR_WATCHDOG
            guideWatchdog.recordFirstListingsIfNeeded(programmeCount: accumulatedScopedProgrammes.count)
#endif
            if totalFailedFeeds == 0 {
                guideFailures = 0
                let allProgrammes = updatedGuide.values.flatMap { $0 }
                guideNextRefresh = IPTVGuideRefreshPolicy.nextRefresh(after: allProgrammes, loadedAt: now)
                guideUnavailable = false
            } else {
                guideFailures += 1
                let retry = IPTVGuideRefreshPolicy.retry(afterFailures: guideFailures, at: finishedAt)
                guideNextRefresh = max(retry, finishedAt.addingTimeInterval(IPTVGuideRefreshPolicy.minInterval))
                guideUnavailable = guideByChannel.isEmpty
            }
            if activeSidebarItem == .sportsNow || activeSidebarItem == .search {
                recomputeVisibleChannels()
            }
            storeGuideCache()
            publishHomeLiveSnapshot()
#if NUVIO_SIDEBAR_WATCHDOG
            watchdogStatus = accumulatedScopedProgrammes.isEmpty ? "empty" : "success"
            Self.sidebarLogger.notice("guide load finished sources=\(validPayloads.count) programmes=\(accumulatedScopedProgrammes.count) failedFeeds=\(totalFailedFeeds) durationMs=\(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000))")
#endif
            guideTask = nil
        }
    }

    private func mergedGuide(
        _ programmes: [IPTVProgramme],
        retaining previous: [String: [IPTVProgramme]],
        at now: Date
    ) async -> [String: [IPTVProgramme]] {
        await Task.detached(priority: .utility) {
            let lowerBound = now.addingTimeInterval(-IPTVGuideRefreshPolicy.lookBehind)
            let upperBound = now.addingTimeInterval(IPTVGuideRefreshPolicy.lookAhead)
            if previous.isEmpty {
                return Dictionary(grouping: programmes.filter {
                    $0.end > lowerBound && $0.start < upperBound
                }, by: \.channelID)
            }
            var byChannel: [String: [Date: IPTVProgramme]] = [:]
            for (channelID, schedules) in previous {
                for programme in schedules where programme.end > lowerBound && programme.start < upperBound {
                    byChannel[channelID, default: [:]][programme.start] = programme
                }
            }
            for programme in programmes where programme.end > lowerBound && programme.start < upperBound {
                byChannel[programme.channelID, default: [:]][programme.start] = programme
            }
            return byChannel.mapValues { $0.values.sorted { $0.start < $1.start } }
        }
        .value
    }

    private func groupedGuide(_ programmes: [IPTVProgramme]) async -> [String: [IPTVProgramme]] {
        await Task.detached(priority: .utility) {
            Dictionary(grouping: programmes, by: \.channelID)
        }.value
    }
}

// Prepared lineup and channel grouping models live in Core/IPTV/IPTVChannelGrouping.swift.

@MainActor
private final class IPTVFavoriteFocusMemory {
    var lastFocusedID: String?
}

enum IPTVLiveFocusPolicy {
    enum ChannelListTarget: Equatable {
        case channel(String)
        case preview
    }

    enum CategoryListTarget: Equatable {
        case category(String)
        case showHiddenToggle
        case preview
    }

    static func activeTabAfterSidebarSelection(
        current: IPTVLiveView.IPTVNavTab,
        selected: IPTVLiveView.IPTVNavTab
    ) -> IPTVLiveView.IPTVNavTab {
        selected == .settings ? current : selected
    }

    static func isSidebarTabFocusable(
        _ tab: IPTVLiveView.IPTVNavTab,
        activeTab: IPTVLiveView.IPTVNavTab,
        focusedTab: IPTVLiveView.IPTVNavTab?
    ) -> Bool {
        tab == activeTab || focusedTab != nil
    }

    static func shouldRedirectTopBarEntry(
        previousIsTabBar: Bool,
        nextIsTabBar: Bool,
        hasNextFocusItem: Bool,
        focusHeading: UIFocusHeading,
        isEnabled: Bool
    ) -> Bool {
        TopBarEntryFocusObserver.shouldRedirect(
            previousIsTabBar: previousIsTabBar,
            nextIsTabBar: nextIsTabBar,
            hasNextFocusItem: hasNextFocusItem,
            focusHeading: focusHeading,
            isEnabled: isEnabled
        )
    }

    static func showsInlinePreview(for tab: IPTVLiveView.IPTVNavTab) -> Bool {
        switch tab {
        case .movies, .series, .sportsNow, .guide, .sourceLoad, .settings:
            return false
        case .search, .liveTV, .channels, .favorites, .categories, .recent:
            return true
        }
    }

    static func visibleSidebarTabs(
        hasVODMovies: Bool,
        hasVODSeries: Bool,
        hasSourceLoadStatus: Bool = false
    ) -> [IPTVLiveView.IPTVNavTab] {
        IPTVLiveView.IPTVNavTab.allCases.filter { tab in
            switch tab {
            case .movies: return hasVODMovies
            case .series: return hasVODSeries
            case .sourceLoad: return hasSourceLoadStatus
            default: return true
            }
        }
    }

    static func channelListTarget(
        for tab: IPTVLiveView.IPTVNavTab,
        visibleChannelIDs: [String],
        selectedChannelID: String?,
        lastFocusedFavoriteID: String?
    ) -> ChannelListTarget {
        guard !visibleChannelIDs.isEmpty else { return .preview }
        let visibleSet = Set(visibleChannelIDs)
        if tab == .favorites,
           let lastFocusedFavoriteID,
           visibleSet.contains(lastFocusedFavoriteID) {
            return .channel(lastFocusedFavoriteID)
        }
        if let selectedChannelID, visibleSet.contains(selectedChannelID) {
            return .channel(selectedChannelID)
        }
        if let first = visibleChannelIDs.first {
            return .channel(first)
        }
        return .preview
    }

    static func categoryListTarget(
        categoryChooserGroups: [String],
        selectedCategory: String,
        allCategoriesID: String,
        hasHiddenCategoryGroups: Bool
    ) -> CategoryListTarget {
        if selectedCategory != allCategoriesID, categoryChooserGroups.contains(selectedCategory) {
            return .category(selectedCategory)
        }
        if let first = categoryChooserGroups.first {
            return .category(first)
        }
        if hasHiddenCategoryGroups {
            return .showHiddenToggle
        }
        return .preview
    }
}

private struct IPTVChannelFocusRequest: Equatable {
    let id = UUID()
    let tab: IPTVLiveView.IPTVNavTab
    let targetID: String
}

private struct IPTVCategoryFocusRequest: Equatable {
    enum Target: Equatable {
        case group(String)
        case showHiddenToggle
    }

    let id: UUID
    let target: Target

    init(id: UUID = UUID(), groupID: String) {
        self.id = id
        self.target = .group(groupID)
    }

    init(id: UUID = UUID(), target: Target) {
        self.id = id
        self.target = target
    }
}

// MARK: - Isolated Subviews

private struct IPTVSidebarView: View {
    let visibleTabs: [IPTVLiveView.IPTVNavTab]
    let activeSidebarItem: IPTVLiveView.IPTVNavTab
    let loading: Bool
    var loadingText: String? = nil
    let isActive: Bool
    let focusSidebarRequestID: UUID
    let onSelect: (IPTVLiveView.IPTVNavTab) -> Void

    @FocusState private var focusedTab: IPTVLiveView.IPTVNavTab?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("nav_live_tv", fallback: "Live TV"))
                .font(.system(size: 38, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.bottom, 14)
                .padding(.leading, 10)

            ForEach(visibleTabs, id: \.self) { tab in
                let isSelected = activeSidebarItem == tab
                let isFocused = focusedTab == tab
                let isFocusable = IPTVLiveFocusPolicy.isSidebarTabFocusable(
                    tab,
                    activeTab: activeSidebarItem,
                    focusedTab: focusedTab
                )

                Button {
                    onSelect(tab)
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(isFocused ? .black : (isSelected ? .white.opacity(0.92) : .white.opacity(0.78)))
                            .frame(width: 24)
                        Text(tab.title)
                            .font(.system(size: 21, weight: (isFocused || isSelected) ? .bold : .medium))
                            .foregroundColor(isFocused ? .black : (isSelected ? .white.opacity(0.96) : .white.opacity(0.82)))
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                    .background(
                        Capsule()
                            .fill(
                                isFocused
                                    ? Color.white
                                    : (isSelected ? Color.white.opacity(0.14) : Color.white.opacity(0.06))
                            )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isFocused
                                    ? Color.clear
                                    : Color.white.opacity(isSelected ? 0.14 : 0.07),
                                lineWidth: 1
                            )
                    )
                    .animation(.easeOut(duration: 0.14), value: isSelected)
                }
                .buttonStyle(PosterCardButtonStyle())
                .focusEffectDisabledIfAvailable()
                .scaleEffect(isFocused ? 1.04 : 1.0)
                .zIndex(isFocused ? 1 : 0)
                .animation(.easeOut(duration: 0.14), value: isFocused)
                .focused($focusedTab, equals: tab)
                .disabled(!isFocusable)
            }

            Spacer()

            if loading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(loadingText ?? L10n.string("iptv_loading_source", fallback: "Loading source…"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .padding(.leading, 8)
            }
        }
        .focusSection()
        .defaultFocusIfAvailable($focusedTab, activeSidebarItem)
        .onChange(of: focusSidebarRequestID) { _, _ in
            Task { @MainActor in
                await Task.yield()
                guard isActive else { return }
                focusedTab = activeSidebarItem
            }
        }
    }
}

private struct IPTVSourcePillsRow: View, Equatable {
    let sources: [IPTVSource]
    let selectedSourceID: UUID?
    let onSelect: (UUID?) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sources == rhs.sources && lhs.selectedSourceID == rhs.selectedSourceID
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                pillButton(
                    title: L10n.string("iptv_all_sources", fallback: "All sources"),
                    isSelected: selectedSourceID == nil
                ) {
                    onSelect(nil)
                }

                ForEach(sources) { source in
                    pillButton(
                        title: source.name,
                        isSelected: selectedSourceID == source.id
                    ) {
                        onSelect(source.id)
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .frame(height: 46)
    }

    private func pillButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: isSelected ? .bold : .medium))
                .foregroundColor(isSelected ? .black : .white.opacity(0.88))
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(isSelected ? Color(red: 0.72, green: 0.48, blue: 1.0) : Color.white.opacity(0.08))
                )
                .overlay(IPTVFocusOutline(
                    shape: Capsule(),
                    color: isSelected ? Color.white : nil
                ))
        }
        .buttonStyle(PosterCardButtonStyle())
    }
}

private struct IPTVCategoryPillsRow: View, Equatable {
    let categories: [String]
    let selectedCategory: String
    let customNames: [String: String]
    let onSelect: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.categories == rhs.categories
            && lhs.selectedCategory == rhs.selectedCategory
            && lhs.customNames == rhs.customNames
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(categories, id: \.self) { category in
                    let isSelected = selectedCategory == category
                    let label = category == IPTVLiveView.allCategoriesID
                        ? L10n.string("action_all", fallback: "All")
                        : (customNames[category] ?? category)
                    Button {
                        onSelect(category)
                    } label: {
                        Text(label)
                            .font(.system(size: 20, weight: isSelected ? .bold : .medium))
                            .foregroundColor(isSelected ? .black : .white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background(
                                Capsule()
                                    .fill(isSelected ? Color.white : Color.white.opacity(0.12))
                            )
                            .overlay(IPTVFocusOutline(
                                shape: Capsule(),
                                color: isSelected ? Color.black.opacity(0.8) : nil
                            ))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                }
            }
            .padding(.vertical, 2)
        }
        .frame(height: 56)
    }
}

private struct IPTVChannelListCard: View {
    private static let initialRenderBatch = 200
    private static let renderBatchStep = 250
    private static let prefetchThreshold = 60

    let sectionTitle: String
    let emptySectionMessage: String
    let activeSidebarItem: IPTVLiveView.IPTVNavTab
    let selectedCategory: String
    let isChoosingCategory: Bool
    let hasHiddenCategoryGroups: Bool
    let showingHiddenCategories: Bool
    let categoryChooserGroups: [String]
    let categoryPreferences: IPTVCategoryPreferences
    let renamingCategoryID: String?
    @Binding var categoryNameDraft: String
    @Binding var isCategoryNameEditing: Bool
    @Binding var searchText: String
    let visibleChannels: [IPTVIndexedChannel]
    let selectedChannelID: String?
    let favorites: Set<String>
    let favoriteKeys: [String: String]
    let hiddenChannelKeys: Set<String>
    let sortOrder: IPTVChannelSortOrder
    let guideByChannel: [String: [IPTVProgramme]]
    let guideRevision: Int
    let guideNow: Date
    let cardSurfaceFill: Color
    let isActive: Bool
    let searchFocusRequestID: UUID
    let channelFocusRequest: IPTVChannelFocusRequest?
    let favoriteFocusMemory: IPTVFavoriteFocusMemory
    let categoryFocusRequest: IPTVCategoryFocusRequest?

    let onToggleShowingHiddenCategories: () -> Void
    let onCycleSortOrder: () -> Void
    let onCommitCategoryRename: () -> Void
    let onSelectCategory: (String) -> Void
    let onMoveCategory: (String, Int) -> Void
    let onSetCategoryHidden: (Bool, String) -> Void
    let onBeginCategoryRename: (String) -> Void
    let onSelectChannel: (IPTVBaseChannel) -> Void
    let onPlayChannel: (IPTVBaseChannel) -> Void
    let onToggleFavorite: (String) -> Void
    let onMoveFavorite: (String, Int) -> Void
    let onSetChannelHidden: (Bool, IPTVBaseChannel) -> Void
    let onBeginChannelRename: (IPTVBaseChannel) -> Void
    let onAddToMultiview: (IPTVBaseChannel) -> Void

    @FocusState private var isChannelSearchFocused: Bool
    @FocusState private var isShowHiddenCategoriesFocused: Bool
    @FocusState private var focusedCategoryRowID: String?
    @FocusState private var focusedChannelRowID: String?
    @State private var renderedChannelLimit = initialRenderBatch

    private var listResetKey: String {
        "\(activeSidebarItem.rawValue)|\(selectedCategory)|\(visibleChannels.count)|\(visibleChannels.first?.id ?? "")"
    }

    var body: some View {
        let totalVisibleCount = visibleChannels.count
        let renderedCount = min(totalVisibleCount, renderedChannelLimit)
        let renderedSlice = visibleChannels.prefix(renderedCount)
        let hasGuide = !guideByChannel.isEmpty
        let isFavoritesTab = activeSidebarItem == .favorites

        return VStack(alignment: .leading, spacing: 14) {
            // Card Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(sectionTitle)
                        .font(.system(size: 23, weight: .bold))
                        .foregroundColor(.white)
                    Text(isChoosingCategory
                        ? "\(L10n.format("iptv_categories_count", fallback: "%d categories", categoryChooserGroups.count)) • \(L10n.string("iptv_category_manage_hint", fallback: "Hold Select to hide or reorder"))"
                        : L10n.format("iptv_channels_count", fallback: "%d channels", totalVisibleCount))
                        .font(.system(size: 16))
                        .foregroundColor(Color.white.opacity(0.5))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer()
                if isChoosingCategory && hasHiddenCategoryGroups {
                    Button(showingHiddenCategories
                        ? L10n.string("iptv_hide_hidden_categories", fallback: "Hide hidden")
                        : L10n.string("iptv_show_hidden_categories", fallback: "Show hidden")) {
                        onToggleShowingHiddenCategories()
                    }
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                    .overlay(IPTVFocusOutline(shape: Capsule()))
                    .buttonStyle(PosterCardButtonStyle())
                    .focused($isShowHiddenCategoriesFocused)
                } else if !isChoosingCategory && activeSidebarItem != .favorites && activeSidebarItem != .recent {
                    Button {
                        onCycleSortOrder()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 14, weight: .semibold))
                            Text(sortOrder == .default ? L10n.string("iptv_sort_action", fallback: "Sort") : sortOrder.shortLabel)
                                .font(.system(size: 16, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(sortOrder == .default ? .white.opacity(0.88) : .black)
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                        .background(Capsule().fill(sortOrder == .default ? Color.white.opacity(0.12) : Color.white))
                        .overlay(IPTVFocusOutline(shape: Capsule(), color: sortOrder == .default ? nil : Color.black.opacity(0.8)))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .buttonStyle(PosterCardButtonStyle())
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)

            if activeSidebarItem == .search {
                IPTVGlassSearchField(
                    text: $searchText,
                    placeholder: L10n.string("iptv_search_placeholder", fallback: "Search for channel or program"),
                    isFocused: $isChannelSearchFocused
                )
                .padding(.horizontal, 14)
                .onAppear { DispatchQueue.main.async { isChannelSearchFocused = true } }
                .onChange(of: searchFocusRequestID) { _, _ in
                    DispatchQueue.main.async { isChannelSearchFocused = true }
                }
            }

            if isChoosingCategory {
                HiddenIPTVTextField(
                    text: $categoryNameDraft,
                    isEditing: $isCategoryNameEditing,
                    placeholder: L10n.string("iptv_category_new_name", fallback: "New name"),
                    autocapitalizationType: .words,
                    onCommit: onCommitCategoryRename
                )
                .frame(width: 1, height: 1)
                .offset(x: -4_000)
                .allowsHitTesting(false)
            }

            // Channels / Categories List
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        if isChoosingCategory {
                            let categoryCount = categoryChooserGroups.count
                            ForEach(Array(categoryChooserGroups.enumerated()), id: \.element) { index, group in
                                categoryChooserRow(index: index, categoryCount: categoryCount, group: group)
                            }
                        } else if visibleChannels.isEmpty {
                            Text(emptySectionMessage)
                                .font(.system(size: 19, weight: .medium))
                                .foregroundColor(.white.opacity(0.55))
                                .frame(maxWidth: .infinity, minHeight: 100)
                        } else {
                            ForEach(renderedSlice) { item in
                                let rowEPG = rowProgramInfo(for: item.channel, hasGuide: hasGuide)
                                let rowIsFavorite = isFavorite(channelID: item.id)
                                let rowIsHidden = hiddenChannelKeys.contains(item.id)
                                IPTVChannelRowView(
                                    channelNumber: item.number,
                                    visibleCount: totalVisibleCount,
                                    channel: item.channel,
                                    programTitle: rowEPG.title,
                                    programProgress: rowEPG.progress,
                                    isSelected: selectedChannelID == item.id,
                                    isFavorite: rowIsFavorite,
                                    isHiddenChannel: rowIsHidden,
                                    isFavoritesTab: isFavoritesTab,
                                    onSelect: { onSelectChannel(item.channel) },
                                    onPlay: { onPlayChannel(item.channel) },
                                    onToggleFavorite: { onToggleFavorite(item.id) },
                                    onMoveFavorite: { direction in onMoveFavorite(item.id, direction) },
                                    onToggleHidden: { onSetChannelHidden(!rowIsHidden, item.channel) },
                                    onRename: { onBeginChannelRename(item.channel) },
                                    onAddToMultiview: { onAddToMultiview(item.channel) },
                                    onFavoriteFocusGained: isFavoritesTab ? { favoriteFocusMemory.lastFocusedID = item.id } : nil
                                )
                                .equatable()
                                .focused($focusedChannelRowID, equals: item.id)
                                .id(item.id)
                                .onAppear {
                                    if item.number >= renderedChannelLimit - Self.prefetchThreshold,
                                       renderedChannelLimit < totalVisibleCount {
                                        renderedChannelLimit = min(totalVisibleCount, renderedChannelLimit + Self.renderBatchStep)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 2)
                    .padding(.bottom, 14)
                }
                .scrollClipDisabled(false)
                .clipped()
                .focusSection()
                .onChange(of: listResetKey) { _, _ in
                    renderedChannelLimit = Self.initialRenderBatch
                }
                .onChange(of: categoryFocusRequest, initial: true) { _, request in
                    guard let request, isChoosingCategory else { return }
                    Task { @MainActor in
                        await Task.yield()
                        guard isActive, isChoosingCategory, categoryFocusRequest == request else { return }
                        switch request.target {
                        case .group(let groupID):
                            proxy.scrollTo(groupID, anchor: .center)
                            await Task.yield()
                            guard isActive, isChoosingCategory, categoryFocusRequest == request else { return }
                            focusedCategoryRowID = groupID
                        case .showHiddenToggle:
                            await Task.yield()
                            guard isActive, isChoosingCategory, categoryFocusRequest == request else { return }
                            isShowHiddenCategoriesFocused = true
                        }
                    }
                }
                .onChange(of: channelFocusRequest, initial: true) { _, request in
                    guard let request,
                          !isChoosingCategory,
                          activeSidebarItem == request.tab,
                          let targetIndex = visibleChannels.firstIndex(where: { $0.id == request.targetID }) else { return }
                    if targetIndex >= renderedChannelLimit {
                        renderedChannelLimit = min(visibleChannels.count, targetIndex + Self.renderBatchStep)
                    }
                    Task { @MainActor in
                        await Task.yield()
                        guard !isChoosingCategory,
                              activeSidebarItem == request.tab,
                              channelFocusRequest == request else { return }
                        proxy.scrollTo(request.targetID, anchor: .center)
                        await Task.yield()
                        guard isActive,
                              !isChoosingCategory,
                              activeSidebarItem == request.tab,
                              channelFocusRequest == request else { return }
                        focusedChannelRowID = request.targetID
                    }
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(cardSurfaceFill)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private func categoryChooserRow(index: Int, categoryCount: Int, group: String) -> some View {
        let hidden = categoryPreferences.hiddenGroupIDs.contains(group)
        let displayName = categoryPreferences.customNames[group] ?? group
        let trimmedDraft = categoryNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let labelTitle = (renamingCategoryID == group && !trimmedDraft.isEmpty) ? categoryNameDraft : displayName

        return Button {
            if hidden {
                onSetCategoryHidden(false, group)
            } else {
                onSelectCategory(group)
            }
        } label: {
            HStack {
                Text(labelTitle)
                    .lineLimit(1)
                Spacer()
                if hidden {
                    Label(L10n.string("iptv_category_hidden", fallback: "Hidden"), systemImage: "eye.slash")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                }
            }
            .font(.system(size: 19, weight: .medium))
            .foregroundColor(.white.opacity(0.88))
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 66, maxHeight: 66, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.055)))
            .overlay(IPTVFocusOutline(shape: RoundedRectangle(cornerRadius: 12)))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedCategoryRowID, equals: group)
        .accessibilityHint(hidden
            ? L10n.string("iptv_category_unhide_hint", fallback: "Shows the category again")
            : L10n.string("iptv_category_open_hint", fallback: "Opens the category"))
        .contextMenu {
            Button(L10n.string("iptv_move_up", fallback: "Move up"), systemImage: "arrow.up") {
                onMoveCategory(group, -1)
            }
            .disabled(index == 0)

            Button(L10n.string("iptv_move_down", fallback: "Move down"), systemImage: "arrow.down") {
                onMoveCategory(group, 1)
            }
            .disabled(index >= categoryCount - 1)

            Button(
                hidden
                    ? L10n.string("iptv_show_category", fallback: "Show category")
                    : L10n.string("iptv_hide_category", fallback: "Hide category"),
                systemImage: hidden ? "eye" : "eye.slash"
            ) {
                onSetCategoryHidden(!hidden, group)
            }

            Button(L10n.string("iptv_rename", fallback: "Rename"), systemImage: "pencil") {
                onBeginCategoryRename(group)
            }
        }
    }

    private func isFavorite(channelID: String) -> Bool {
        if let key = favoriteKeys[channelID] {
            return favorites.contains(key)
        }
        return favorites.contains(channelID)
    }

    private func rowProgramInfo(for channel: IPTVBaseChannel, hasGuide: Bool) -> (title: String?, progress: CGFloat?) {
        guard hasGuide,
              let programmes = channel.guideLookupKeys().lazy.compactMap({ guideByChannel[$0] }).first(where: { !$0.isEmpty }),
              let current = IPTVChannelGuideLookup.currentProgramme(in: programmes, at: guideNow) else {
            return (nil, nil)
        }
        let total = current.end.timeIntervalSince(current.start)
        let progress: CGFloat = total > 0
            ? CGFloat(min(max(guideNow.timeIntervalSince(current.start) / total, 0.0), 1.0))
            : 0
        return (current.title, progress)
    }
}

private struct IPTVChannelRowView: View, Equatable {
    let channelNumber: Int
    let visibleCount: Int
    let channel: IPTVBaseChannel
    let programTitle: String?
    let programProgress: CGFloat?
    let isSelected: Bool
    let isFavorite: Bool
    let isHiddenChannel: Bool
    let isFavoritesTab: Bool
    let onSelect: () -> Void
    let onPlay: () -> Void
    let onToggleFavorite: () -> Void
    let onMoveFavorite: (Int) -> Void
    let onToggleHidden: () -> Void
    let onRename: () -> Void
    let onAddToMultiview: () -> Void
    let onFavoriteFocusGained: (() -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.channelNumber == rhs.channelNumber
            && lhs.visibleCount == rhs.visibleCount
            && lhs.channel == rhs.channel
            && lhs.programTitle == rhs.programTitle
            && lhs.programProgress == rhs.programProgress
            && lhs.isSelected == rhs.isSelected
            && lhs.isFavorite == rhs.isFavorite
            && lhs.isHiddenChannel == rhs.isHiddenChannel
            && lhs.isFavoritesTab == rhs.isFavoritesTab
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                // Channel Index
                Text("\(channelNumber)")
                    .font(.system(size: 15, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(Color.white.opacity(0.5))
                    .lineLimit(1)
                    .frame(width: 40, alignment: .trailing)

                // Channel Logo Badge
                IPTVChannelBadgeView(channel: channel, size: CGSize(width: 56, height: 56))

                // Name, Subtitle, Mini Progress
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.name)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    if let programTitle,
                       programTitle.localizedCaseInsensitiveCompare(channel.name) != .orderedSame {
                        Text(programTitle)
                            .font(.system(size: 17))
                            .foregroundColor(Color.white.opacity(0.6))
                            .lineLimit(1)
                    }

                    // Purple mini progress bar (no GeometryReader layout pass)
                    if let progress = programProgress {
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.12))
                            Capsule()
                                .fill(Color(red: 0.65, green: 0.35, blue: 0.95))
                                .scaleEffect(x: max(0, min(1, progress)), y: 1, anchor: .leading)
                        }
                        .frame(height: 2.5)
                        .clipShape(Capsule())
                    }
                }

                Spacer()
                if isHiddenChannel {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.45))
                        .accessibilityHidden(true)
                }
                if !channel.backups.isEmpty {
                    Text("+\(channel.backups.count)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white.opacity(0.75))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                if isFavorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Color.yellow)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(height: 80)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(isSelected ? Color(red: 0.65, green: 0.35, blue: 0.95).opacity(0.15) : Color.white.opacity(0.02))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(isSelected ? Color(red: 0.65, green: 0.35, blue: 0.95) : Color.clear, lineWidth: 2)
            )
            .overlay(IPTVFocusOutline(shape: RoundedRectangle(cornerRadius: 14)))
        }
        .buttonStyle(PosterCardButtonStyle(onNativeFocusChange: onFavoriteFocusGained.map { callback in
            { focused in
                if focused { callback() }
            }
        }))
        .contextMenu {
            if channel.streamURL != nil {
                Button(
                    isFavorite
                        ? L10n.string("iptv_remove_favorite", fallback: "Remove favorite")
                        : L10n.string("iptv_add_favorite", fallback: "Add favorite"),
                    systemImage: isFavorite ? "star.slash" : "star"
                ) {
                    onToggleFavorite()
                }
            }
            if isFavoritesTab {
                Button(L10n.string("iptv_move_up", fallback: "Move up"), systemImage: "arrow.up") {
                    onMoveFavorite(-1)
                }
                .disabled(channelNumber == 1)
                Button(L10n.string("iptv_move_down", fallback: "Move down"), systemImage: "arrow.down") {
                    onMoveFavorite(1)
                }
                .disabled(channelNumber >= visibleCount)
            }
            Button(L10n.string("iptv_rename_channel", fallback: "Rename channel"), systemImage: "pencil") {
                onRename()
            }
            if channel.streamURL != nil {
                Button(L10n.string("iptv_add_multiview", fallback: "Add to Multiview"), systemImage: "rectangle.split.2x2") {
                    onAddToMultiview()
                }
            }
            Button(
                isHiddenChannel
                    ? L10n.string("iptv_show_channel", fallback: "Show channel")
                    : L10n.string("iptv_hide_channel", fallback: "Hide channel"),
                systemImage: isHiddenChannel ? "eye" : "eye.slash"
            ) {
                onToggleHidden()
            }
        }
        .onPlayPauseCommand(perform: onPlay)
    }
}

private struct IPTVLivePreviewCard: View {
    let activeChannel: IPTVBaseChannel?
    let activeEPG: IPTVChannelEPGSnapshot?
    let categoryLabel: String?
    let inlinePreviewPlayer: AVPlayer?
    let inlineAetherPreviewController: IPTVInlineAetherPreviewController?
    let inlineAetherPreviewIsReady: Bool
    let isPreviewLoading: Bool
    let previewStartedAt: Date?
    let previewErrorMessage: String?
    let isFullscreenPreviewTransitionActive: Bool
    let loading: Bool
    let sourcesIsEmpty: Bool
    let errorMessage: String?
    let cardSurfaceFill: Color
    let previewBackdropFill: Color
    let focusRequestID: UUID
    let onPlay: (IPTVBaseChannel) -> Void
    let onMarkInlinePreviewReady: (AVPlayer, String) -> Void
    let onOpenCredentials: () -> Void
    let onOpenAddonImport: () -> Void

    @FocusState private var isPreviewButtonFocused: Bool

    var body: some View {
        Group {
            if let active = activeChannel, let epg = activeEPG {
                activeCard(for: active, epg: epg)
            } else {
                emptyCard
            }
        }
        .onChange(of: focusRequestID) { _, _ in
            Task { @MainActor in
                await Task.yield()
                isPreviewButtonFocused = true
            }
        }
    }

    private func activeCard(for active: IPTVBaseChannel, epg: IPTVChannelEPGSnapshot) -> some View {
        let hasCurrentProgramme = epg.programProgress != nil
        return Button {
            onPlay(active)
        } label: {
            ZStack(alignment: .bottomLeading) {
                GeometryReader { geo in
                    ZStack {
                        previewBackdropFill
                        active.brandColor.opacity(0.25)
                        if !isPreviewLoading {
                            VStack(spacing: 10) {
                                IPTVChannelBadgeView(channel: active, size: CGSize(width: 80, height: 60))
                                Text(active.name)
                                    .font(.title2.bold())
                                    .foregroundColor(.white)
                                if let previewErrorMessage, !previewErrorMessage.isEmpty {
                                    HStack(spacing: 6) {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .font(.system(size: 14, weight: .semibold))
                                        Text(previewErrorMessage)
                                            .font(.system(size: 16, weight: .medium))
                                    }
                                    .foregroundColor(Color.white.opacity(0.82))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule()
                                            .fill(Color.black.opacity(0.5))
                                            .overlay(
                                                Capsule()
                                                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                                            )
                                    )
                                }
                            }
                        }

                        if !isFullscreenPreviewTransitionActive, let player = inlinePreviewPlayer {
                            IPTVVideoSurface(player: player) {
                                onMarkInlinePreviewReady(player, active.id)
                            }
                            .frame(width: geo.size.width, height: geo.size.height)
                            .id(ObjectIdentifier(player))
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                        } else if !isFullscreenPreviewTransitionActive,
                                  let aetherController = inlineAetherPreviewController,
                                  aetherController.activeChannelID == active.id {
                            IPTVAetherVideoSurface(controller: aetherController)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .id(ObjectIdentifier(aetherController))
                                .opacity(inlineAetherPreviewIsReady ? 1 : 0)
                                .accessibilityHidden(true)
                                .allowsHitTesting(false)
                        }

                        LinearGradient(
                            colors: [.clear, Color.black.opacity(0.3), Color.black.opacity(0.92)],
                            startPoint: .top,
                            endPoint: .bottom
                        )

                        if isPreviewLoading {
                            VStack(spacing: 14) {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                    .scaleEffect(1.35)

                                Text(L10n.string("player_status_starting_stream", fallback: "Starting stream"))
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundColor(Color.white.opacity(0.85))
                                    .shadow(color: .black.opacity(0.6), radius: 8, y: 2)

                                if let startTime = previewStartedAt {
                                    TimelineView(.periodic(from: .now, by: 0.05)) { timeline in
                                        let elapsed = max(0, timeline.date.timeIntervalSince(startTime))
                                        HStack(spacing: 6) {
                                            Image(systemName: "timer")
                                                .font(.system(size: 14, weight: .semibold))
                                            Text(PlayerLoadingOverlay.formattedElapsedTime(elapsed))
                                                .font(.system(size: 16, weight: .semibold, design: .monospaced))
                                        }
                                        .foregroundColor(Color.white.opacity(0.75))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 5)
                                        .background(
                                            Capsule()
                                                .fill(Color.black.opacity(0.45))
                                                .overlay(
                                                    Capsule()
                                                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                                                )
                                        )
                                        .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                                    }
                                }
                            }
                            .padding(.bottom, 18)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                        }
                    }
                }

                VStack {
                    HStack {
                        IPTVChannelBadgeView(channel: active, size: CGSize(width: 72, height: 48))
                        Spacer()
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color(red: 0.75, green: 0.35, blue: 0.95))
                                .frame(width: 8, height: 8)
                            Text(L10n.string("iptv_live_badge", fallback: "Live"))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            Capsule()
                                .fill(Color.black.opacity(0.6))
                        )
                    }
                    .padding(20)
                    Spacer()
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text(hasCurrentProgramme ? epg.programTitle : active.name)
                        .font(.system(size: 32, weight: .bold))
                        .foregroundColor(.white)

                    let resolvedCategory = categoryLabel ?? active.category
                    Text(hasCurrentProgramme ? "\(resolvedCategory) • \(epg.programTime)" : resolvedCategory)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.75))
                }
                .padding(.leading, 28)
                .padding(.trailing, active.streamURL == nil ? 28 : 230)
                .padding(.bottom, 24)
            }
            .overlay(alignment: .bottomTrailing) {
                if active.streamURL != nil {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 19, weight: .semibold))
                        Text(L10n.string("iptv_fullscreen", fallback: "Fullscreen"))
                            .font(.system(size: 19, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .frame(height: 54)
                    .padding(.horizontal, 20)
                    .background(Capsule().fill(Color.white.opacity(0.18)))
                    .padding(.trailing, 28)
                    .padding(.bottom, 24)
                }
            }
            .frame(minHeight: 310, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )
            .overlay(IPTVFocusOutline(shape: RoundedRectangle(cornerRadius: 20)))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isPreviewButtonFocused)
        .disabled(active.streamURL == nil)
    }

    private var emptyCard: some View {
        ZStack {
            cardSurfaceFill
            VStack(spacing: 16) {
                if loading {
                    ProgressView()
                    Text(L10n.string("iptv_loading_channels", fallback: "Loading channels…"))
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.72))
                } else {
                    Image(systemName: "tv")
                        .font(.system(size: 44, weight: .semibold))
                        .foregroundColor(.white.opacity(0.55))

                    Text(sourcesIsEmpty
                        ? L10n.string("iptv_no_source_configured", fallback: "No IPTV source configured")
                        : L10n.string("iptv_no_channels_available", fallback: "No channels available"))
                        .font(.system(size: 26, weight: .bold))
                        .foregroundColor(.white)

                    Text(errorMessage ?? (sourcesIsEmpty
                        ? L10n.string("iptv_no_source_subtitle_with_addons", fallback: "Add an M3U playlist, Xtream Codes, Stalker portal, or import channels from an installed add-on to watch live TV.")
                        : L10n.string("iptv_no_channels_subtitle", fallback: "Check or change the IPTV source in settings.")))
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(.white.opacity(0.68))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 580)

                    HStack(spacing: 16) {
                        Button(action: onOpenCredentials) {
                            Text(sourcesIsEmpty
                                ? L10n.string("iptv_add_iptv_source", fallback: "Add IPTV source")
                                : L10n.string("iptv_manage_sources", fallback: "Manage sources"))
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 24)
                                .frame(height: 54)
                                .background(Capsule().fill(Color.white.opacity(0.16)))
                                .overlay(IPTVFocusOutline(shape: Capsule()))
                        }
                        .buttonStyle(PosterCardButtonStyle())
                        .focused($isPreviewButtonFocused)

                        if sourcesIsEmpty {
                            Button(action: onOpenAddonImport) {
                                HStack(spacing: 8) {
                                    Image(systemName: "puzzlepiece.extension")
                                        .font(.system(size: 18, weight: .semibold))
                                    Text(L10n.string("iptv_addon_add_short", fallback: "Add from add-on"))
                                        .font(.system(size: 19, weight: .semibold))
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 24)
                                .frame(height: 54)
                                .background(Capsule().fill(Color.white.opacity(0.16)))
                                .overlay(IPTVFocusOutline(shape: Capsule()))
                            }
                            .buttonStyle(PosterCardButtonStyle())
                        }
                    }
                }
            }
            .padding(32)
        }
        .frame(maxWidth: .infinity, minHeight: 310, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct IPTVScheduleEPGCard: View, Equatable {
    let activeChannelName: String?
    let activeEPG: IPTVChannelEPGSnapshot?
    let cardSurfaceFill: Color

    var body: some View {
        let hasCurrentProgramme = activeEPG?.programProgress != nil
        let upcomingPrograms: [(title: String, time: String)] = activeEPG.map { epg in
            [
                (title: epg.nextShow1Title, time: epg.nextShow1Time),
                (title: epg.nextShow2Title, time: epg.nextShow2Time)
            ].filter { $0.time != "--:--" && !$0.title.isEmpty }
        } ?? []

        return VStack(alignment: .leading, spacing: 10) {
            Text(activeChannelName.map { L10n.format("iptv_now_and_next_for_channel", fallback: "%@ – Now & Next", $0) }
                ?? L10n.string("iptv_now_and_next", fallback: "Now & Next"))
                .font(.system(size: 23, weight: .bold))
                .foregroundColor(.white)

            if let epg = activeEPG, hasCurrentProgramme {
                guideProgramRow(
                    title: epg.programTitle,
                    time: epg.programTime,
                    isCurrent: true,
                    progress: epg.programProgress
                )
            }

            if upcomingPrograms.isEmpty {
                if !hasCurrentProgramme {
                    Text(L10n.string("iptv_no_program_info", fallback: "No program information"))
                        .font(.system(size: 16))
                        .foregroundColor(Color.white.opacity(0.65))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.045)))
                }
            } else {
                ForEach(Array(upcomingPrograms.prefix(2).enumerated()), id: \.offset) { _, programme in
                    guideProgramRow(title: programme.title, time: programme.time, isCurrent: false)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(cardSurfaceFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    @ViewBuilder
    private func guideProgramRow(title: String, time: String, isCurrent: Bool, progress: CGFloat? = nil) -> some View {
        HStack(spacing: 12) {
            if isCurrent {
                Image(systemName: "play.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(Color(red: 0.75, green: 0.48, blue: 1.0))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 20, weight: isCurrent ? .semibold : .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(time)
                    .font(.system(size: 16))
                    .foregroundColor(Color.white.opacity(0.62))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isCurrent {
                if let progress {
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.12))
                        Capsule()
                            .fill(Color(red: 0.65, green: 0.35, blue: 0.95))
                            .scaleEffect(x: max(0, min(1, progress)), y: 1, anchor: .leading)
                    }
                    .frame(width: 120, height: 4)
                    .clipShape(Capsule())
                }

                Text(L10n.string("iptv_live_badge", fallback: "Live"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Color(red: 0.88, green: 0.72, blue: 1.0))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color(red: 0.45, green: 0.20, blue: 0.65).opacity(0.45)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(isCurrent ? Color(red: 0.45, green: 0.20, blue: 0.65).opacity(0.16) : Color.white.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(isCurrent ? Color(red: 0.65, green: 0.35, blue: 0.95).opacity(0.42) : Color.white.opacity(0.05), lineWidth: 1)
        )
    }
}

private struct IPTVTimeGuideView: View {
    private enum GuideFocusTarget: Hashable {
        case programme(channelID: String, start: Date)
        case control(GuideControl)
    }

    private enum GuideControl: Hashable {
        case earlier
        case now
        case later
        case retrySummary
        case retryEmpty
        case detailsCatchup
        case detailsRecord
        case detailsClose
    }

    private struct GuideProgrammeSpan: Identifiable {
        let programme: IPTVProgramme
        let leadingGap: CGFloat
        let tileWidth: CGFloat
        let trailingGap: CGFloat
        let isFocusable: Bool
        var id: Date { programme.start }
    }

    private struct IPTVGuideDisplayRow: Identifiable {
        let channel: IPTVBaseChannel
        let programmes: [IPTVProgramme]
        var id: String { channel.id }
    }

    private static let initialRowBatch = 80
    private static let rowBatchStep = 100
    private static let rowPrefetchThreshold = 25

    let visibleChannels: [IPTVIndexedChannel]
    let baseChannelsByID: [String: IPTVBaseChannel]
    let hasGuideIDs: Bool
    let selectedCategory: String
    let hiddenGroupIDs: Set<String>
    let guideByChannel: [String: [IPTVProgramme]]
    let guideRevision: Int
    let guideNow: Date
    let guidePageStart: Date
    let guidePageEnd: Date
    let guidePageDuration: TimeInterval
    let canBrowseGuideEarlier: Bool
    let canBrowseGuideLater: Bool
    let isLoadingGuide: Bool
    let guideFailures: Int
    let guideUnavailable: Bool
    let selectedGuideURLsIsEmpty: Bool
    @Binding var selectedGuideProgramme: IPTVProgramme?
    @Binding var selectedGuideChannelID: String?
    let guideTimeFormatter: DateFormatter
    let guideDateFormatter: DateFormatter
    let cardSurfaceFill: Color
    let isActive: Bool
    let focusNowRequestID: UUID
    let onMoveGuidePage: (TimeInterval) -> Void
    let onResetGuideNow: () -> Void
    let onRetryGuide: () -> Void
    let onTuneChannel: (IPTVBaseChannel) -> Void
    let onPlayCatchup: (IPTVBaseChannel, IPTVProgramme) -> Void
    let onRecord: (IPTVBaseChannel, IPTVProgramme, _ toNAS: Bool) -> Void
    let onExitToSidebar: () -> Void

    @FocusState private var guideFocusTarget: GuideFocusTarget?
    @State private var guideTimelineWidth: CGFloat = 1
    @State private var cachedRows: [IPTVGuideDisplayRow] = []
    @State private var renderedRowLimit = initialRowBatch
    /// Not the manager itself: it changes with every second of a download.
    @State private var recordingIDs = DownloadManager.shared.recordingIDs

    private let guideChannelColumnWidth: CGFloat = 232
    private let guideProgrammeGap: CGFloat = 3
    private let guideProgrammeMinimumFocusWidth: CGFloat = 24

    private var rowsDependencyKey: String {
        "\(visibleChannels.count)|\(visibleChannels.first?.id ?? "")|\(visibleChannels.last?.id ?? "")|\(selectedCategory)|\(guideRevision)|\(guidePageStart.timeIntervalSince1970)|\(guidePageEnd.timeIntervalSince1970)"
    }

    var body: some View {
        let pageStart = guidePageStart
        let pageEnd = guidePageEnd
        let renderedRows = cachedRows.prefix(min(cachedRows.count, renderedRowLimit))

        return GeometryReader { geometry in
            let panelContentWidth = geometry.size.width.isFinite ? max(1, geometry.size.width - 24) : 1
            let rowContentWidth = max(1, panelContentWidth - 20)
            let channelColumnWidth = min(guideChannelColumnWidth, max(1, rowContentWidth - 1))
            let timelineWidth = max(1, rowContentWidth - channelColumnWidth)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.string("iptv_nav_guide", fallback: "TV guide"))
                            .font(.system(size: 30, weight: .bold))
                            .foregroundColor(.white)
                        Text("\(guideDateRange(start: pageStart, end: pageEnd))  •  \(formatTimeRange(start: pageStart, end: pageEnd))  •  \(L10n.format("iptv_channels_count", fallback: "%d channels", cachedRows.count))")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(.white.opacity(0.62))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }

                    Spacer(minLength: 12)
                    guidePageButton(L10n.string("iptv_guide_earlier", fallback: "Earlier"), icon: "chevron.left", enabled: canBrowseGuideEarlier, focusTarget: .control(.earlier)) {
                        onMoveGuidePage(-guidePageDuration)
                    }
                    guidePageButton(L10n.string("iptv_guide_now", fallback: "Now"), icon: "dot.circle", enabled: true, focusTarget: .control(.now)) {
                        onResetGuideNow()
                    }
                    guidePageButton(L10n.string("iptv_guide_later", fallback: "Later"), icon: "chevron.right", enabled: canBrowseGuideLater, focusTarget: .control(.later)) {
                        onMoveGuidePage(guidePageDuration)
                    }
                }

                if isLoadingGuide {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(L10n.string("iptv_guide_loading", fallback: "Loading program guide…"))
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(.white.opacity(0.72))
                    }
                } else if guideFailures > 0 {
                    HStack(spacing: 14) {
                        Text(L10n.string("iptv_guide_partial_error", fallback: "Some program guide feeds could not be loaded."))
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(.white.opacity(0.72))
                        guidePageButton(L10n.string("action_retry", fallback: "Retry"), icon: "arrow.clockwise", enabled: !selectedGuideURLsIsEmpty, focusTarget: .control(.retrySummary)) {
                            onRetryGuide()
                            guideFocusTarget = .control(.now)
                        }
                    }
                }

                if selectedGuideProgramme != nil {
                    selectedGuideProgrammeCard(timelineWidth: timelineWidth)
                }

                if selectedGuideURLsIsEmpty {
                    guideEmptyState(L10n.string("iptv_guide_not_configured", fallback: "No TV guide is configured for this source."), icon: "calendar.badge.exclamationmark")
                } else if !hasGuideIDs {
                    guideEmptyState(L10n.string("iptv_guide_no_epg_ids", fallback: "This source has no channels with an EPG ID."), icon: "tv.slash")
                } else {
                    VStack(spacing: 6) {
                        guideTimeAxis(start: pageStart, width: timelineWidth, channelColumnWidth: channelColumnWidth)

                        if cachedRows.isEmpty {
                            if isLoadingGuide {
                                guideEmptyState(L10n.string("iptv_guide_waiting", fallback: "Waiting for program data…"), icon: "clock")
                            } else if guideUnavailable {
                                HStack(spacing: 14) {
                                    guideEmptyState(L10n.string("iptv_guide_unavailable", fallback: "Program guide unavailable."), icon: "wifi.slash")
                                    guidePageButton(L10n.string("action_retry", fallback: "Retry"), icon: "arrow.clockwise", enabled: true, focusTarget: .control(.retryEmpty)) {
                                        onRetryGuide()
                                        guideFocusTarget = .control(.now)
                                    }
                                }
                            } else {
                                guideEmptyState(L10n.string("iptv_guide_empty_window", fallback: "No program information in this time range."), icon: "calendar")
                            }
                        } else {
                            ScrollView(.vertical, showsIndicators: false) {
                                LazyVStack(spacing: 6) {
                                    ForEach(Array(renderedRows.enumerated()), id: \.element.id) { index, row in
                                        guideChannelRow(
                                            row,
                                            start: pageStart,
                                            end: pageEnd,
                                            timelineWidth: timelineWidth,
                                            channelColumnWidth: channelColumnWidth
                                        )
                                        .onAppear {
                                            if index >= renderedRowLimit - Self.rowPrefetchThreshold,
                                               renderedRowLimit < cachedRows.count {
                                                renderedRowLimit = min(cachedRows.count, renderedRowLimit + Self.rowBatchStep)
                                            }
                                        }
                                    }
                                }
                                .padding(.bottom, 8)
                            }
                            .scrollClipDisabled(false)
                            .clipped()
                        }
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 18)
                            .fill(cardSurfaceFill)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                            .allowsHitTesting(false)
                    )
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .focusSection()
            .onExitCommand { handleGuideBackCommand(timelineWidth: guideTimelineWidth) }
            .onChange(of: timelineWidth, initial: true) { _, width in
                guard width.isFinite, width > 0 else { return }
                guideTimelineWidth = width
            }
            .onChange(of: rowsDependencyKey, initial: true) { _, _ in
                rebuildGuideRows()
            }
            .onReceive(NotificationCenter.default.publisher(for: DownloadManager.changed)) { _ in
                recordingIDs = DownloadManager.shared.recordingIDs
            }
            .onChange(of: focusNowRequestID, initial: true) { _, _ in
                Task { @MainActor in
                    await Task.yield()
                    await Task.yield()
                    guard isActive else { return }
                    guideFocusTarget = .control(.now)
                }
            }
            .onChange(of: guideFocusTarget) { oldTarget, newTarget in
                guard case let .programme(channelID, start) = oldTarget,
                      newTarget == nil else { return }
                Task { @MainActor in
                    await Task.yield()
                    guard isActive, guideFocusTarget == nil,
                          !guideProgrammeFocusIsAvailable(channelID: channelID, start: start, timelineWidth: timelineWidth) else { return }
                    guideFocusTarget = .control(.now)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rebuildGuideRows() {
        let start = guidePageStart
        let end = guidePageEnd
        var rows: [IPTVGuideDisplayRow] = []
        for indexed in visibleChannels {
            let channel = indexed.channel
            guard let programmes = channel.guideLookupKeys().lazy.compactMap({ guideByChannel[$0] }).first(where: { !$0.isEmpty }) else { continue }
            let visibleProgrammes = programmes.filter { $0.start < end && $0.end > start }
            guard !visibleProgrammes.isEmpty else { continue }
            rows.append(IPTVGuideDisplayRow(channel: channel, programmes: visibleProgrammes))
        }
        cachedRows = rows
        renderedRowLimit = Self.initialRowBatch
    }

    private func guideProgrammeSpans(
        programmes: [IPTVProgramme],
        start: Date,
        end: Date,
        timelineWidth: CGFloat
    ) -> [GuideProgrammeSpan] {
        let duration = end.timeIntervalSince(start)
        guard duration.isFinite, duration > 0, timelineWidth.isFinite, timelineWidth > 0 else { return [] }

        let sortedProgrammes = programmes.sorted {
            $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start
        }
        var candidates: [(programme: IPTVProgramme, xStart: CGFloat, xEnd: CGFloat)] = []

        for (index, programme) in sortedProgrammes.enumerated() {
            let clippedStart = max(programme.start, start)
            let nextStart = index + 1 < sortedProgrammes.count ? sortedProgrammes[index + 1].start : end
            let clippedEnd = min(min(programme.end, end), nextStart)
            guard clippedEnd > clippedStart else { continue }

            let rawStart = CGFloat(clippedStart.timeIntervalSince(start) / duration) * timelineWidth
            let rawEnd = CGFloat(clippedEnd.timeIntervalSince(start) / duration) * timelineWidth
            guard rawStart.isFinite, rawEnd.isFinite else { continue }
            let xStart = min(max(0, rawStart), timelineWidth)
            let xEnd = min(max(xStart, rawEnd), timelineWidth)
            guard xEnd > xStart else { continue }
            candidates.append((programme, xStart, xEnd))
        }

        var previousEnd: CGFloat = 0
        return candidates.enumerated().map { index, candidate in
            let rawWidth = candidate.xEnd - candidate.xStart
            let trailingGap = index + 1 < candidates.count
                ? min(guideProgrammeGap, rawWidth / 2)
                : 0
            let span = GuideProgrammeSpan(
                programme: candidate.programme,
                leadingGap: max(0, candidate.xStart - previousEnd),
                tileWidth: max(0, rawWidth - trailingGap),
                trailingGap: trailingGap,
                isFocusable: rawWidth - trailingGap >= guideProgrammeMinimumFocusWidth
            )
            previousEnd = candidate.xEnd
            return span
        }
    }

    private func guidePageButton(
        _ title: String,
        icon: String,
        enabled: Bool,
        focusTarget: GuideFocusTarget,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard enabled else { return }
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(title)
                    .font(.system(size: 18, weight: .semibold))
            }
            .foregroundColor(.white.opacity(enabled ? 0.92 : 0.35))
            .padding(.horizontal, 16)
            .frame(height: 48)
            .background(Capsule().fill(Color.white.opacity(enabled ? 0.1 : 0.045)))
            .overlay(IPTVFocusOutline(shape: Capsule()))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($guideFocusTarget, equals: focusTarget)
        .accessibilityHint(enabled ? "" : L10n.string("iptv_not_available", fallback: "Not available"))
    }

    private func guideNowOffset(start: Date, width: CGFloat) -> CGFloat? {
        guard width > 0 else { return nil }
        let elapsed = guideNow.timeIntervalSince(start)
        guard elapsed >= 0, elapsed <= guidePageDuration else { return nil }
        return CGFloat(elapsed / guidePageDuration) * width
    }

    private func guideTimeAxis(start: Date, width: CGFloat, channelColumnWidth: CGFloat) -> some View {
        let nowOffset = guideNowOffset(start: start, width: width)
        return HStack(alignment: .top, spacing: 0) {
            Text(L10n.string("iptv_channel_column", fallback: "Channel"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(.white.opacity(0.74))
                .padding(.top, 2)
                .padding(.trailing, 10)
                .frame(width: channelColumnWidth, height: 48, alignment: .topLeading)

            HStack(spacing: 0) {
                ForEach(0..<4, id: \.self) { tick in
                    Text(guideClockLabel(start.addingTimeInterval(Double(tick) * 60 * 60)))
                        .font(.system(size: 17, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(.white.opacity(0.6))
                        .frame(width: width / 4, alignment: .leading)
                }
            }
            .padding(.top, 2)
            .frame(width: width, height: 48, alignment: .topLeading)
            .overlay(alignment: .topTrailing) {
                Text(guideClockLabel(start.addingTimeInterval(guidePageDuration)))
                    .font(.system(size: 17, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(0.6))
                    .padding(.top, 2)
            }
            .overlay(alignment: .bottomLeading) {
                if let nowOffset {
                    Text(L10n.string("iptv_guide_now", fallback: "NOW").uppercased())
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color(red: 0.96, green: 0.24, blue: 0.28)))
                        .padding(.bottom, 4)
                        .offset(x: max(0, min(width - 42, nowOffset - 20)))
                        .allowsHitTesting(false)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
        .overlay(alignment: .bottom) { Color.white.opacity(0.12).frame(height: 1) }
    }

    private func guideChannelRow(
        _ row: IPTVGuideDisplayRow,
        start: Date,
        end: Date,
        timelineWidth: CGFloat,
        channelColumnWidth: CGFloat
    ) -> some View {
        let spans = guideProgrammeSpans(programmes: row.programmes, start: start, end: end, timelineWidth: timelineWidth)
        let nowOffset = guideNowOffset(start: start, width: timelineWidth)
        return HStack(spacing: 0) {
            HStack(spacing: 10) {
                IPTVChannelBadgeView(channel: row.channel, size: CGSize(width: 48, height: 42))
                Text(row.channel.name)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if row.channel.catchupInfo != nil {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color(red: 0.72, green: 0.48, blue: 1.0))
                        .accessibilityHidden(true)
                }
            }
            .padding(.trailing, 10)
            .frame(width: channelColumnWidth, height: 74, alignment: .leading)

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.white.opacity(0.035))
                HStack(spacing: 0) {
                    ForEach(spans) { span in
                        if span.leadingGap > 0 {
                            Color.clear.frame(width: span.leadingGap, height: 74)
                        }
                        if span.isFocusable {
                            guideProgrammeTile(span.programme, row: row, width: span.tileWidth)
                        } else {
                            guideProgrammeVisualSpan(span)
                        }
                        if span.trailingGap > 0 {
                            Color.clear.frame(width: span.trailingGap, height: 74)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

                if let nowOffset {
                    Rectangle()
                        .fill(Color(red: 0.96, green: 0.24, blue: 0.28).opacity(0.92))
                        .frame(width: 2, height: 74)
                        .offset(x: nowOffset)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: timelineWidth, height: 74)
            .clipped()
        }
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.035)))
    }

    private func guideProgrammeTile(
        _ programme: IPTVProgramme,
        row: IPTVGuideDisplayRow,
        width: CGFloat
    ) -> some View {
        let isCurrent = programme.start <= guideNow && guideNow < programme.end
        let isCatchupEligible = IPTVCatchupURLBuilder.isProgrammeEligible(programme, catchup: row.channel.catchupInfo, now: guideNow)
        let shape = RoundedRectangle(cornerRadius: 9)

        return Button {
            selectedGuideProgramme = programme
            selectedGuideChannelID = row.channel.id
            if isCurrent, row.channel.streamURL != nil {
                onTuneChannel(row.channel)
            } else if isCatchupEligible, row.channel.streamURL != nil {
                onPlayCatchup(row.channel, programme)
            } else if row.channel.streamURL != nil {
                // Its card opens above the guide.
                Task { @MainActor in
                    await Task.yield()
                    guideFocusTarget = .control(.detailsRecord)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if isRecording(programme, on: row.channel) {
                        Circle().fill(Color(red: 0.96, green: 0.24, blue: 0.28)).frame(width: 12, height: 12)
                            .accessibilityLabel(L10n.string("recording_mark", fallback: "Recording"))
                    }
                    Text(programme.title)
                        .font(.system(size: width < 100 ? 16 : 20, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if isCatchupEligible && width >= 120 {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(Color(red: 0.78, green: 0.56, blue: 1.0))
                    }
                }
                if width >= 100 {
                    Text(formatTimeRange(start: programme.start, end: programme.end))
                        .font(.system(size: 15, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(.white.opacity(0.7))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .frame(width: width, height: 68, alignment: .leading)
            .background(shape.fill(isCurrent ? Color(red: 0.35, green: 0.18, blue: 0.58) : Color.white.opacity(isCatchupEligible ? 0.14 : 0.10)))
            .overlay(shape.stroke(isCurrent ? Color(red: 0.72, green: 0.48, blue: 1) : Color.white.opacity(isCatchupEligible ? 0.18 : 0.08), lineWidth: 1))
            .overlay(IPTVFocusOutline(shape: shape))
        }
        .frame(width: width, height: 74)
        .buttonStyle(PosterCardButtonStyle())
        .contentShape(.contextMenuPreview, shape)
        .contextMenu { recordingChoices(programme, on: row.channel) }
        .focused($guideFocusTarget, equals: .programme(channelID: row.channel.id, start: programme.start))
        .accessibilityLabel("\(programme.title), \(formatTimeRange(start: programme.start, end: programme.end))")
    }

    private func isRecording(_ programme: IPTVProgramme, on channel: IPTVBaseChannel) -> Bool {
        !recordingIDs.isEmpty && recordingIDs.contains(Recording.metaID(channelID: channel.id, start: programme.start))
    }

    @ViewBuilder
    private func recordingChoices(_ programme: IPTVProgramme, on channel: IPTVBaseChannel) -> some View {
        if isRecording(programme, on: channel) {
            Button(role: .destructive) { stopRecording(programme, on: channel) } label: {
                Label(stopTitle(programme), systemImage: "stop.circle")
            }
        } else if channel.streamURL != nil {
            Button { onRecord(channel, programme, false) } label: {
                Label(L10n.string("recording_record", fallback: "Record"), systemImage: "record.circle")
            }
            if let nas = DownloadManager.shared.nas {
                Button { onRecord(channel, programme, true) } label: {
                    Label(L10n.format("recording_record_to", fallback: "Record to %@", nas.title), systemImage: "externaldrive.badge.plus")
                }
            }
        }
    }

    private func stopTitle(_ programme: IPTVProgramme) -> String {
        programme.start > Date()
            ? L10n.string("recording_cancel", fallback: "Don't Record")
            : L10n.string("recording_stop", fallback: "Stop Recording")
    }

    /// What was recorded so far stays. A programme that has not begun leaves the list.
    private func stopRecording(_ programme: IPTVProgramme, on channel: IPTVBaseChannel) {
        guard let item = DownloadManager.shared.recording(Recording.metaID(channelID: channel.id, start: programme.start)) else { return }
        if item.isLiveRecording { DownloadManager.shared.endRecording(item.id) } else { DownloadManager.shared.remove(item.id) }
    }

    private func guideProgrammeVisualSpan(_ span: GuideProgrammeSpan) -> some View {
        let isCurrent = span.programme.start <= guideNow && guideNow < span.programme.end
        let shape = RoundedRectangle(cornerRadius: 9)
        return shape
            .fill(isCurrent ? Color(red: 0.35, green: 0.18, blue: 0.58) : Color.white.opacity(0.12))
            .overlay(shape.stroke(isCurrent ? Color(red: 0.72, green: 0.48, blue: 1) : Color.white.opacity(0.08), lineWidth: 1))
            .frame(width: span.tileWidth, height: 68)
            .frame(width: span.tileWidth, height: 74)
            .accessibilityHidden(true)
    }

    private func guideProgrammeFocusIsAvailable(channelID: String, start: Date, timelineWidth: CGFloat) -> Bool {
        let pageStart = guidePageStart
        let pageEnd = guidePageEnd
        guard let channel = baseChannelsByID[channelID],
              selectedCategory == IPTVLiveView.allCategoriesID || channel.group == selectedCategory,
              !hiddenGroupIDs.contains(channel.group),
              let programmes = channel.guideLookupKeys().lazy.compactMap({ guideByChannel[$0] }).first(where: { !$0.isEmpty }) else { return false }
        let visibleProgrammes = programmes.filter { $0.start < pageEnd && $0.end > pageStart }
        return guideProgrammeSpans(programmes: visibleProgrammes, start: pageStart, end: pageEnd, timelineWidth: timelineWidth)
            .contains { $0.programme.start == start && $0.isFocusable }
    }

    private func selectedGuideProgrammeCard(timelineWidth: CGFloat) -> some View {
        let selectedChannel = selectedGuideChannelID.flatMap { baseChannelsByID[$0] }
        let channelName = selectedChannel?.name ?? ""
        let canCatchup: Bool = {
            guard let programme = selectedGuideProgramme, let selectedChannel else { return false }
            return IPTVCatchupURLBuilder.isProgrammeEligible(programme, catchup: selectedChannel.catchupInfo, now: guideNow)
        }()
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(selectedGuideProgramme?.title ?? "")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if let programme = selectedGuideProgramme {
                    Text("\(channelName)  •  \(formatTimeRange(start: programme.start, end: programme.end))")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(.white.opacity(0.66))
                }
            }
            Spacer()
            if canCatchup, let selectedChannel, let programme = selectedGuideProgramme {
                guidePageButton(
                    L10n.string("iptv_watch_catchup", fallback: "Watch Catch-Up"),
                    icon: "clock.arrow.circlepath",
                    enabled: true,
                    focusTarget: .control(.detailsCatchup)
                ) {
                    onPlayCatchup(selectedChannel, programme)
                }
            }
            if let selectedChannel, selectedChannel.streamURL != nil, let programme = selectedGuideProgramme {
                let isRecording = isRecording(programme, on: selectedChannel)
                guidePageButton(
                    isRecording
                        ? stopTitle(programme)
                        : L10n.string("recording_record", fallback: "Record"),
                    icon: isRecording ? "stop.circle" : "record.circle",
                    enabled: true,
                    focusTarget: .control(.detailsRecord)
                ) {
                    if isRecording { stopRecording(programme, on: selectedChannel) } else { onRecord(selectedChannel, programme, false) }
                }
            }
            guidePageButton(L10n.string("action_close", fallback: "Close"), icon: "xmark", enabled: true, focusTarget: .control(.detailsClose)) {
                let channelID = selectedGuideChannelID
                let programmeStart = selectedGuideProgramme?.start
                selectedGuideProgramme = nil
                selectedGuideChannelID = nil
                restoreGuideFocusAfterDetailsClose(channelID: channelID, programmeStart: programmeStart, timelineWidth: timelineWidth)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 68)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.07)))
    }

    private func restoreGuideFocusAfterDetailsClose(channelID: String?, programmeStart: Date?, timelineWidth: CGFloat) {
        Task { @MainActor in
            await Task.yield()
            guard isActive else { return }
            if let channelID, let programmeStart,
               guideProgrammeFocusIsAvailable(channelID: channelID, start: programmeStart, timelineWidth: timelineWidth) {
                guideFocusTarget = .programme(channelID: channelID, start: programmeStart)
            } else {
                guideFocusTarget = .control(.now)
            }
        }
    }

    private func handleGuideBackCommand(timelineWidth: CGFloat) {
        if selectedGuideProgramme != nil {
            let channelID = selectedGuideChannelID
            let programmeStart = selectedGuideProgramme?.start
            selectedGuideProgramme = nil
            selectedGuideChannelID = nil
            restoreGuideFocusAfterDetailsClose(channelID: channelID, programmeStart: programmeStart, timelineWidth: timelineWidth)
            return
        }
        onExitToSidebar()
    }

    private func guideEmptyState(_ message: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .medium))
            Text(message)
                .font(.system(size: 20, weight: .medium))
                .lineLimit(2)
        }
        .foregroundColor(.white.opacity(0.62))
        .frame(maxWidth: .infinity, minHeight: 86, alignment: .leading)
        .padding(.horizontal, 18)
    }

    private func guideClockLabel(_ date: Date) -> String {
        guideTimeFormatter.string(from: date)
    }

    private func formatTimeRange(start: Date, end: Date) -> String {
        "\(guideTimeFormatter.string(from: start)) – \(guideTimeFormatter.string(from: end))"
    }

    private func guideDateRange(start: Date, end: Date) -> String {
        let startDate = guideDateFormatter.string(from: start)
        let endDate = guideDateFormatter.string(from: end.addingTimeInterval(-1))
        return startDate == endDate ? startDate : "\(startDate) – \(endDate)"
    }
}

// MARK: - Cached Channel Logo Badge

struct IPTVChannelBadgeView: View {
    let channel: IPTVBaseChannel
    let size: CGSize

    var body: some View {
        ZStack {
            if let url = channel.logoURL {
                IPTVChannelLogoImage(url: url, maxPixelSize: max(size.width, size.height) * 2) {
                    brandBadgeFallback
                }
            } else {
                brandBadgeFallback
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var brandBadgeFallback: some View {
        ZStack {
            channel.brandColor
            Text(channel.logoText)
                .font(.system(size: min(size.width, size.height) * 0.35, weight: .bold))
                .foregroundColor(.white)
        }
        .frame(width: size.width, height: size.height)
    }
}

struct IPTVChannelLogoImage<Placeholder: View>: View {
    let url: URL
    let maxPixelSize: CGFloat
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var image: UIImage?

    init(url: URL, maxPixelSize: CGFloat, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.maxPixelSize = maxPixelSize
        self.placeholder = placeholder
        _image = State(initialValue: IPTVLogoImageCache.shared.cachedImage(for: url))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            if let cached = IPTVLogoImageCache.shared.cachedImage(for: url) {
                if image !== cached { image = cached }
                return
            }
            let loaded = await IPTVLogoImageCache.shared.loadImage(for: url, maxPixelSize: maxPixelSize)
            guard !Task.isCancelled else { return }
            if let loaded {
                image = loaded
            }
        }
    }
}

/// Small logos, downsampled and kept in memory: IPTV channels, and plugins in Settings.
final class IPTVLogoImageCache: @unchecked Sendable {
    static let shared = IPTVLogoImageCache()

    private let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 250
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    private static let logoSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 4
        config.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 32 * 1024 * 1024)
        return URLSession(configuration: config)
    }()
    private let session: URLSession

    private let lock = NSLock()
    private var inFlight: [NSURL: Task<UIImage?, Never>] = [:]
    private var failedAt: [NSURL: Date] = [:]
    private static let failureTTL: TimeInterval = 5 * 60
    private static let maxFailureEntries = 500
    private static let maxLogoBytes = 2 * 1024 * 1024

    init(session: URLSession? = nil) {
        self.session = session ?? Self.logoSession
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.cache.removeAllObjects()
        }
    }

    func cachedImage(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func loadImage(for url: URL, maxPixelSize: CGFloat) async -> UIImage? {
        let key = url as NSURL
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let now = Date()
        let task: Task<UIImage?, Never>? = lock.withLock {
            if let failed = failedAt[key], now.timeIntervalSince(failed) < Self.failureTTL {
                return nil
            }
            if let existing = inFlight[key] {
                return existing
            }
            let created = Task.detached(priority: .utility) { [weak self] () -> UIImage? in
                guard let self else { return nil }
                defer {
                    self.lock.withLock { self.inFlight[key] = nil }
                }
                var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 8)
                request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
                guard let (data, response) = try? await self.session.data(for: request),
                      let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      !data.isEmpty,
                      data.count <= Self.maxLogoBytes,
                      let decoded = Self.downsampledImage(from: data, maxPixelSize: maxPixelSize) else {
                    self.recordFailure(for: key)
                    return nil
                }
                let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
                self.cache.setObject(decoded, forKey: key, cost: max(1, cost))
                return decoded
            }
            inFlight[key] = created
            return created
        }
        guard let task else { return nil }
        return await task.value
    }

    private func recordFailure(for key: NSURL) {
        lock.withLock {
            if failedAt.count >= Self.maxFailureEntries {
                failedAt.removeAll(keepingCapacity: true)
            }
            failedAt[key] = Date()
        }
    }

    private static func downsampledImage(from data: Data, maxPixelSize: CGFloat) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        let clampedPixels = max(32, min(256, Int(maxPixelSize.rounded(.up))))
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedPixels
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        return UIImage(data: data)
    }
}

private struct IPTVGuideFocusOutline<Shape: InsettableShape>: View {
    @Environment(\.isFocused) private var isFocused
    let shape: Shape

    var body: some View {
        shape.strokeBorder(isFocused ? Color.white.opacity(0.95) : .clear, lineWidth: 3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct IPTVFocusOutline<Shape: InsettableShape>: View {
    @Environment(\.isFocused) private var isFocused
    let shape: Shape
    var color: Color? = nil

    var body: some View {
        shape.strokeBorder(isFocused ? (color ?? AppFocusOutline.color) : .clear, lineWidth: AppFocusOutline.width)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct IPTVFullscreenPreview: Identifiable {
    let id = UUID()
    let player: AVPlayer
    let channelTitle: String
    let programmes: [IPTVProgramme]
    let startedAt: Date
}

private struct IPTVInlinePreviewRequestKey: Equatable {
    let channelID: String
    let streamURL: URL
    let sourceID: UUID?
}

private struct IPTVInlinePreviewTarget: Equatable {
    let channelID: String
    let url: URL
    let headers: [String: String]
    let backend: IPTVInlinePreviewBackend
}

@MainActor
private final class IPTVInlineAetherPreviewController {
    let engine: AetherEngine
    let playerView: AetherPlayerView

    private(set) var activeChannelID: String?
    private(set) var lastProbe: SourceProbe?
    private var loadTask: Task<Void, Never>?
    private var readinessCancellable: AnyCancellable?
    private var errorCancellable: AnyCancellable?
    private var generation: UInt64 = 0

    init?() {
        guard let engine = try? AetherEngine() else { return nil }
        self.engine = engine
        self.playerView = AetherPlayerView()
        self.playerView.backgroundColor = .clear
        self.playerView.clipsToBounds = true
        self.engine.ownsVideoNowPlayingSession = false
        self.engine.nativeAudioSessionActivationEnabled = true
        self.engine.videoGravity = .resizeAspectFill
        self.engine.bind(view: self.playerView)
    }

    /// Adopts an already-playing `AetherEngine` returned from fullscreen `PlayerView`
    /// so inline preview continues rendering with zero reconnect or reload.
    init(
        adopting engine: AetherEngine,
        probe: SourceProbe?,
        channelID: String,
        onError: @escaping () -> Void
    ) {
        self.engine = engine
        self.playerView = AetherPlayerView()
        self.playerView.backgroundColor = .clear
        self.playerView.clipsToBounds = true
        self.activeChannelID = channelID
        self.lastProbe = probe
        self.engine.ownsVideoNowPlayingSession = false
        self.engine.nativeAudioSessionActivationEnabled = true
        self.engine.videoGravity = .resizeAspectFill
        self.engine.bind(view: self.playerView)
        if self.engine.state != .playing {
            self.engine.play()
        }
        let gen = generation
        errorCancellable = self.engine.$errorInfo
            .dropFirst()
            .sink { [weak self] info in
                guard let self, self.generation == gen, info != nil else { return }
                onError()
            }
    }

    func rebindSurface() {
        engine.videoGravity = .resizeAspectFill
        engine.bind(view: playerView)
    }

    func load(
        url: URL,
        headers: [String: String],
        channelID: String,
        onFirstFrame: @escaping () -> Void,
        onError: @escaping () -> Void = {}
    ) {
        stop()
        generation &+= 1
        let gen = generation
        activeChannelID = channelID

        rebindSurface()

        var didNotify = false
        readinessCancellable = engine.$hasFirstFrameReadyForDisplay
            .removeDuplicates()
            .sink { [weak self] isReady in
                guard let self, self.generation == gen, isReady, !didNotify else { return }
                didNotify = true
                onFirstFrame()
            }

        errorCancellable = engine.$errorInfo
            .dropFirst()
            .sink { [weak self] info in
                guard let self, self.generation == gen, info != nil, !didNotify else { return }
                didNotify = true
                onError()
            }

        PlaybackDiagnosticLogStore.installAetherEngineHandlerIfNeeded()
        var options = LoadOptions(
            displayCriteriaOwner: .host,
            httpHeaders: headers,
            matchContentEnabled: false,
            isLive: true,
            liveJoinProfile: .fastZap,
            liveStartupGraceSeconds: 0.5,
            liveStartupSingleSegmentMinimumSeconds: 1.5,
            liveEdgeCushionSeconds: 3.0,
            liveJoinStartsImmediately: true,
            nativeRemoteHLS: false,
            preserveASSMarkup: true,
            prepareNativeSubtitles: false,
            nativeAudioTrackMenu: true,
            generatesBackgroundScrubPreviews: false,
            confirmAtmos: false,
            maxConcurrentSourceRequests: 1,
            heldSourceConnection: true,
            retainsSessionCacheAfterStop: false,
            progressiveSegmentDelivery: false,
            autoplay: true,
            nativeVideoFrameRecovery: true
        )
        options.deinterlaceDecomb = AetherPlaybackController.isProgressiveDeinterlacingEnabled()

        loadTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.generation == gen else { return }
            do {
                let probe = try await self.engine.load(url: url, options: options)
                guard !Task.isCancelled, self.generation == gen else { return }
                self.lastProbe = probe
                self.engine.play()
                self.recordPreviewDiagnosticsSnapshot(probe: probe, errorSummary: nil)
            } catch {
                guard !Task.isCancelled, self.generation == gen else { return }
                self.recordPreviewDiagnosticsSnapshot(probe: nil, errorSummary: error.localizedDescription)
                if !didNotify {
                    didNotify = true
                    onError()
                }
                return
            }
        }
    }

    private func recordPreviewDiagnosticsSnapshot(probe: SourceProbe?, errorSummary: String?) {
        let width = Int(engine.sourceVideoWidth > 0 ? engine.sourceVideoWidth : probe?.videoWidth ?? 0)
        let height = Int(engine.sourceVideoHeight > 0 ? engine.sourceVideoHeight : probe?.videoHeight ?? 0)
        let resolution = (width > 0 && height > 0) ? "\(width)x\(height)" : nil
        let telemetry = engine.liveTelemetry
        PlaybackDiagnosticsSnapshotStore.shared.updateSession(
            PlaybackDiagnosticSessionSnapshot(
                updatedAt: Date(),
                engine: "aether-preview",
                route: engine.videoRoute.rawValue,
                isLive: true,
                transportPreference: nil,
                playbackPhase: errorSummary == nil ? "preview" : "error",
                videoCodec: engine.sourceVideoCodecName ?? probe?.videoCodecName,
                audioCodec: engine.audioTracks.first?.codec,
                resolution: resolution,
                frameRate: engine.sourceVideoFrameRate ?? probe?.videoFrameRate,
                hdrFormat: nil,
                decoder: engine.activeVideoDecoder ?? engine.playbackBackend.rawValue,
                positionSeconds: nil,
                durationSeconds: nil,
                bufferedAheadSeconds: telemetry?.forwardBufferSeconds,
                isBuffering: engine.isBuffering,
                stallCount: telemetry?.producerRestartCount,
                droppedFrames: telemetry?.droppedFrameCount,
                lastErrorSummary: errorSummary
            )
        )
    }

    func detachForFullscreenHandoff() -> (engine: AetherEngine, probe: SourceProbe?) {
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        readinessCancellable?.cancel()
        readinessCancellable = nil
        errorCancellable?.cancel()
        errorCancellable = nil
        activeChannelID = nil
        let probe = lastProbe
        lastProbe = nil
        engine.unbind(view: playerView)
        return (engine, probe)
    }

    func stop() {
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        readinessCancellable?.cancel()
        readinessCancellable = nil
        errorCancellable?.cancel()
        errorCancellable = nil
        activeChannelID = nil
        lastProbe = nil
        engine.stop(resetDisplayCriteria: false)
    }
}

private struct IPTVAetherVideoSurface: UIViewRepresentable {
    let controller: IPTVInlineAetherPreviewController

    func makeUIView(context: Context) -> AetherPlayerView {
        controller.rebindSurface()
        return controller.playerView
    }

    func updateUIView(_ uiView: AetherPlayerView, context: Context) {
        controller.rebindSurface()
    }
}

struct IPTVVideoSurface: UIViewRepresentable {
    let player: AVPlayer
    var videoGravity: AVLayerVideoGravity = .resizeAspectFill
    var onLayerAvailable: ((AVPlayerLayer) -> Void)? = nil
    let onFirstFrame: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFirstFrame: onFirstFrame)
    }

    func makeUIView(context: Context) -> TrailerPlayerLayerView {
        let view = TrailerPlayerLayerView()
        view.playerLayer.videoGravity = videoGravity
        view.playerLayer.player = player
        if let onLayerAvailable {
            let layer = view.playerLayer
            DispatchQueue.main.async {
                onLayerAvailable(layer)
            }
        }
        context.coordinator.observe(view.playerLayer, player: player)
        return view
    }

    func updateUIView(_ view: TrailerPlayerLayerView, context: Context) {
        context.coordinator.onFirstFrame = onFirstFrame
        view.playerLayer.videoGravity = videoGravity
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
            context.coordinator.observe(view.playerLayer, player: player)
        }
    }

    static func dismantleUIView(_ view: TrailerPlayerLayerView, coordinator: Coordinator) {
        coordinator.stopObserving()
        view.playerLayer.player = nil
    }

    final class Coordinator {
        var onFirstFrame: () -> Void
        private var readinessObservation: NSKeyValueObservation?
        private weak var observedLayer: AVPlayerLayer?
        private weak var observedPlayer: AVPlayer?
        private var didReportFrame = false

        init(onFirstFrame: @escaping () -> Void) {
            self.onFirstFrame = onFirstFrame
        }

        func observe(_ layer: AVPlayerLayer, player: AVPlayer) {
            stopObserving()
            observedLayer = layer
            observedPlayer = player
            didReportFrame = false
            readinessObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self, weak layer] _, _ in
                DispatchQueue.main.async { [weak self, weak layer] in
                    guard let self, let layer,
                          self.observedLayer === layer,
                          let player = self.observedPlayer,
                          layer.player === player,
                          layer.isReadyForDisplay,
                          !self.didReportFrame else { return }
                    self.didReportFrame = true
                    self.onFirstFrame()
                }
            }
        }

        func stopObserving() {
            readinessObservation?.invalidate()
            readinessObservation = nil
            observedLayer = nil
            observedPlayer = nil
        }
    }
}

private struct IPTVGlassSearchField: View {
    @Binding var text: String
    let placeholder: String
    var isFocused: FocusState<Bool>.Binding

    @State private var isEditing = false

    var body: some View {
        ZStack(alignment: .leading) {
            HiddenIPTVTextField(
                text: $text,
                isEditing: $isEditing,
                placeholder: placeholder,
                returnKeyType: .search
            )
            .frame(width: 1, height: 1)
            .offset(x: -4_000)
            .allowsHitTesting(false)

            Button {
                isFocused.wrappedValue = true
                isEditing = true
            } label: {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused(isFocused)
            .focusEffectDisabledIfAvailable()

            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.white.opacity(0.7))

                Text(text.isEmpty ? placeholder : text)
                    .font(.system(size: 19, weight: .regular))
                    .foregroundColor(text.isEmpty ? .white.opacity(0.45) : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .allowsHitTesting(false)

                Spacer(minLength: 0)

                if !text.isEmpty {
                    Button {
                        text = ""
                        isFocused.wrappedValue = true
                        isEditing = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundColor(.white.opacity(0.55))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focusEffectDisabledIfAvailable()
                }
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(GlassCapsule(focused: isFocused.wrappedValue || isEditing))
    }
}

private struct IPTVSettingsGroup<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.appFont(size: 28, weight: .bold))
                    .foregroundColor(.white)

                Text(subtitle)
                    .font(.appFont(size: 18, weight: .medium))
                    .foregroundColor(.white.opacity(0.56))
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 12) {
                content
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .iptvSettingsGlass(shape: AppPanelStyle.shape(), isProminent: false)
        .overlay(
            AppPanelStyle.shape()
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }
}

private struct IPTVRowShell<Content: View>: View {
    let isFocused: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 16) {
            content
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(minHeight: 74)
        .iptvSettingsItemGlass(shape: RoundedRectangle(cornerRadius: 24, style: .continuous), isProminent: false)
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(isFocused ? AppFocusOutline.color : Color.white.opacity(0.10), lineWidth: isFocused ? AppFocusOutline.width : 1)
        )
        .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}

private struct IPTVChoiceRow: View {
    let title: String
    @Binding var selection: String
    let options: [String]

    @FocusState private var isFocused: Bool
    @State private var showOptions = false

    var body: some View {
        Button { showOptions = true } label: {
            IPTVRowShell(isFocused: isFocused) {
                Text(title)
                    .font(.appFont(size: 22, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer(minLength: 24)

                HStack(spacing: 10) {
                    Text(selection)
                        .font(.appFont(size: 19, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)

                    Image(systemName: "chevron.down")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.white)
                }
                .frame(maxWidth: 280, alignment: .trailing)
            }
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .focusEffectDisabledIfAvailable()
        .confirmationDialog(title, isPresented: $showOptions, titleVisibility: .visible) {
            ForEach(options, id: \.self) { option in
                Button(option) { selection = option }
            }
        }
    }
}

private enum IPTVSourceLoadPhase: Equatable {
    case loading(startedAt: Date)
    case succeeded(channelCount: Int, hasGuide: Bool, failedSourceCount: Int)
    case failed(message: String)
}

private struct IPTVSourceLoadStatus: Equatable {
    let requestID: UUID
    let sourceName: String
    let kindLabel: String
    let isRefresh: Bool
    let editableSource: IPTVSource?
    var phase: IPTVSourceLoadPhase
    var diagnostic: String?
}

private struct IPTVSourceLoadTabView: View {
    let status: IPTVSourceLoadStatus
    let focusRequestID: UUID
    let onKeepInBackground: () -> Void
    let onDismissResult: () -> Void
    let onEditSource: (() -> Void)?
    let onExitToSidebar: () -> Void

    @FocusState private var primaryButtonFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerRow
                .focusSection()

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 26) {
                    switch status.phase {
                    case .loading(let startedAt):
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text(status.isRefresh
                                    ? L10n.string("iptv_source_load_refreshing_body", fallback: "Downloading channels from your provider…")
                                    : L10n.string("iptv_source_load_loading_body", fallback: "Connecting to your provider and loading channels…"))
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.72))
                            }

                            TimelineView(.periodic(from: startedAt, by: 1.0)) { context in
                                let elapsed = max(0, context.date.timeIntervalSince(startedAt))
                                Text(L10n.format(
                                    "iptv_source_load_elapsed",
                                    fallback: "Elapsed: %@",
                                    PlayerLoadingOverlay.formattedElapsedTime(elapsed)
                                ))
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(.white.opacity(0.58))
                            }

                            Text(L10n.string(
                                "iptv_source_load_background_hint",
                                fallback: "You can leave this tab to keep loading in the background. Progress stays at the bottom of the sidebar."
                            ))
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white.opacity(0.62))
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 24)

                    case .succeeded(let channelCount, let hasGuide, let failedSourceCount):
                        IPTVSettingsGroup(
                            title: status.isRefresh
                                ? L10n.string("iptv_source_load_refresh_success", fallback: "Refresh succeeded")
                                : L10n.string("iptv_source_load_success", fallback: "Source loaded successfully"),
                            subtitle: status.sourceName
                        ) {
                            HStack(spacing: 20) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 46, weight: .semibold))
                                    .foregroundColor(.green)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(formattedChannelCount(channelCount))
                                        .font(.system(size: 24, weight: .bold))
                                        .foregroundStyle(.white)

                                    Text(status.kindLabel)
                                        .font(.system(size: 19, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.68))

                                    if hasGuide {
                                        Text(L10n.string("iptv_source_load_guide_available", fallback: "Program guide available"))
                                            .font(.system(size: 18, weight: .medium))
                                            .foregroundStyle(.white.opacity(0.68))
                                    }

                                    if failedSourceCount > 0 {
                                        Text(L10n.format(
                                            "iptv_source_load_partial_warning",
                                            fallback: "%d source(s) could not be refreshed.",
                                            failedSourceCount
                                        ))
                                        .font(.system(size: 18, weight: .medium))
                                        .foregroundStyle(.orange)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.vertical, 10)
                        }

                    case .failed(let message):
                        IPTVSettingsGroup(
                            title: status.isRefresh
                                ? L10n.string("iptv_source_load_refresh_failed", fallback: "Could not refresh channels")
                                : L10n.string("iptv_source_load_failed", fallback: "Could not load source"),
                            subtitle: status.sourceName
                        ) {
                            HStack(alignment: .top, spacing: 20) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 44, weight: .semibold))
                                    .foregroundColor(.orange)
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(message)
                                        .font(.system(size: 21, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.88))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 10)
                        }
                    }

                    if let diagnostic = status.diagnostic, !diagnostic.isEmpty {
                        IPTVSettingsGroup(
                            title: L10n.string("iptv_xtream_diagnostic_title", fallback: "Latest Xtream channel load"),
                            subtitle: L10n.string("iptv_xtream_diagnostic_subtitle", fallback: "Safe request results for the latest Xtream setup or refresh attempt.")
                        ) {
                            Text(diagnostic)
                                .font(.appFont(size: 19, weight: .medium))
                                .foregroundColor(.white.opacity(0.78))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .focusable()
                                .padding(.vertical, 8)
                        }
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 48)
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .focusSection()
        }
        .onExitCommand(perform: onExitToSidebar)
        .onChange(of: focusRequestID, initial: true) { _, _ in
            Task { @MainActor in
                await Task.yield()
                primaryButtonFocused = true
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headerTitle)
                    .font(.system(size: 36, weight: .bold))
                    .foregroundStyle(.white)
                Text("\(status.sourceName) · \(status.kindLabel)")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
            }

            Spacer()

            switch status.phase {
            case .loading:
                actionButton(
                    title: L10n.string("iptv_source_load_keep_in_background", fallback: "Keep loading in background"),
                    systemImage: "arrow.down.circle",
                    isPrimaryFocusTarget: true,
                    action: onKeepInBackground
                )
            case .succeeded:
                actionButton(
                    title: L10n.string("action_done", fallback: "Done"),
                    systemImage: "checkmark",
                    isPrimaryFocusTarget: true,
                    action: onDismissResult
                )
            case .failed:
                if let onEditSource {
                    actionButton(
                        title: L10n.string("iptv_edit_source", fallback: "Edit source"),
                        systemImage: "pencil",
                        isPrimaryFocusTarget: true,
                        action: onEditSource
                    )
                }
                actionButton(
                    title: L10n.string("action_close", fallback: "Close"),
                    systemImage: "xmark",
                    isPrimaryFocusTarget: onEditSource == nil,
                    action: onDismissResult
                )
            }
        }
    }

    @ViewBuilder
    private func actionButton(
        title: String,
        systemImage: String,
        isPrimaryFocusTarget: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let base = Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 19, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .background(Capsule().fill(Color.white.opacity(0.14)))
                .overlay(IPTVFocusOutline(shape: Capsule()))
        }
        .buttonStyle(PosterCardButtonStyle())
        if isPrimaryFocusTarget {
            base.focused($primaryButtonFocused)
        } else {
            base
        }
    }

    private var headerTitle: String {
        switch status.phase {
        case .loading:
            return status.isRefresh
                ? L10n.string("iptv_source_load_refreshing_title", fallback: "Refreshing source")
                : L10n.string("iptv_source_load_loading_title", fallback: "Loading source")
        case .succeeded:
            return status.isRefresh
                ? L10n.string("iptv_source_load_refresh_done_title", fallback: "Channels refreshed")
                : L10n.string("iptv_source_load_done_title", fallback: "Source ready")
        case .failed:
            return status.isRefresh
                ? L10n.string("iptv_source_load_refresh_failed_title", fallback: "Refresh failed")
                : L10n.string("iptv_source_load_failed_title", fallback: "Load failed")
        }
    }

    private func formattedChannelCount(_ count: Int) -> String {
        let number = NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal)
        if count == 1 {
            return L10n.format("iptv_source_load_one_channel", fallback: "%@ channel loaded", number)
        }
        return L10n.format("iptv_source_load_many_channels", fallback: "%@ channels loaded", number)
    }
}

private struct IPTVDialogButton: View {
    let title: String
    let isPrimary: Bool
    var enabled: Bool = true
    let action: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 21, weight: .bold))
                .foregroundColor(isPrimary ? .black : .white)
                .padding(.horizontal, 28)
                .padding(.vertical, 14)
                .background(Capsule().fill(backgroundColor))
                .overlay(
                    Capsule().strokeBorder(isFocused ? AppFocusOutline.color : Color.clear, lineWidth: 2)
                )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .focusEffectDisabledIfAvailable()
        .disabled(isPrimary && !enabled)
    }

    private var backgroundColor: Color {
        guard isPrimary else { return Color.white.opacity(0.12) }
        guard enabled else { return Color.white.opacity(0.3) }
        return Color.white.opacity(isFocused ? 0.9 : 0.75)
    }
}

private struct IPTVAddonChoiceRow: View {
    let choice: IPTVAddonCatalogChoice
    let existingSource: IPTVSource?
    let onSelect: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: onSelect) {
            IPTVRowShell(isFocused: isFocused) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(choice.listName)
                        .font(.appFont(size: 22, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        Text(choice.addonName)
                            .font(.appFont(size: 17, weight: .medium))
                            .foregroundColor(.white.opacity(0.58))
                            .lineLimit(1)

                        if choice.hasGuide {
                            Text("·")
                                .font(.appFont(size: 17, weight: .medium))
                                .foregroundColor(.white.opacity(0.45))
                            Text(L10n.string("iptv_addon_includes_guide", fallback: "Includes TV guide"))
                                .font(.appFont(size: 16, weight: .semibold))
                                .foregroundColor(.green.opacity(0.85))
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 24)

                HStack(spacing: 10) {
                    if let existingSource {
                        if existingSource.isEnabled {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 10, height: 10)
                            Text(L10n.string("iptv_source_enabled", fallback: "Enabled"))
                                .font(.appFont(size: 19, weight: .bold))
                                .foregroundColor(.white)
                        } else {
                            Circle()
                                .fill(Color.white.opacity(0.32))
                                .frame(width: 10, height: 10)
                            Text(L10n.string("iptv_source_disabled", fallback: "Disabled"))
                                .font(.appFont(size: 19, weight: .semibold))
                                .foregroundColor(.white.opacity(0.65))
                        }
                    } else {
                        Text(L10n.string("action_add", fallback: "Add"))
                            .font(.appFont(size: 19, weight: .bold))
                            .foregroundColor(.white)
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.white.opacity(0.85))
                    }
                }
            }
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .focusEffectDisabledIfAvailable()
    }
}

private struct IPTVConfiguredSourceRow: View {
    let source: IPTVSource
    let kindLabel: String
    let isEnabled: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onMove: (Int) -> Void

    @FocusState private var isRowFocused: Bool

    var body: some View {
        let accentColor = AppFocusOutline.color

        HStack(spacing: 14) {
            Button(action: onToggle) {
                IPTVRowShell(isFocused: isRowFocused) {
                    Image(systemName: "tv.fill")
                        .font(.system(size: 24))
                        .foregroundColor(isEnabled ? accentColor : .white.opacity(0.4))
                        .frame(width: 44, height: 44)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(source.name)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundColor(isEnabled ? .white : .white.opacity(0.88))
                                .lineLimit(1)
                            if isEnabled {
                                Text(L10n.string("settings_fusion_badge_url_active", fallback: "Active"))
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(accentColor)
                            }
                        }

                        Text(kindLabel)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white.opacity(isEnabled ? 0.6 : 0.38))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 20)

                    Text(isEnabled
                        ? L10n.string("settings_fusion_badge_url_active", fallback: "Active")
                        : L10n.string("iptv_source_disabled", fallback: "Disabled"))
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(isEnabled ? accentColor : .white.opacity(0.42))
                        .lineLimit(1)
                }
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($isRowFocused)
            .focusEffectDisabledIfAvailable()

            IPTVCircleActionButton(
                systemImage: "pencil",
                disabled: false,
                accessibilityLabelText: L10n.string("iptv_edit", fallback: "Edit"),
                action: onEdit
            )

            IPTVCircleActionButton(
                systemImage: "trash",
                disabled: false,
                accessibilityLabelText: L10n.string("action_delete", fallback: "Delete"),
                action: onDelete
            )

            IPTVCircleActionButton(
                systemImage: "chevron.up",
                disabled: !canMoveUp,
                accessibilityLabelText: L10n.string("iptv_move_up", fallback: "Move up")
            ) {
                onMove(-1)
            }

            IPTVCircleActionButton(
                systemImage: "chevron.down",
                disabled: !canMoveDown,
                accessibilityLabelText: L10n.string("iptv_move_down", fallback: "Move down")
            ) {
                onMove(1)
            }
        }
    }
}

private extension View {
    /// Glass for a panel, such as an `IPTVSettingsGroup` card. It marks its content as drawn on
    /// glass and never reads that mark itself.
    @ViewBuilder
    func iptvSettingsGlass<S: InsettableShape>(shape: S, isProminent: Bool) -> some View {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            self
                .environment(\.onGlassPanel, true)
                .glassEffect(.regular, in: shape)
        } else {
            self.background(
                (isProminent ? Color.white.opacity(0.18) : Color.white.opacity(0.07)),
                in: shape
            )
        }
    }

    /// Glass for a row inside other content. On a glass panel it takes the fill of Apple TVs
    /// without Liquid Glass, since glass on glass is layered glass.
    func iptvSettingsItemGlass<S: InsettableShape>(shape: S, isProminent: Bool) -> some View {
        modifier(IPTVSettingsItemGlass(shape: shape, isProminent: isProminent))
    }
}

private struct IPTVSettingsItemGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let isProminent: Bool

    @Environment(\.onGlassPanel) private var onGlassPanel

    @ViewBuilder
    func body(content: Content) -> some View {
        if onGlassPanel {
            content.background(isProminent ? Color.white.opacity(0.18) : Color.white.opacity(0.07), in: shape)
        } else {
            content.iptvSettingsGlass(shape: shape, isProminent: isProminent)
        }
    }
}

private struct IPTVFormTextFieldRow: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var isSecure: Bool = false
    var keyboardType: UIKeyboardType = .default
    var autocapitalizationType: UITextAutocapitalizationType = .none

    @FocusState private var isFocused: Bool
    @State private var isEditing = false

    var body: some View {
        Button {
            isEditing = true
        } label: {
            IPTVRowShell(isFocused: isFocused || isEditing) {
                Text(title)
                    .font(.appFont(size: 22, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer(minLength: 24)

                ZStack(alignment: .leading) {
                    HiddenIPTVTextField(
                        text: $text,
                        isEditing: $isEditing,
                        placeholder: placeholder,
                        isSecure: isSecure,
                        keyboardType: keyboardType,
                        autocapitalizationType: autocapitalizationType
                    )
                    .frame(width: 1, height: 1)
                    .offset(x: -4_000)
                    .allowsHitTesting(false)

                    Text(displayText)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(text.isEmpty ? .white.opacity(0.45) : .white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: text.isEmpty ? .center : .leading)
                        .padding(.horizontal, text.isEmpty ? 8 : 16)
                        .allowsHitTesting(false)
                }
                .frame(width: 480, height: 48)
                .modifier(GlassCapsule(focused: isFocused || isEditing))
            }
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .focusEffectDisabledIfAvailable()
    }

    private var displayText: String {
        guard !text.isEmpty else { return placeholder }
        return isSecure ? String(repeating: "•", count: text.count) : text
    }
}

private struct HiddenIPTVTextField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isEditing: Bool
    var placeholder: String = ""
    var isSecure: Bool = false
    var keyboardType: UIKeyboardType = .default
    var returnKeyType: UIReturnKeyType = .done
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var onCommit: () -> Void = {}

    func makeUIView(context: Context) -> HiddenIPTVUITextField {
        let textField = HiddenIPTVUITextField(frame: .zero)
        textField.delegate = context.coordinator
        textField.backgroundColor = .clear
        textField.textColor = .clear
        textField.tintColor = .clear
        textField.keyboardAppearance = .dark
        textField.autocorrectionType = .no
        textField.placeholder = placeholder
        textField.isSecureTextEntry = isSecure
        textField.keyboardType = keyboardType
        textField.returnKeyType = returnKeyType
        textField.autocapitalizationType = autocapitalizationType
        textField.addTarget(
            context.coordinator,
            action: #selector(Coordinator.textDidChange(_:)),
            for: .editingChanged
        )
        return textField
    }

    func updateUIView(_ uiView: HiddenIPTVUITextField, context: Context) {
        context.coordinator.update(text: $text, isEditing: $isEditing, onCommit: onCommit)
        if !uiView.isFirstResponder {
            if uiView.text != text {
                uiView.text = text
            }
            if uiView.placeholder != placeholder {
                uiView.placeholder = placeholder
            }
            if uiView.isSecureTextEntry != isSecure {
                uiView.isSecureTextEntry = isSecure
            }
            if uiView.keyboardType != keyboardType {
                uiView.keyboardType = keyboardType
            }
            if uiView.returnKeyType != returnKeyType {
                uiView.returnKeyType = returnKeyType
            }
            if uiView.autocapitalizationType != autocapitalizationType {
                uiView.autocapitalizationType = autocapitalizationType
            }
        }

        if isEditing && !uiView.isFirstResponder {
            context.coordinator.activateIfNeeded(uiView)
        } else if !isEditing {
            context.coordinator.cancelPendingActivation()
            if uiView.isFirstResponder {
                DispatchQueue.main.async {
                    if uiView.isFirstResponder {
                        uiView.resignFirstResponder()
                    }
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, isEditing: $isEditing, onCommit: onCommit)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        private var text: Binding<String>
        private var isEditing: Binding<Bool>
        private var onCommit: () -> Void
        private var committedCurrentEditingSession = false
        private var isActivating = false
        private var pendingActivationGeneration: UInt = 0

        init(text: Binding<String>, isEditing: Binding<Bool>, onCommit: @escaping () -> Void) {
            self.text = text
            self.isEditing = isEditing
            self.onCommit = onCommit
        }

        func update(text: Binding<String>, isEditing: Binding<Bool>, onCommit: @escaping () -> Void) {
            self.text = text
            self.isEditing = isEditing
            self.onCommit = onCommit
        }

        func activateIfNeeded(_ textField: UITextField, attempt: Int = 0) {
            guard isEditing.wrappedValue, !textField.isFirstResponder else {
                cancelPendingActivation()
                return
            }
            if attempt == 0 {
                guard !isActivating else { return }
                isActivating = true
                pendingActivationGeneration &+= 1
            }
            let generation = pendingActivationGeneration
            let delay: TimeInterval = attempt == 0 ? 0.02 : 0.08
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak textField] in
                guard let self, let textField,
                      self.pendingActivationGeneration == generation,
                      self.isEditing.wrappedValue else {
                    self?.isActivating = false
                    return
                }
                if textField.isFirstResponder {
                    self.isActivating = false
                    return
                }
                if textField.window != nil, textField.becomeFirstResponder() {
                    self.isActivating = false
                    return
                }
                if attempt < 10 {
                    self.activateIfNeeded(textField, attempt: attempt + 1)
                } else {
                    self.isActivating = false
                    self.isEditing.wrappedValue = false
                }
            }
        }

        func cancelPendingActivation() {
            guard isActivating else { return }
            isActivating = false
            pendingActivationGeneration &+= 1
        }

        @objc func textDidChange(_ sender: UITextField) {
            text.wrappedValue = sender.text ?? ""
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            isActivating = false
            committedCurrentEditingSession = false
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            commit(textField)
            textField.resignFirstResponder()
            return true
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            commit(textField)
        }

        private func commit(_ textField: UITextField) {
            cancelPendingActivation()
            text.wrappedValue = textField.text ?? ""
            isEditing.wrappedValue = false
            guard !committedCurrentEditingSession else { return }
            committedCurrentEditingSession = true
            onCommit()
        }
    }
}

private final class HiddenIPTVUITextField: UITextField {
    override var canBecomeFocused: Bool { false }
}

// MARK: - Portal VOD Browser (Movies & Series Poster Grid + Season/Episode Picker)

private struct IPTVVODBrowserView: View {
    let kind: IPTVVODKind
    let portalSources: [IPTVSource]
    let selectedSourceID: UUID?
    let allItems: [IPTVVODItem]
    let availableCategoryNames: [String]
    let categoryPreferences: IPTVCategoryPreferences
    let showingHiddenCategories: Bool
    let isLoading: Bool
    let loadingCategoryName: String?
    let errorMessage: String?
    let isResolvingPlayback: Bool
    @Binding var selectedCategory: String
    @Binding var searchText: String
    @Binding var focusedItem: IPTVVODItem?
    let activeSeriesItem: IPTVVODItem?
    let activeSeriesDetails: IPTVVODSeriesDetails?
    let activeSeriesLoading: Bool
    @Binding var activeSeriesSelectedSeason: Int
    let allCategoriesID: String
    let cardSurfaceFill: Color
    let focusRequestID: UUID
    let isActive: Bool
    let onSelectSource: (UUID?) -> Void
    let onSelectCategory: (String) -> Void
    let onMoveCategory: (String, Int) -> Void
    let onSetCategoryHidden: (Bool, String) -> Void
    let onBeginCategoryRename: (String) -> Void
    let onToggleShowingHiddenCategories: () -> Void
    let onOpenCategoryManager: () -> Void
    let onRefresh: () -> Void
    let onSelectItem: (IPTVVODItem) -> Void
    let onDismissSeries: () -> Void
    let onPlayEpisode: (IPTVVODEpisode) -> Void
    let onOpenCredentials: () -> Void
    let onExitToSidebar: () -> Void

    @FocusState private var isSearchFocused: Bool
    @FocusState private var isCategoriesFocused: Bool
    @FocusState private var focusedItemID: String?
    @FocusState private var isRefreshFocused: Bool
    @FocusState private var isEmptyActionFocused: Bool
    @State private var pendingInitialFocus = false

    private var rawCategories: [String] {
        var unique = Set(availableCategoryNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        for item in allItems {
            if let cat = item.category?.trimmingCharacters(in: .whitespacesAndNewlines), !cat.isEmpty {
                unique.insert(cat)
            }
        }
        return Array(unique)
    }

    private var categories: [String] {
        let ordered = IPTVCategoryPreferencesStore.orderedGroups(
            rawCategories,
            preferences: categoryPreferences,
            includingHidden: showingHiddenCategories
        )
        return [allCategoriesID] + ordered
    }

    private var hasHiddenCategories: Bool {
        !categoryPreferences.hiddenGroupIDs.isEmpty
            && rawCategories.contains { categoryPreferences.hiddenGroupIDs.contains($0) }
    }

    private var filteredItems: [IPTVVODItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hidden = categoryPreferences.hiddenGroupIDs
        return allItems.filter { item in
            if selectedCategory == allCategoriesID {
                if !showingHiddenCategories, let cat = item.category, hidden.contains(cat) {
                    return false
                }
            } else if item.category != selectedCategory {
                return false
            }
            if query.isEmpty { return true }
            if item.name.lowercased().contains(query) { return true }
            if item.normalizedTitle.contains(query) { return true }
            if let category = item.category?.lowercased(), category.contains(query) { return true }
            if let custom = item.category.flatMap({ categoryPreferences.customNames[$0] })?.lowercased(), custom.contains(query) {
                return true
            }
            return false
        }
    }

    private var activeSourceLabel: String? {
        guard !portalSources.isEmpty else { return nil }
        if let selectedSourceID, let source = portalSources.first(where: { $0.id == selectedSourceID }) {
            return source.name
        }
        if portalSources.count == 1 {
            return portalSources[0].name
        }
        return L10n.string("iptv_all_sources", fallback: "All sources")
    }

    private var supportsPortalVOD: Bool {
        !portalSources.isEmpty
    }

    private var sectionHeading: String {
        kind == .movie
            ? L10n.string("iptv_vod_movies_title", fallback: "Movies")
            : L10n.string("iptv_vod_series_title", fallback: "Series")
    }

    var body: some View {
        Group {
            if let series = activeSeriesItem {
                IPTVVODSeriesDetailView(
                    series: series,
                    details: activeSeriesDetails,
                    isLoading: activeSeriesLoading,
                    isResolvingPlayback: isResolvingPlayback,
                    selectedSeason: $activeSeriesSelectedSeason,
                    cardSurfaceFill: cardSurfaceFill,
                    onBack: onDismissSeries,
                    onPlayEpisode: onPlayEpisode
                )
            } else {
                gridContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var gridContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if portalSources.count > 1 {
                IPTVSourcePillsRow(
                    sources: portalSources,
                    selectedSourceID: selectedSourceID,
                    onSelect: onSelectSource
                )
                .equatable()
                .focusSection()
            }

            if categories.count > 1 || hasHiddenCategories {
                IPTVVODCategoryPillsRow(
                    categories: categories,
                    selectedCategory: selectedCategory,
                    allCategoriesID: allCategoriesID,
                    hiddenGroupIDs: categoryPreferences.hiddenGroupIDs,
                    customNames: categoryPreferences.customNames,
                    hasHiddenCategories: hasHiddenCategories,
                    showingHiddenCategories: showingHiddenCategories,
                    onSelect: onSelectCategory,
                    onMove: onMoveCategory,
                    onSetHidden: onSetCategoryHidden,
                    onBeginRename: onBeginCategoryRename,
                    onToggleShowingHidden: onToggleShowingHiddenCategories
                )
                .focusSection()
            }

            HStack(spacing: 16) {
                Text(sectionHeading)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundColor(.white)

                if let label = activeSourceLabel {
                    Text(label)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.68))
                        .lineLimit(1)
                }

                if let loadingCategoryName {
                    HStack(spacing: 8) {
                        ProgressView()
                            .scaleEffect(0.8)
                            .tint(.white)
                        Text(loadingCategoryName)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 16)

                IPTVGlassSearchField(
                    text: $searchText,
                    placeholder: kind == .movie
                        ? L10n.string("iptv_vod_search_movies", fallback: "Search movies…")
                        : L10n.string("iptv_vod_search_series", fallback: "Search series…"),
                    isFocused: $isSearchFocused
                )
                .frame(width: 360)

                if supportsPortalVOD && !rawCategories.isEmpty {
                    Button(action: onOpenCategoryManager) {
                        HStack(spacing: 8) {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                            Text(L10n.string("iptv_nav_categories", fallback: "Categories"))
                                .lineLimit(1)
                        }
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(
                            (isCategoriesFocused ? Color.white.opacity(0.22) : Color.white.opacity(0.11)),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(IPTVFocusOutline(shape: RoundedRectangle(cornerRadius: 12, style: .continuous)))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .buttonStyle(PosterCardButtonStyle())
                    .focused($isCategoriesFocused)
                }

                if supportsPortalVOD {
                    Button(action: onRefresh) {
                        HStack(spacing: 8) {
                            if isLoading {
                                ProgressView()
                                    .scaleEffect(0.8)
                                    .tint(.white)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text(L10n.string("calendar_refresh", fallback: "Refresh"))
                                .lineLimit(1)
                        }
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.white.opacity(isLoading ? 0.65 : 1.0))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(
                            (isRefreshFocused ? Color.white.opacity(0.22) : Color.white.opacity(0.11)),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(IPTVFocusOutline(shape: RoundedRectangle(cornerRadius: 12, style: .continuous)))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .buttonStyle(PosterCardButtonStyle())
                    .focused($isRefreshFocused)
                    .disabled(isLoading)
                }
            }
            .focusSection()

            if let item = focusedItem ?? filteredItems.first, supportsPortalVOD, !filteredItems.isEmpty {
                focusedItemBanner(item)
            }

            if let errorMessage, !errorMessage.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(errorMessage)
                        .font(.system(size: 20))
                        .foregroundColor(.white.opacity(0.88))
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            if portalSources.isEmpty {
                emptyState(
                    icon: "tv.badge.wifi",
                    title: L10n.string("iptv_no_sources_added", fallback: "No IPTV sources added"),
                    subtitle: L10n.string("iptv_vod_add_portal_hint", fallback: "Add an Xtream Codes or Stalker Portal source in Settings to browse portal Movies and Series."),
                    actionTitle: L10n.string("iptv_open_settings", fallback: "Add portal"),
                    action: onOpenCredentials
                )
            } else if !supportsPortalVOD {
                emptyState(
                    icon: "film.stack",
                    title: L10n.string("iptv_vod_portal_only_title", fallback: "Portal VOD not available for this source"),
                    subtitle: L10n.string("iptv_vod_portal_only_subtitle", fallback: "Switch to an Xtream Codes or Stalker Portal source in Settings to browse Movies and Series."),
                    actionTitle: L10n.string("iptv_switch_source", fallback: "Manage sources"),
                    action: onOpenCredentials
                )
            } else if (isLoading && allItems.isEmpty) || (loadingCategoryName != nil && filteredItems.isEmpty) {
                VStack(spacing: 16) {
                    ProgressView()
                        .scaleEffect(1.3)
                        .tint(.white)
                    Text(L10n.string("iptv_vod_loading", fallback: "Loading portal catalog…"))
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white.opacity(0.75))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredItems.isEmpty {
                emptyState(
                    icon: kind == .movie ? "film" : "play.rectangle.on.rectangle",
                    title: searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? L10n.string("iptv_vod_empty", fallback: "No titles found in this section")
                        : L10n.string("iptv_no_matches", fallback: "No matching titles."),
                    subtitle: L10n.string("iptv_vod_empty_hint", fallback: "Try another category, clear the search filter, or refresh the portal."),
                    actionTitle: L10n.string("calendar_refresh", fallback: "Refresh"),
                    action: onRefresh
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 205, maximum: 245), spacing: 26)],
                            alignment: .leading,
                            spacing: 28
                        ) {
                            ForEach(filteredItems) { item in
                                IPTVVODPosterCard(
                                    item: item,
                                    cardSurfaceFill: cardSurfaceFill,
                                    focusedItemID: $focusedItemID,
                                    onFocus: {
                                        pendingInitialFocus = false
                                        focusedItem = item
                                    },
                                    onSelect: { onSelectItem(item) }
                                )
                                .id(item.id)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 16)
                    }
                    .scrollClipDisabled(false)
                    .clipped()
                    .focusSection()
                    .onChange(of: focusRequestID) { _, requestID in
                        guard activeSeriesItem == nil else { return }
                        focusFirstGridItem(proxy: proxy, requestID: requestID)
                    }
                    .onChange(of: filteredItems.first?.id) { _, _ in
                        guard activeSeriesItem == nil, pendingInitialFocus else { return }
                        focusFirstGridItem(proxy: proxy, requestID: focusRequestID)
                    }
                }
            }
        }
        .onChange(of: focusRequestID, initial: true) { _, requestID in
            focusEntryControlIfEmptyOrLoading(requestID: requestID)
        }
        .onChange(of: isLoading) { _, loading in
            guard !loading, activeSeriesItem == nil, pendingInitialFocus else { return }
            if filteredItems.isEmpty {
                focusEntryControlIfEmptyOrLoading(requestID: focusRequestID)
            }
        }
        .overlay {
            if isResolvingPlayback {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView().scaleEffect(1.25).tint(.white)
                        Text(L10n.string("iptv_vod_opening_stream", fallback: "Opening stream from portal…"))
                            .font(.system(size: 21, weight: .medium))
                            .foregroundColor(.white)
                    }
                    .padding(28)
                    .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
        }
        .onExitCommand(perform: onExitToSidebar)
    }

    private func focusedItemBanner(_ item: IPTVVODItem) -> some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Text(item.name)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if let year = item.year {
                        Text(String(year))
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.white.opacity(0.70))
                    }
                    if let rating = item.rating, rating > 0 {
                        Label(String(format: "%.1f", rating), systemImage: "star.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.yellow)
                    }
                    if let category = item.category, !category.isEmpty {
                        Text(categoryPreferences.customNames[category] ?? category)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white.opacity(0.62))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.10), in: Capsule())
                            .lineLimit(1)
                    }
                }
                if let plot = item.plot, !plot.isEmpty {
                    Text(plot)
                        .font(.system(size: 18))
                        .foregroundColor(.white.opacity(0.72))
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            Text("\(filteredItems.count)")
                .font(.system(size: 18, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.55))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(cardSurfaceFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func emptyState(
        icon: String,
        title: String,
        subtitle: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 46))
                .foregroundColor(.white.opacity(0.55))
            Text(title)
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(.white)
            Text(subtitle)
                .font(.system(size: 20))
                .foregroundColor(.white.opacity(0.68))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 640)
            Button(action: action) {
                Text(actionTitle)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(IPTVFocusOutline(shape: RoundedRectangle(cornerRadius: 12, style: .continuous)))
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($isEmptyActionFocused)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func focusFirstGridItem(proxy: ScrollViewProxy, requestID: UUID) {
        guard let firstID = filteredItems.first?.id else { return }
        pendingInitialFocus = false
        Task { @MainActor in
            await Task.yield()
            guard isActive, activeSeriesItem == nil, focusRequestID == requestID else { return }
            proxy.scrollTo(firstID, anchor: .center)
            await Task.yield()
            guard isActive, activeSeriesItem == nil, focusRequestID == requestID else { return }
            focusedItemID = firstID
        }
    }

    private func focusEntryControlIfEmptyOrLoading(requestID: UUID) {
        guard activeSeriesItem == nil else { return }
        if !filteredItems.isEmpty {
            pendingInitialFocus = true
            return
        }
        let showsEmptyAction = portalSources.isEmpty || !supportsPortalVOD || !isLoading
        pendingInitialFocus = !showsEmptyAction
        Task { @MainActor in
            await Task.yield()
            await Task.yield()
            guard isActive, activeSeriesItem == nil, focusRequestID == requestID, filteredItems.isEmpty else { return }
            if showsEmptyAction {
                isEmptyActionFocused = true
            } else if supportsPortalVOD {
                isRefreshFocused = true
            }
        }
    }
}

private struct IPTVVODPosterCard: View {
    let item: IPTVVODItem
    let cardSurfaceFill: Color
    let focusedItemID: FocusState<String?>.Binding
    let onFocus: () -> Void
    let onSelect: () -> Void

    private var isFocused: Bool {
        focusedItemID.wrappedValue == item.id
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(cardSurfaceFill)
                        .aspectRatio(2.0 / 3.0, contentMode: .fit)
                        .overlay {
                            if let posterURL = item.posterURL {
                                AsyncImage(url: posterURL) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image
                                            .resizable()
                                            .scaledToFill()
                                    default:
                                        placeholderArtwork
                                    }
                                }
                            } else {
                                placeholderArtwork
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    if let rating = item.rating, rating > 0 {
                        Text(String(format: "%.1f", rating))
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundColor(.black)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.yellow, in: Capsule())
                            .padding(10)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(isFocused ? Color.white : Color.white.opacity(0.10), lineWidth: isFocused ? 4 : 1)
                )

                Text(item.name)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if let year = item.year {
                    Text(String(year))
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white.opacity(0.58))
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused(focusedItemID, equals: item.id)
        .onChange(of: focusedItemID.wrappedValue) { _, newValue in
            if newValue == item.id { onFocus() }
        }
    }

    private var placeholderArtwork: some View {
        VStack(spacing: 10) {
            Image(systemName: item.kind == .movie ? "film" : "play.rectangle.on.rectangle")
                .font(.system(size: 38))
                .foregroundColor(.white.opacity(0.35))
            Text(item.name)
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 12)
        }
    }
}

private struct IPTVVODSeriesDetailView: View {
    let series: IPTVVODItem
    let details: IPTVVODSeriesDetails?
    let isLoading: Bool
    let isResolvingPlayback: Bool
    @Binding var selectedSeason: Int
    let cardSurfaceFill: Color
    let onBack: () -> Void
    let onPlayEpisode: (IPTVVODEpisode) -> Void

    @FocusState private var backButtonFocused: Bool
    @FocusState private var focusedEpisodeID: IPTVVODEpisode.ID?
    @State private var pendingInitialEpisodeFocus = true

    private var seasons: [Int] {
        details?.seasons ?? []
    }

    private var visibleEpisodes: [IPTVVODEpisode] {
        guard let details else { return [] }
        if let list = details.episodesBySeason[selectedSeason] {
            return list
        }
        if let first = details.seasons.first {
            return details.episodesBySeason[first] ?? []
        }
        return []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 24) {
                if let posterURL = series.posterURL {
                    AsyncImage(url: posterURL) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            Color.white.opacity(0.08)
                        }
                    }
                    .frame(width: 148, height: 222)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 16) {
                        Button(action: onBack) {
                            HStack(spacing: 8) {
                                Image(systemName: "chevron.left")
                                Text(L10n.string("action_back", fallback: "Back"))
                            }
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(IPTVFocusOutline(shape: RoundedRectangle(cornerRadius: 12, style: .continuous)))
                        }
                        .buttonStyle(PosterCardButtonStyle())
                        .focused($backButtonFocused)

                        Text(series.name)
                            .font(.system(size: 32, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }

                    HStack(spacing: 14) {
                        if let year = series.year {
                            Text(String(year))
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundColor(.white.opacity(0.72))
                        }
                        if let rating = series.rating, rating > 0 {
                            Label(String(format: "%.1f", rating), systemImage: "star.fill")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundColor(.yellow)
                        }
                        if let category = series.category, !category.isEmpty {
                            Text(category)
                                .font(.system(size: 18, weight: .medium))
                                .foregroundColor(.white.opacity(0.68))
                        }
                    }

                    if let plot = details?.plot ?? series.plot, !plot.isEmpty {
                        Text(plot)
                            .font(.system(size: 19))
                            .foregroundColor(.white.opacity(0.78))
                            .lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .background(cardSurfaceFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            if !seasons.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(seasons, id: \.self) { season in
                            let isSelected = season == selectedSeason
                            Button {
                                selectedSeason = season
                            } label: {
                                Text(L10n.format("season_number_format", fallback: "Season %d", season))
                                    .font(.system(size: 21, weight: isSelected ? .bold : .medium))
                                    .foregroundColor(isSelected ? .black : .white)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(
                                        isSelected ? Color.white : Color.white.opacity(0.12),
                                        in: Capsule()
                                    )
                                    .overlay(IPTVFocusOutline(shape: Capsule(), color: isSelected ? Color.black.opacity(0.8) : nil))
                            }
                            .buttonStyle(PosterCardButtonStyle())
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
                .frame(height: 62)
            }

            if isLoading {
                VStack(spacing: 14) {
                    ProgressView().scaleEffect(1.3).tint(.white)
                    Text(L10n.string("iptv_vod_loading_episodes", fallback: "Loading episodes…"))
                        .font(.system(size: 21, weight: .medium))
                        .foregroundColor(.white.opacity(0.72))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleEpisodes.isEmpty {
                Text(L10n.string("iptv_vod_no_episodes", fallback: "No episodes available for this series."))
                    .font(.system(size: 22))
                    .foregroundColor(.white.opacity(0.68))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(visibleEpisodes) { episode in
                            Button {
                                onPlayEpisode(episode)
                            } label: {
                                HStack(spacing: 18) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(Color.white.opacity(0.08))
                                            .frame(width: 200, height: 112)
                                        if let thumb = episode.posterURL {
                                            AsyncImage(url: thumb) { phase in
                                                if case .success(let image) = phase {
                                                    image.resizable().scaledToFill()
                                                } else {
                                                    Image(systemName: "play.fill")
                                                        .font(.system(size: 28))
                                                        .foregroundColor(.white.opacity(0.45))
                                                }
                                            }
                                            .frame(width: 200, height: 112)
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        } else {
                                            Image(systemName: "play.fill")
                                                .font(.system(size: 28))
                                                .foregroundColor(.white.opacity(0.45))
                                        }
                                    }

                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 10) {
                                            Text("S\(String(format: "%02d", episode.season)) · E\(String(format: "%02d", episode.episode))")
                                                .font(.system(size: 18, weight: .bold, design: .monospaced))
                                                .foregroundColor(.white.opacity(0.72))
                                            if let duration = episode.duration, !duration.isEmpty {
                                                Text(duration)
                                                    .font(.system(size: 17))
                                                    .foregroundColor(.white.opacity(0.55))
                                            }
                                        }
                                        Text(episode.title)
                                            .font(.system(size: 23, weight: .semibold))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                        if let plot = episode.plot, !plot.isEmpty {
                                            Text(plot)
                                                .font(.system(size: 18))
                                                .foregroundColor(.white.opacity(0.70))
                                                .lineLimit(2)
                                        }
                                    }

                                    Spacer(minLength: 12)

                                    Image(systemName: "play.circle.fill")
                                        .font(.system(size: 36))
                                        .foregroundColor(.white.opacity(0.85))
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(cardSurfaceFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(IPTVFocusOutline(shape: RoundedRectangle(cornerRadius: 16, style: .continuous)))
                            }
                            .buttonStyle(PosterCardButtonStyle())
                            .focused($focusedEpisodeID, equals: episode.id)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                }
                .scrollClipDisabled(false)
                .clipped()
                .focusSection()
            }
        }
        .onAppear {
            moveInitialDetailFocus()
        }
        .onChange(of: visibleEpisodes.first?.id) { _, _ in
            if pendingInitialEpisodeFocus {
                moveInitialDetailFocus()
            }
        }
        .overlay {
            if isResolvingPlayback {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    ProgressView().scaleEffect(1.25).tint(.white)
                }
            }
        }
        .onExitCommand(perform: onBack)
    }

    private func moveInitialDetailFocus() {
        Task { @MainActor in
            await Task.yield()
            await Task.yield()
            if let firstEpisodeID = visibleEpisodes.first?.id {
                pendingInitialEpisodeFocus = false
                focusedEpisodeID = firstEpisodeID
            } else {
                backButtonFocused = true
            }
        }
    }
}

private struct IPTVVODCategoryPillsRow: View {
    let categories: [String]
    let selectedCategory: String
    let allCategoriesID: String
    let hiddenGroupIDs: Set<String>
    let customNames: [String: String]
    let hasHiddenCategories: Bool
    let showingHiddenCategories: Bool
    let onSelect: (String) -> Void
    let onMove: (String, Int) -> Void
    let onSetHidden: (Bool, String) -> Void
    let onBeginRename: (String) -> Void
    let onToggleShowingHidden: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(Array(categories.enumerated()), id: \.element) { index, category in
                    let isSelected = selectedCategory == category
                    let isAll = category == allCategoriesID
                    let isHidden = !isAll && hiddenGroupIDs.contains(category)
                    let label = isAll
                        ? L10n.string("action_all", fallback: "All")
                        : (customNames[category] ?? category)
                    Button {
                        if isHidden {
                            onSetHidden(false, category)
                        } else {
                            onSelect(category)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isHidden {
                                Image(systemName: "eye.slash")
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            Text(label)
                                .font(.system(size: 20, weight: isSelected ? .bold : .medium))
                        }
                        .foregroundColor(isSelected ? .black : (isHidden ? .white.opacity(0.65) : .white))
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.white : Color.white.opacity(isHidden ? 0.06 : 0.12))
                        )
                        .overlay(IPTVFocusOutline(
                            shape: Capsule(),
                            color: isSelected ? Color.black.opacity(0.8) : nil
                        ))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .contextMenu {
                        if !isAll {
                            let firstNonAllIndex = categories.first == allCategoriesID ? 1 : 0
                            Button(L10n.string("iptv_move_left", fallback: "Move left"), systemImage: "arrow.left") {
                                onMove(category, -1)
                            }
                            .disabled(index <= firstNonAllIndex)

                            Button(L10n.string("iptv_move_right", fallback: "Move right"), systemImage: "arrow.right") {
                                onMove(category, 1)
                            }
                            .disabled(index >= categories.count - 1)

                            Button(
                                isHidden
                                    ? L10n.string("iptv_show_category", fallback: "Show category")
                                    : L10n.string("iptv_hide_category", fallback: "Hide category"),
                                systemImage: isHidden ? "eye" : "eye.slash"
                            ) {
                                onSetHidden(!isHidden, category)
                            }

                            Button(L10n.string("iptv_rename", fallback: "Rename"), systemImage: "pencil") {
                                onBeginRename(category)
                            }
                        }
                    }
                }

                if hasHiddenCategories {
                    Button(action: onToggleShowingHidden) {
                        Label(
                            showingHiddenCategories
                                ? L10n.string("iptv_hide_hidden_categories", fallback: "Hide hidden")
                                : L10n.string("iptv_show_hidden_categories", fallback: "Show hidden"),
                            systemImage: showingHiddenCategories ? "eye.slash" : "eye"
                        )
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white.opacity(0.86))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                        .overlay(IPTVFocusOutline(shape: Capsule()))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                }
            }
            .padding(.vertical, 2)
        }
        .frame(height: 56)
    }
}

private struct IPTVVODCategoryManagerSheet: View {
    let kind: IPTVVODKind
    let categories: [String]
    let preferences: IPTVCategoryPreferences
    let onToggleHidden: (String) -> Void
    let onMove: (String, Int) -> Void
    let onRename: (String) -> Void
    let onShowAll: () -> Void
    let onHideAll: () -> Void
    let onClose: () -> Void

    @FocusState private var closeFocused: Bool

    var body: some View {
        ZStack {
            Color(red: 0.08, green: 0.09, blue: 0.14).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(kind == .movie
                            ? L10n.string("iptv_vod_manage_movie_categories", fallback: "Customize Movie Categories")
                            : L10n.string("iptv_vod_manage_series_categories", fallback: "Customize Series Categories"))
                            .font(.system(size: 32, weight: .bold))
                            .foregroundColor(.white)
                        Text(L10n.string("iptv_vod_manage_categories_subtitle", fallback: "Choose which categories are shown, reorder them, or rename them."))
                            .font(.system(size: 19))
                            .foregroundColor(.white.opacity(0.68))
                    }

                    Spacer()

                    IPTVDialogButton(title: L10n.string("iptv_show_all", fallback: "Show all"), isPrimary: false, action: onShowAll)
                    IPTVDialogButton(title: L10n.string("iptv_hide_all", fallback: "Hide all"), isPrimary: false, action: onHideAll)
                    IPTVDialogButton(title: L10n.string("action_done", fallback: "Done"), isPrimary: true, action: onClose)
                        .focused($closeFocused)
                }

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 10) {
                        ForEach(Array(categories.enumerated()), id: \.element) { index, category in
                            let isHidden = preferences.hiddenGroupIDs.contains(category)
                            let displayName = preferences.customNames[category] ?? category
                            HStack(spacing: 14) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(displayName)
                                        .font(.system(size: 21, weight: .semibold))
                                        .foregroundColor(isHidden ? .white.opacity(0.45) : .white)
                                        .lineLimit(1)
                                    if displayName != category {
                                        Text(category)
                                            .font(.system(size: 15))
                                            .foregroundColor(.white.opacity(0.5))
                                            .lineLimit(1)
                                    }
                                }

                                Spacer()

                                IPTVCircleActionButton(
                                    systemImage: "chevron.up",
                                    disabled: index == 0,
                                    accessibilityLabelText: L10n.string("iptv_move_up", fallback: "Move up")
                                ) {
                                    onMove(category, -1)
                                }

                                IPTVCircleActionButton(
                                    systemImage: "chevron.down",
                                    disabled: index >= categories.count - 1,
                                    accessibilityLabelText: L10n.string("iptv_move_down", fallback: "Move down")
                                ) {
                                    onMove(category, 1)
                                }

                                IPTVCircleActionButton(
                                    systemImage: "pencil",
                                    disabled: false,
                                    accessibilityLabelText: L10n.string("iptv_edit", fallback: "Edit")
                                ) {
                                    onRename(category)
                                }

                                Button {
                                    onToggleHidden(category)
                                } label: {
                                    Label(
                                        isHidden
                                            ? L10n.string("iptv_hidden", fallback: "Hidden")
                                            : L10n.string("iptv_visible", fallback: "Shown"),
                                        systemImage: isHidden ? "eye.slash" : "eye"
                                    )
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundColor(isHidden ? .white.opacity(0.65) : .black)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 10)
                                    .background(
                                        Capsule().fill(isHidden ? Color.white.opacity(0.12) : Color.white)
                                    )
                                    .overlay(IPTVFocusOutline(shape: Capsule(), color: isHidden ? nil : Color.black.opacity(0.8)))
                                }
                                .buttonStyle(PosterCardButtonStyle())
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.07)))
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(44)
        }
        .onAppear {
            closeFocused = true
        }
    }
}
