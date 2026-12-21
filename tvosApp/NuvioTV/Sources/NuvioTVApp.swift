//
//  NuvioTVApp.swift
//  NuvioTV
//
//  Main SwiftUI app entry point with Master view coordinator
//

import SwiftUI
import Combine
import Foundation
import UIKit
import ImageIO
import OSLog
import Darwin
#if canImport(AetherEngine)
import AetherEngine
#endif

@main
struct NuvioTVApp: App {
    init() {
        NuvioBranding.migrateAppIconIfNeeded()
        TVHomeDebugTrace.enabled = ProcessInfo.processInfo.arguments.contains("-TVHomeDebugTrace")
        let totalRam = ProcessInfo.processInfo.physicalMemory
        let isLegacyDevice = totalRam <= 2_500_000_000 // <= 2.5 GB (Apple TV HD)
        let memCapacity = isLegacyDevice ? (12 * 1024 * 1024) : (32 * 1024 * 1024)
        let diskCapacity = isLegacyDevice ? (60 * 1024 * 1024) : (150 * 1024 * 1024)
        URLCache.shared.memoryCapacity = memCapacity
        URLCache.shared.diskCapacity = diskCapacity
        TopShelfRatingsBridge.install()
        TopShelfAniListBridge.install()
        // Fonts added in Settings → Subtitles → Custom Fonts, registered for this app.
        SubtitleFontLibrary.prepareAtLaunch()
        // Before launch finishes, as BGTaskScheduler requires.
        TopShelfBackgroundRefresh.register()
        // A deleted profile's IPTV sources that Keychain refused to delete earlier.
        Task.detached(priority: .utility) { IPTVSourceStore.retryPendingRemovals() }
        let payloadMigrationKey = "nuvio.tv.migrations.largePayloadPreferences.v1"
        if !UserDefaults.standard.bool(forKey: payloadMigrationKey) {
            Task.detached(priority: .utility) {
                if HomeCatalogPayloadStore.migrateAllKnownPreferences() {
                    LargePayloadStore.purgeAllKnownPreferences()
                    UserDefaults.standard.set(true, forKey: SettingsKey.smoothFocus)
                    UserDefaults.standard.set(true, forKey: payloadMigrationKey)
                }
            }
        }

        #if canImport(AetherEngine)
        // Schedule AetherEngine prewarming on its required main actor before
        // player appearance.
        Task(priority: .utility) { @MainActor in
            _ = try? AetherEngine()
        }
        if ProfileSettings.current.bool(forKey: SettingsKey.preferDualLayerDolbyVision) {
            Task(priority: .utility) {
                await AetherEngine.prewarmDualLayerDolbyVision()
            }
        }
        #endif
    }

    /// Injected here rather than in ContentView's long modifier chain.
    @StateObject private var atvloadlyService = AtvloadlyService()

    var body: some Scene {
        WindowGroup {
            // When the app only hosts unit tests, keep Home off screen: it reloads
            // add-on rows (fetching their manifests) whenever tests change add-on
            // settings, which skews tests that count those requests.
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                Color.black
            } else {
                // CS3Bridge: while a CloudStream extension is prepared, its progress and nothing else.
                CS3BusyGate {
                    ContentView()
                        .environmentObject(atvloadlyService)
                        .overlay { CardDisintegrationOverlay() }
                }
                .overlay { LaunchSplashOverlay() }
            }
        }
    }
}

/// Temporary Home performance tracing. Enabled by default in DEBUG so console
/// output shows main-thread stalls, or via `-TVHomeDebugTrace` argument.
enum TVHomeDebugTrace {
    static var enabled = false
    private static let logger = Logger(
        subsystem: "com.pyksel.nuviotvos",
        category: "TVTrace"
    )

    struct Breadcrumb: Sendable {
        let timestamp: UInt64
        let message: String
        let isMainThread: Bool
    }

    private static var breadcrumbLock = os_unfair_lock_s()
    private static var breadcrumbs: [Breadcrumb] = []
    private static let maxBreadcrumbs = 40

    static func now() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    static func elapsedMilliseconds(since start: UInt64) -> String {
        String(format: "%.1f", Double(now() - start) / 1_000_000)
    }

    static func beginHomeOperation(_ name: String) -> UInt64? {
#if NUVIO_SIDEBAR_WATCHDOG
        TVSidebarWatchdog.shared.beginHomeOperation(name)
#else
        nil
#endif
    }

    static func endHomeOperation(_ token: UInt64?) {
#if NUVIO_SIDEBAR_WATCHDOG
        TVSidebarWatchdog.shared.endHomeOperation(token)
#endif
    }

    static func recordHomeBodyEvaluation() {
#if NUVIO_SIDEBAR_WATCHDOG
        TVSidebarWatchdog.shared.recordBodyEvaluation(view: "Home")
#endif
    }

    static func recordTabsBodyEvaluation() {
#if NUVIO_SIDEBAR_WATCHDOG
        TVSidebarWatchdog.shared.recordBodyEvaluation(view: "Tabs")
#endif
    }

    static func sampleViewChanges(_ view: String, printChanges: () -> Void) {
#if NUVIO_SIDEBAR_WATCHDOG
        if TVSidebarWatchdog.shared.shouldSampleViewChanges(view) { printChanges() }
#endif
    }

    static func measureHomeOperation<T>(_ name: String, block: () -> T) -> T {
#if NUVIO_SIDEBAR_WATCHDOG
        return TVSidebarWatchdog.shared.measureHomeOperation(name, block)
#else
        return block()
#endif
    }

    static func breadcrumb(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let text = message()
        let isMain = Thread.isMainThread
        let item = Breadcrumb(timestamp: now(), message: text, isMainThread: isMain)
        os_unfair_lock_lock(&breadcrumbLock)
        breadcrumbs.append(item)
        if breadcrumbs.count > maxBreadcrumbs {
            breadcrumbs.removeFirst(breadcrumbs.count - maxBreadcrumbs)
        }
        os_unfair_lock_unlock(&breadcrumbLock)
    }

    static func recentBreadcrumbs(count: Int = 15) -> [String] {
        os_unfair_lock_lock(&breadcrumbLock)
        let copy = breadcrumbs
        os_unfair_lock_unlock(&breadcrumbLock)
        let current = now()
        return copy.suffix(count).map { b in
            let ageMs = String(format: "%.1f", Double(current - b.timestamp) / 1_000_000)
            let thread = b.isMainThread ? "Main" : "BG"
            return "[\(ageMs)ms ago][\(thread)] \(b.message)"
        }
    }

    static func log(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let text = message()
        breadcrumb(text)
        print("[TVTrace] \(text)")
        logger.notice("\(text, privacy: .public)")
    }

    @discardableResult
    static func measure<T>(_ label: @autoclosure () -> String, thresholdMs: Double = 15.0, block: () throws -> T) rethrows -> T {
#if NUVIO_SIDEBAR_WATCHDOG
        let measuredLabel = label()
        let operation = TVSidebarWatchdog.shared.beginMeasuredHomeOperation(measuredLabel)
        defer { TVSidebarWatchdog.shared.endHomeOperation(operation) }
        guard enabled else { return try block() }
        let text = measuredLabel
#else
        guard enabled else { return try block() }
        let text = label()
#endif
        breadcrumb("\(text) begin")
        let start = now()
        defer {
            let elapsedMs = Double(now() - start) / 1_000_000
            breadcrumb("\(text) end (\(String(format: "%.1f", elapsedMs))ms)")
            if elapsedMs >= thresholdMs {
                log("⚠️ [SLOW_OP] \(text) took \(String(format: "%.1f", elapsedMs))ms (threshold \(thresholdMs)ms)")
            }
        }
        return try block()
    }

    @discardableResult
    static func measureAsync<T>(_ label: @autoclosure () -> String, thresholdMs: Double = 20.0, block: () async throws -> T) async rethrows -> T {
        guard enabled else { return try await block() }
        let text = label()
        breadcrumb("\(text) begin")
        let start = now()
        defer {
            let elapsedMs = Double(now() - start) / 1_000_000
            breadcrumb("\(text) end (\(String(format: "%.1f", elapsedMs))ms)")
            if elapsedMs >= thresholdMs {
                log("⚠️ [SLOW_OP_ASYNC] \(text) took \(String(format: "%.1f", elapsedMs))ms")
            }
        }
        return try await block()
    }

    // MARK: - Main Thread Stall Watchdog
    private static var isWatchdogRunning = false
    private static let watchdogQueue = DispatchQueue(label: "com.nuvio.stallWatchdog", qos: .userInteractive)
    private static var watchdogTimer: DispatchSourceTimer?
    private static var pingDispatchedTime: UInt64 = 0
    private static var isPingInFlight = false
    private static var isStallActive = false
    private static var stallStartTime: UInt64 = 0
    private static var heartbeatTicks: UInt64 = 0

    static func startWatchdogIfNeeded() {
        guard enabled else { return }
        watchdogQueue.sync {
            guard !isWatchdogRunning else { return }
            isWatchdogRunning = true

            #if canImport(UIKit)
            NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
                queue: nil
            ) { _ in
                let report = TVMemoryDiagnostic.detailedReport(label: "SYSTEM_MEMORY_WARNING")
                print("[TVTrace] ⚠️🚨 \(report)")
                logger.fault("⚠️🚨 [SYSTEM_MEMORY_WARNING] Low memory warning received from OS!\n\(report, privacy: .public)")
            }
            #endif

            let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
            timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(25))
            timer.setEventHandler {
                let current = now()
                heartbeatTicks &+= 1

                // Every ~5 seconds (200 * 25ms = 5000ms), log periodic RAM heartbeat breadcrumb
                if heartbeatTicks % 200 == 0 {
                    let pulse = TVMemoryDiagnostic.summaryPulse()
                    breadcrumb("[RAM] \(pulse)")
                }

                if isPingInFlight {
                    let elapsedMs = Double(current - pingDispatchedTime) / 1_000_000
                    if elapsedMs >= 250.0 {
                        if !isStallActive {
                            isStallActive = true
                            stallStartTime = pingDispatchedTime
                            let memReport = TVMemoryDiagnostic.detailedReport(label: "MAIN_THREAD_STALL_START")
                            let crumbs = recentBreadcrumbs(count: 12)
                            var lines = [
                                "🚨🚨🚨 [MAIN_THREAD_STALL_START] Main thread frozen for \(String(format: "%.1f", elapsedMs))ms!",
                                memReport,
                                "🚨 Recent breadcrumbs leading up to freeze:"
                            ]
                            for (idx, crumb) in crumbs.enumerated() {
                                lines.append("  (\(idx + 1)) \(crumb)")
                            }
                            let fullText = lines.map { "[TVTrace] \($0)" }.joined(separator: "\n")
                            print(fullText)
                            logger.fault("🚨 [MAIN_THREAD_STALL_START] Main thread frozen for \(String(format: "%.1f", elapsedMs))ms!\n\(memReport, privacy: .public)")
                        }
                    }
                } else {
                    isPingInFlight = true
                    pingDispatchedTime = current
                    DispatchQueue.main.async {
                        let mainNow = now()
                        watchdogQueue.async {
                            if isStallActive {
                                let totalStallMs = Double(mainNow - stallStartTime) / 1_000_000
                                let memPulse = TVMemoryDiagnostic.summaryPulse()
                                let message = "✅ [MAIN_THREAD_STALL_RESOLVED] Main thread UNBLOCKED after \(String(format: "%.1f", totalStallMs))ms total freeze! [\(memPulse)]"
                                print("[TVTrace] \(message)")
                                logger.notice("\(message, privacy: .public)")
                                isStallActive = false
                            }
                            isPingInFlight = false
                        }
                    }
                }
            }
            watchdogTimer = timer
            timer.resume()
            print("[TVTrace] Main thread watchdog started (interval: 25ms, threshold: 250ms)")
            logger.notice("Main thread watchdog started (interval: 25ms, threshold: 250ms)")
        }
    }
}

/// A collection folder routes to the Home engine (hero + catalog rows) only for
/// focused-hero or cinematic folders — matching the old browser's rows path.
/// Everything else (tabbed grid, plain rows without a hero) keeps the grid
/// browser. File-scope so both `ContentView` and `TVMainTabView` can route by it.
func collectionFolderUsesHomeEngine(_ folder: TVCollectionFolderItem) -> Bool {
    // Read from the active profile's store (the same one every @AppStorage inherits
    // via .defaultAppStorage); UserDefaults.standard here always missed the
    // per-profile homeLayout and fell back to "Modern", mis-routing Grid-View
    // folders to the hero Home engine instead of the CFBV poster grid.
    let homeLayout = ProfileSettings.current.string(forKey: SettingsKey.homeLayout) ?? "Modern"
    let usesRows = folder.viewMode.usesCatalogRows(homeLayout: homeLayout)
    let cinematic = usesRows && ["STREAMING_SERVICE", "STUDIO_FRANCHISE"].contains(
        folder.presentationStyle?.uppercased() ?? ""
    )
    return folder.showsFocusedHero(homeLayout: homeLayout) || cinematic
}

enum CollectionDestinationRoute {
    case transient(CollectionHomeDestination)
    case configured(CollectionHomeDestination)
}

func collectionDestinationRoute(
    for id: CollectionHomeID,
    transient: [CollectionHomeDestination],
    configured: [CollectionHomeDestination]
) -> CollectionDestinationRoute? {
    if let destination = transient.first(where: { $0.id == id }) {
        return .transient(destination)
    }
    if let destination = configured.first(where: { $0.id == id }) {
        return .configured(destination)
    }
    return nil
}

enum TVScreen: Equatable, CustomStringConvertible {
    case login
    case profileSelection
    case main
    case details(id: String, type: String)
    case player(url: URL, meta: NuvioMeta, subtitle: String, httpHeaders: [String: String], externalSubtitles: [NuvioSubtitle], resumeFrom: Double?)
    case cloudLibrary
    /// All titles from a production company or network.
    case productionBrowse(MetaCompany)
    /// Movies and series associated with a TMDB person.
    case personBrowse(TmdbPersonMetadata)
    /// Full-screen multi-stream Live TV workspace.
    case liveMultiview(UUID)

    var description: String {
        switch self {
        case .login: return "login"
        case .profileSelection: return "profileSelection"
        case .main: return "main"
        case let .details(id, type): return "details(\(id), \(type))"
        case let .player(_, meta, _, _, _, _): return "player(\(meta.id), \(meta.name))"
        case .cloudLibrary: return "cloudLibrary"
        case let .productionBrowse(company): return "productionBrowse(\(company.name))"
        case let .personBrowse(person): return "personBrowse(\(person.name))"
        case let .liveMultiview(id): return "liveMultiview(\(id.uuidString))"
        }
    }

    var isPlayer: Bool {
        if case .player = self { return true }
        return false
    }
}

public enum PlaybackOrigin {
    case main
    case details
    case cloudLibrary
    case liveTV
}

/// The launch prompt of Settings → Continue Watching → Resume prompt on
/// launch. It draws nothing itself: it waits for the profile's Home to be
/// ready and presents the prompt.
struct ResumePromptHost: View {
    @Binding var item: ContinueWatchingItem?
    let isPreparingProfile: Bool
    let onProfileReady: () -> Void
    let onResume: (ContinueWatchingItem) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onChange(of: isPreparingProfile) { _, _ in
                onProfileReady()
            }
            .alert(
                L10n.string("tvos_resume_prompt_title", fallback: "Continue watching?"),
                isPresented: Binding(
                    get: { item != nil },
                    set: { if !$0 { item = nil } }
                ),
                presenting: item
            ) { item in
                Button(L10n.string("resume_prompt_action", fallback: "Resume")) {
                    onResume(item)
                }
                Button(L10n.string("action_cancel", fallback: "Cancel"), role: .cancel) {}
            } message: { item in
                Text([item.meta.name, item.episodeLabel].compactMap { $0 }.joined(separator: " · "))
            }
    }
}

private enum DetailsReturnDestination {
    case main
}

enum TVTab: Hashable, Identifiable, CaseIterable {
    case profile, home, party, search, library, calendar, settings, liveTV, surprise
    case collection(CollectionHomeID)

    static var allCases: [Self] {
        var tabs: [Self] = [.home]
        if isWatchPartyEnabled { tabs.append(.party) }
        tabs += [.search, .library]
        if ProfileSettings.current.bool(forKey: SettingsKey.nativeIPTVEnabled) { tabs.append(.liveTV) }
        if isCalendarEnabled { tabs.append(.calendar) }
        if ProfileSettings.current.bool(forKey: SettingsKey.showSurpriseMeTab) { tabs.append(.surprise) }
        tabs.append(.settings)
        return tabs
    }

    /// Settings → Appearance → Sidebar → Calendar (on unless turned off).
    static var isCalendarEnabled: Bool {
        ProfileSettings.current.object(forKey: SettingsKey.showCalendarTab) as? Bool ?? true
    }

    /// Settings → Appearance → Sidebar → Watch Party (on unless turned off).
    static var isWatchPartyEnabled: Bool {
        WatchPartyConfiguration.isEnabled
            && (ProfileSettings.current.object(forKey: SettingsKey.showWatchPartyTab) as? Bool ?? true)
    }
    var id: String { rawValue }
    var rawValue: String {
        switch self {
        case .profile: return "Profile"
        case .home: return "Home"
        case .search: return "Search"
        case .library: return "Library"
        case .calendar: return "Calendar"
        case .settings: return "Settings"
        case .party: return "Watch Party"
        case .liveTV: return "Live TV"
        case .surprise: return "Surprise Me"
        case .collection(let id): return "Collection:\(id.key)"
        }
    }
    var title: String {
        switch self {
        case .profile: return L10n.string("settings_profiles", fallback: "Profile")
        case .home: return L10n.string("nav_home", fallback: "Home")
        case .search: return L10n.string("nav_search", fallback: "Search")
        case .library: return L10n.string("nav_library", fallback: "Library")
        case .calendar: return L10n.string("nav_calendar", fallback: "Calendar")
        case .settings: return L10n.string("nav_settings", fallback: "Settings")
        case .party: return L10n.string("nav_watch_party", fallback: "Watch Party")
        case .liveTV: return L10n.string("nav_live_tv", fallback: "Live TV")
        case .surprise: return L10n.string("nav_surprise_me", fallback: "Surprise Me")
        case .collection: return L10n.string("tmdb_collections_title", fallback: "Collections")
        }
    }
    var symbol: String {
        switch self {
        case .profile: return "person.crop.circle"
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .library: return "rectangle.stack"
        case .calendar: return "calendar"
        case .settings: return "gearshape"
        case .party: return "person.2.fill"
        case .liveTV: return "tv"
        case .surprise: return "dice"
        case .collection: return "rectangle.stack.fill"
        }
    }
}

/// Main content view - entry point for the app with screen routing
struct DetailsNavigationEntry {
    let id: String
    let type: String
    let libraryWatchedContext: LibraryWatchedContext?
    let focusTarget: DetailsFocusTarget?
    let relatedItemsSnapshot: DetailsRelatedItemsSnapshot?

    init(
        id: String,
        type: String,
        libraryWatchedContext: LibraryWatchedContext?,
        focusTarget: DetailsFocusTarget? = nil,
        relatedItemsSnapshot: DetailsRelatedItemsSnapshot? = nil
    ) {
        self.id = id
        self.type = type
        self.libraryWatchedContext = libraryWatchedContext
        self.focusTarget = focusTarget
        self.relatedItemsSnapshot = relatedItemsSnapshot
    }
}

enum DetailsFocusTargetKind: Hashable {
    case moreLikeThis
    case collection
    case cast
    case network
    case production
}

struct DetailsFocusTarget: Hashable {
    let kind: DetailsFocusTargetKind
    let itemID: String
}

struct DetailsRelatedItemsSnapshot {
    let parentID: String
    let parentType: String
    let items: [RelatedTitle]
    let people: [TmdbPersonMetadata]
    let peopleAreFallback: Bool
    let companies: [MetaCompany]
    let simklRatings: SimklTitleRatings?
    let collection: TmdbMovieCollection?
    let profileID: String?
    let source: String
    let language: String
    let aniListLanguage: String
    let relatedSectionEnabled: Bool
    let tmdbMoreLikeThisEnabled: Bool
    let tmdbConfigurationIdentity: String
    let traktAccountBindingID: String?
    let traktAuthenticated: Bool
    let simklConfigured: Bool

    @MainActor
    static func capture(
        parentID: String,
        parentType: String,
        focusTarget: DetailsFocusTarget,
        items: [RelatedTitle],
        people: [TmdbPersonMetadata],
        peopleAreFallback: Bool = false,
        companies: [MetaCompany] = [],
        simklRatings: SimklTitleRatings?,
        collection: TmdbMovieCollection? = nil
    ) -> DetailsRelatedItemsSnapshot? {
        let isKnown: Bool
        switch focusTarget.kind {
        case .moreLikeThis, .collection:
            isKnown = items.contains(where: { $0.id == focusTarget.itemID })
        case .cast:
            isKnown = people.contains(where: { $0.id == focusTarget.itemID })
        case .network, .production:
            isKnown = companies.contains(where: { $0.id == focusTarget.itemID })
        }
        guard isKnown else { return nil }
        return DetailsRelatedItemsSnapshot(
            parentID: parentID,
            parentType: parentType,
            items: items,
            people: people,
            peopleAreFallback: peopleAreFallback,
            companies: companies,
            simklRatings: simklRatings,
            collection: collection,
            profileID: ProfileSettings.activeProfileID,
            source: TraktSettingsStore.moreLikeThisSource.rawValue,
            language: TmdbDetailsService.preferredLanguage,
            aniListLanguage: AniListSettings.titleLanguage.rawValue,
            relatedSectionEnabled: TVDetailsSectionOrder.isSectionEnabled(.related),
            tmdbMoreLikeThisEnabled: TmdbDetailsService.useMoreLikeThis,
            tmdbConfigurationIdentity: TmdbDetailsService.trailerResolutionConfigurationIdentity,
            traktAccountBindingID: TraktAuthStore.accountBindingID(in: ProfileSettings.current),
            traktAuthenticated: TraktAuthStore.isAuthenticated,
            simklConfigured: SimklDetailsService.isConfigured
        )
    }

    @MainActor
    static func capture(
        parentID: String,
        parentType: String,
        selectedRelatedID: String,
        items: [RelatedTitle],
        people: [TmdbPersonMetadata],
        companies: [MetaCompany] = [],
        simklRatings: SimklTitleRatings?
    ) -> DetailsRelatedItemsSnapshot? {
        let focusTarget: DetailsFocusTarget
        if items.contains(where: { $0.id == selectedRelatedID }) {
            focusTarget = DetailsFocusTarget(kind: .moreLikeThis, itemID: selectedRelatedID)
        } else if people.contains(where: { $0.id == selectedRelatedID }) {
            focusTarget = DetailsFocusTarget(kind: .cast, itemID: selectedRelatedID)
        } else if let company = companies.first(where: { $0.id == selectedRelatedID }) {
            let kind: DetailsFocusTargetKind = company.kind == .network ? .network : .production
            focusTarget = DetailsFocusTarget(kind: kind, itemID: selectedRelatedID)
        } else {
            return nil
        }
        return capture(
            parentID: parentID,
            parentType: parentType,
            focusTarget: focusTarget,
            items: items,
            people: people,
            companies: companies,
            simklRatings: simklRatings
        )
    }

    @MainActor
    func isValid(for parentID: String, type parentType: String) -> Bool {
        self.parentID == parentID
            && self.parentType == parentType
            && profileID == ProfileSettings.activeProfileID
            && source == TraktSettingsStore.moreLikeThisSource.rawValue
            && language == TmdbDetailsService.preferredLanguage
            && aniListLanguage == AniListSettings.titleLanguage.rawValue
            && relatedSectionEnabled == TVDetailsSectionOrder.isSectionEnabled(.related)
            && tmdbMoreLikeThisEnabled == TmdbDetailsService.useMoreLikeThis
            && tmdbConfigurationIdentity == TmdbDetailsService.trailerResolutionConfigurationIdentity
            && traktAccountBindingID == TraktAuthStore.accountBindingID(in: ProfileSettings.current)
            && traktAuthenticated == TraktAuthStore.isAuthenticated
            && simklConfigured == SimklDetailsService.isConfigured
    }
}

@MainActor
struct DetailsNavigationContextTransition {
    let backStackEntry: DetailsNavigationEntry
    let activeLibraryWatchedContext: LibraryWatchedContext?

    static func pushingCurrentDetails(
        id: String,
        type: String,
        libraryWatchedContext: LibraryWatchedContext?,
        focusTarget: DetailsFocusTarget? = nil,
        relatedItemsSnapshot: DetailsRelatedItemsSnapshot? = nil
    ) -> DetailsNavigationContextTransition {
        DetailsNavigationContextTransition(
            backStackEntry: DetailsNavigationEntry(
                id: id,
                type: type,
                libraryWatchedContext: libraryWatchedContext,
                focusTarget: focusTarget,
                relatedItemsSnapshot: relatedItemsSnapshot
            ),
            activeLibraryWatchedContext: nil
        )
    }

    static func openingRelatedTitle(
        from entry: DetailsNavigationEntry
    ) -> DetailsNavigationContextTransition {
        DetailsNavigationContextTransition(
            backStackEntry: entry,
            activeLibraryWatchedContext: nil
        )
    }

    static func restoring(_ entry: DetailsNavigationEntry) -> LibraryWatchedContext? {
        entry.libraryWatchedContext
    }

    static func playbackContext(
        origin: PlaybackOrigin,
        currentLibraryWatchedContext: LibraryWatchedContext?
    ) -> LibraryWatchedContext? {
        switch origin {
        case .details: return currentLibraryWatchedContext
        case .main, .cloudLibrary, .liveTV: return nil
        }
    }
}

enum TopShelfContinueWatchingResumeSelection: Equatable {
    case resume(Double?)
    case openDetails

    private struct Candidate {
        let timestamp: Date
        let position: Double
        let isComplete: Bool
        let priority: Int
    }

    static func select(
        item: ContinueWatchingItem,
        remoteRecords: [WatchProgressRecord],
        localRecords: [WatchProgressRecord]
    ) -> Self {
        var candidates = [Candidate]()
        let itemKeys = Set(LastPlaybackStreamStore.candidateKeys(for: item.meta.id, meta: item.meta))

        if !item.isUpNextEntry,
           let candidate = makeCandidate(
               position: item.position,
               duration: item.duration,
               timestamp: item.lastWatchedAt,
               priority: 0
           ) {
            candidates.append(candidate)
        }

        for record in remoteRecords where matches(record, item: item, itemKeys: itemKeys) {
            guard !item.isUpNextEntry || record.lastWatchedAt >= item.lastWatchedAt else { continue }
            if let candidate = makeCandidate(
                position: record.position,
                duration: record.duration,
                timestamp: record.lastWatchedAt,
                priority: 1
            ) {
                candidates.append(candidate)
            }
        }

        for record in localRecords where matches(record, item: item, itemKeys: itemKeys) {
            guard !item.isUpNextEntry || record.lastWatchedAt >= item.lastWatchedAt else { continue }
            if let candidate = makeCandidate(
                position: record.position,
                duration: record.duration,
                timestamp: record.lastWatchedAt,
                priority: 2
            ) {
                candidates.append(candidate)
            }
        }

        guard let newest = candidates.max(by: { lhs, rhs in
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
            if lhs.isComplete != rhs.isComplete { return !lhs.isComplete && rhs.isComplete }
            return lhs.priority < rhs.priority
        }) else {
            return .resume(nil)
        }

        return newest.isComplete ? .openDetails : .resume(newest.position)
    }

    private static func makeCandidate(
        position: Double,
        duration: Double,
        timestamp: Date,
        priority: Int
    ) -> Candidate? {
        guard position.isFinite,
              position > 0,
              duration.isFinite,
              duration >= 0,
              timestamp.timeIntervalSince1970.isFinite else { return nil }

        let isComplete = duration > 0
            && position / duration >= WatchProgressLedger.completionFraction
        let resumePosition = duration > 0
            ? min(max(position, 0), max(duration - 5, 0))
            : max(0, position)
        return Candidate(
            timestamp: timestamp,
            position: resumePosition,
            isComplete: isComplete,
            priority: priority
        )
    }

    private static func matches(
        _ record: WatchProgressRecord,
        item: ContinueWatchingItem,
        itemKeys: Set<String>
    ) -> Bool {
        let recordKeys = Set(LastPlaybackStreamStore.candidateKeys(for: record.contentId))
        guard !itemKeys.isDisjoint(with: recordKeys), record.isSeries == item.meta.isSeries else { return false }

        if item.meta.isSeries {
            guard let episode = item.episodeNumbers else { return false }
            return record.season == episode.season && record.episode == episode.episode
        }
        return (record.season == nil || record.season == 0)
            && (record.episode == nil || record.episode == 0)
    }
}

struct ContentView: View {
    private enum ContinueWatchingResumePositionMode: Sendable {
        case currentItem
        case explicit(Double?)
    }

    private enum DetailsBackDestination {
        case details(DetailsNavigationEntry)
        case personBrowse(TmdbPersonMetadata)
    }

    private struct PartyDetailsDestination {
        let screen: TVScreen
        let tab: TVTab
        let backStack: [DetailsBackDestination]
        let returnDestination: DetailsReturnDestination
        let collectionContext: CollectionPlaybackContext?
        let libraryWatchedContext: LibraryWatchedContext?
    }

    private struct PartyDetailsOrigin {
        let context: WatchPartyPlaybackContext
        let media: WatchPartyMedia
        let destination: PartyDetailsDestination
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var activeScreen: TVScreen = .login
    @State private var playbackPartyID: UUID?
    @State private var playerSurfaceID = UUID()
    @State private var creatingParty = false
    @State private var choosingPartySource = false
    @State private var partyLaunchTask: Task<Void, Never>?
    @State private var partyLaunchID = UUID()
    @State private var partyDetailsOrigin: PartyDetailsOrigin?
    @State private var resolvedInitialScreen = false
    /// Settings > Look > Appearance > Nuvio Branding: the Nuvio sign-in and
    /// profile loading screens in place of the app's own.
    /// Not `@AppStorage`: that redraws the root on every UserDefaults write (see `StoredFlag`).
    @StateObject private var nuvioBrandingFlag = StoredFlag(NuvioBranding.key)
    private var nuvioBranding: Bool { nuvioBrandingFlag.value }
    /// `nil` until tvOS has actually backgrounded the app, so the initial
    /// `.active` callback is never treated as a resume.
    @State private var backgroundedAt: Date?
    @State private var backgroundedDuringPlayback = false
    private static let profileSelectionBackgroundGracePeriod: TimeInterval = 10 * 60
    // Holds the who's-watching screen back until the post-sign-in profile pull
    // lands, so freshly imported profile names show instead of local stubs.
    @State private var awaitingPostLoginSync = false
    @State private var enterMainAfterPostLoginSync = false
    /// Covers the switch to a freshly picked profile until its Home is built.
    ///
    /// Home re-points every profile-scoped store, reloads its catalogs and
    /// rebuilds Continue Watching when the profile changes. Rendering through
    /// that shows rows arriving one by one under a moving focus; the Android
    /// client instead holds a full-screen loader and reveals a finished Home,
    /// which is both calmer and easier to reason about.
    @State private var isPreparingProfile = false
    /// Settings → Continue Watching → Resume prompt on launch.
    @State private var didCheckResumePrompt = false
    @State private var resumePromptItem: ContinueWatchingItem?
    @State private var profileGateTask: Task<Void, Never>?
    @State private var profileGateLiftTask: Task<Void, Never>?
    @State private var profileGateStartedAt: Date?
    @State private var profileGateGeneration: UInt = 0
    @State private var profileGateReadinessIdentity: TVHomeContentIdentity?
    @State private var profileGateReadiness: TVProfileGateReadiness = .waiting(hasFocusableContent: false, targetSignature: nil)
    /// Every switch shows the cover for at least this long, even when the new
    /// profile's rows are already cached and come back instantly. A cover that
    /// appears only sometimes reads as a stutter; a switch that always takes the
    /// same short beat reads as the app doing something deliberate — which is
    /// how the Android client behaves, and why its switches feel settled.
    private static let profileGateMinimumDuration: TimeInterval = 1.2
    /// Watchdog for maximum profile loading time (capped at 3.0 seconds).
    private static let profileGateTimeout: TimeInterval = 3.0
    @State private var selectedTab: TVTab = .home
    /// Folders opened from Home (or drilled into) are pushed as transient
    /// sidebar tabs under Home instead of a full-screen overlay. The stack
    /// grows one entry per nested folder; Back pops the top.
    @State private var transientFolderStack: [CollectionHomeDestination] = []
    /// Series context for the current playback, captured at play time so the
    /// player can offer/auto-play the next episode. Empty for movies/trailers.
    @State private var playbackEpisodes: [NuvioVideo] = []
    @State private var partySourceNavigationRevision: UInt = 0
    @State private var playbackCurrentEpisode: NuvioVideo?
    @State private var playbackIsActionPlaybackSession = false
    @State private var playbackOrigin: PlaybackOrigin = .main
    @State private var playbackLiveProgrammes: [IPTVProgramme] = []
    @State private var activeMultiviewContext: IPTVMultiviewLaunchContext?
    @State private var playerDismissalHandoffGeneration: UInt = 0
    @State private var playerDismissalHandoffTarget: TVScreen?
    @State private var playbackLibraryWatchedContext: LibraryWatchedContext?
    @State private var playbackFilename: String?
    @State private var playbackSourceID: String?
    @State private var playbackVideoSize: Int64?
    @State private var playbackVideoHash: String?
    @State private var playbackCacheFileIdentity: PlaybackCacheFileIdentity?
    @State private var playbackStartupBenchmarkToken: UUID?
    @State private var continueWatchingStartupBenchmarkToken: UUID?
    @State private var playbackDidStart = false
    @State private var playbackCollectionContext: CollectionPlaybackContext?
    @State private var detailsCollectionContext: CollectionPlaybackContext?
    @State private var detailsLibraryWatchedContext: LibraryWatchedContext?
    @State private var reopenStreamPickerOnDetails = false
    @State private var reopenStreamPickerEpisode: NuvioVideo?
    @State private var reopenStreamPickerResumePosition: Double?
    /// Episode to select when Details opens from the calendar.
    @State private var detailsFocusEpisode: DetailsEpisodeFocus?
    /// Title whose liquid-glass quick-actions menu is showing (long-press on a
    /// card). Presented as an overlay over the tab view, like Details/Player.
    @State private var cardMenuMeta: NuvioMeta?
    /// Where Details opened from the quick-actions menu should return. Collection
    /// cards keep their browser in the navigation chain instead of falling Home.
    @State private var cardMenuReturnDestination: DetailsReturnDestination = .main
    /// Continue Watching entry whose quick-actions menu is showing. Held apart
    /// from `cardMenuMeta` because a resume card offers resume actions (play
    /// manually / restart / remove) rather than the generic title actions.
    @State private var continueWatchingMenuItem: ContinueWatchingItem?
    /// URL-less Continue Watching entries (for example synced progress or Next
    /// Up) resolve their stream in place instead of opening Details first.
    @State private var isResolvingContinueWatchingStream = false
    @State private var resolvingContinueWatchingItem: ContinueWatchingItem?
    @State private var continueWatchingLoadingMessage: String = L10n.string("player_searching_sources", fallback: "Searching sources…")
    @State private var continueWatchingPlaybackTask: Task<Void, Never>?
    @State private var isRefreshingTopShelfResumeProgress = false
    @State private var topShelfResumeRequestGeneration: UInt = 0
    @State private var pendingDeepLinkURL: URL?
    /// Details title to restore when leaving a production company browse.
    @State private var productionBrowseReturn: DetailsNavigationEntry?
    /// Screens visited within a Details flow. An empty stack returns to the
    /// destination recorded when the flow started.
    @State private var detailsBackStack: [DetailsBackDestination] = []
    /// One-shot recommendation focus request carried from a pushed title back
    /// to the parent Details route.
    @State private var pendingDetailsFocusRequest: DetailsNavigationEntry?
    @State private var nextDetailsPlaybackRequestID: UInt = 0
    @State private var pendingDetailsPlaybackRequestID: UInt?
    @State private var presentedAppNoticeDetails: AppNotice?
    @State private var appNoticeFocusRequestGeneration: UInt = 0
    /// Where the root Details screen should return. This is normally Home, but
    /// a title opened from a collection must return to that collection.
    @State private var detailsReturnDestination: DetailsReturnDestination = .main
    /// Going back from Details to Home, the step before Details fades out: Details is out of
    /// focus and Home catches up with what changed while it was covered, both still unseen.
    @State private var isLeavingDetailsForHome = false
    /// Bumped only after the Details view has actually left the hierarchy.
    /// Home uses this lifecycle signal to request focus at the first moment
    /// tvOS can accept it, instead of guessing with delayed timers.
    @State private var detailsDidDisappearGeneration: UInt = 0
    @State private var previousAuthState: AuthState? = nil
    @StateObject private var authManager = AuthManager()
    @StateObject private var watchPartyOwner = WatchPartyAppOwner()
    @StateObject private var profileViewModel = ProfileViewModel()
    @StateObject private var syncManager = NuvioSyncManager()
    // Both search screens are backed by their own view model. Only the one
    // picked by `SettingsKey.searchStyle` is rendered, but both are held here
    // so switching styles doesn't tear down and refetch the other's state.
    // They share the same recent-search storage key.
    @StateObject private var searchViewModel = SearchViewModel()
    @StateObject private var netflixSearchViewModel = NetflixSearchViewModel()
    @StateObject private var libraryViewModel = LibraryViewModel()
    @StateObject private var releaseUpdateService = ReleaseUpdateService()
    @EnvironmentObject private var atvloadlyService: AtvloadlyService
    @StateObject private var announcementService = AnnouncementService()
    // Owned here (not inside TVHomeView) so the Home catalog + focused card
    // survive the details/player push, which tears TVHomeView down. Returning
    // then restores the exact card instead of reloading and jumping to the top.
    @StateObject private var homeStore = TVHomeStore()

    var body: some View {
        ZStack {
            ProfileScopedRootBackground()

            // Settings → Continue Watching → Resume prompt on launch. Kept
            // out of the modifier chain below, which is as long as the
            // compiler will check.
            ResumePromptHost(
                item: $resumePromptItem,
                isPreparingProfile: isPreparingProfile,
                onProfileReady: checkResumePromptOnLaunch,
                onResume: { resumePlayback($0) }
            )

            switch activeScreen {
            case .login:
                // `.login` is also the value this state starts at, before
                // `onAppear` has read the restored session — so it must not put
                // the login screen on screen yet. `LoginView` auto-continues the
                // moment it appears for an already-authenticated user, and that
                // continuation is the *post-login* path: it re-ran the account
                // bootstrap and raised the "Syncing your account" gate on every
                // single relaunch, not just on a real sign-in.
                if resolvedInitialScreen {
                    let onLoginContinue: () -> Void = {
                        // Successful authentication owns the initial account pull.
                        // Profile selection remains a later, deliberate switch and
                        // is no longer needed to kick-start a missed bootstrap.
                        if authManager.isAuthenticated {
                            syncManager.beginPostLoginSync()
                        }
                        withAnimation(.easeInOut(duration: 0.28)) {
                            awaitingPostLoginSync = syncManager.isPullingAccountProfiles
                            activeScreen = .profileSelection
                        }
                    }

                    Group {
                        if nuvioBranding {
                            NuvioLoginView(auth: authManager, onContinue: onLoginContinue)
                        } else {
                            LoginView(auth: authManager, onContinue: onLoginContinue)
                        }
                    }
                    .transition(.opacity)
                } else {
                    // One frame at most: `onAppear` resolves the real screen
                    // immediately, and the root background is already drawn
                    // behind this.
                    Color.clear
                }

            case .profileSelection:
                if awaitingPostLoginSync && syncManager.isPullingAccountProfiles {
                    AccountSyncWaitView()
                        .transition(.opacity)
                } else {
                    UserProfileView(
                        viewModel: profileViewModel,
                        accountSyncError: syncManager.profileSyncError,
                        onRetryAccountSync: {
                            syncManager.retryInitialAccountPull()
                            awaitingPostLoginSync = syncManager.isPullingAccountProfiles
                        },
                        onProfileCreated: {
                            syncManager.syncProfilesAfterLocalEdit()
                        }
                    )
                        .transition(.opacity)
                        .onAppear {
                            // A failed owned bootstrap is recovered only through
                            // Retry, which re-arms the blocking gate. Do not start
                            // an ungated background pull behind the Guest card.
                            if syncManager.profileSyncError == nil {
                                syncManager.refreshProfilesForSelectionIfNeeded()
                            }
                        }
                        // Navigate only on an explicit pick. Listening to
                        // $activeProfile here would auto-enter a profile the
                        // moment the sync refreshes it mid-selection.
                        .onReceive(profileViewModel.profileChosen) { _ in
                            selectedTab = .home
                            beginProfileGate()
                            withAnimation(.easeInOut(duration: 0.28)) {
                                activeScreen = .main
                            }
                            resumePendingDeepLinkIfPossible()
                        }
                }

            case .main, .details, .player, .cloudLibrary, .productionBrowse, .personBrowse, .liveMultiview:
                // The tab view (Home included) stays mounted for the whole
                // session; Details and Player are presented as overlays on TOP
                // of it rather than replacing it. Returning therefore leaves
                // Home exactly as the user left it -- same scroll, same focused
                // card (tvOS focus memory) -- instead of rebuilding it from
                // scratch and snapping back to the first card.
                appContainer
                    .transition(.opacity)
            }

            // The adaptive tab sidebar is briefly expanded while its first
            // focus pass runs. Keep the full container covered while Home
            // loads so its loading/card default focus and native scroll state
            // can settle before the user sees it. This applies equally to an
            // automatic cold launch and a newly selected profile.
            // The launch splash stays until this cover has lifted, so the launch animation is
            // the only thing seen at launch (`LaunchSplashGate`).
            Color.clear
                .frame(width: 0, height: 0)
                .onChange(of: activeScreen == .main && isPreparingProfile, initial: true) { _, isPreparing in
                    LaunchSplashGate.shared.appIsPreparing = isPreparing
                }

            if isPreparingProfile {
                Group {
                    if nuvioBranding {
                        let profile = profileViewModel.activeProfile
                        ProfileLoadingSplash(
                            profile: profile,
                            profileColor: profile.map {
                                UserProfileView.profileColor(for: $0, in: profileViewModel.profiles)
                            } ?? Color(hex: "#1E88E5")
                        )
                    } else {
                        ZStack {
                            ProfileScopedRootBackground()
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(.white)
                                .scaleEffect(1.8)
                        }
                    }
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                // Cover Home immediately, even inside the animated profile
                // transition; fade only when its focus handoff is complete.
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
                .zIndex(999)
            }

            if let notice = visibleAppNotice {
                AppNoticeBanner(
                    notice: notice,
                    currentVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0",
                    accentColor: AppFocusOutline.color,
                    focusRequestGeneration: appNoticeFocusRequestGeneration,
                    isDetailsPresented: presentedAppNoticeDetails != nil,
                    onShowDetails: { presentedAppNoticeDetails = notice },
                    onDismiss: { dismissAppNotice(notice) },
                    onSkip: { skipAppNotice(notice) },
                    installAction: atvloadlyInstallAction(for: notice)
                )
                .id(notice.id)
                .padding(.trailing, 52)
                .padding(.bottom, 42)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(10)
            }

            AtvloadlyNoticeCountdownDriver(release: atvloadlyNoticeRelease)

            // A quick Back during a transition (nothing focused) stays in the app.
            RemoteBackGuard(allowsAppExit: !isOverlayPresented)
                .allowsHitTesting(false)
                .frame(width: 0, height: 0)
        }
        // The card settings, read once here for every card below (inside the
        // profile store that follows).
        .modifier(CardAppearanceProvider())
        // Resolve every @AppStorage in the app against the active profile's
        // settings suite, so each profile keeps its own theme, layout, playback
        // preferences, etc. Falls back to the shared store before a profile is picked.
        .defaultAppStorage(ProfileSettings.store(for: profileViewModel.activeProfile?.id))
        .environmentObject(releaseUpdateService)
        .environmentObject(announcementService)
        // Apply selected app language (locale + L10n catalog) and refresh UI on change.
        .appliesAppLocale()
        .onChange(of: profileViewModel.activeProfile?.id) { _, newID in
            cancelTopShelfResumeProgressRefresh()
            AppLocaleManager.shared.reloadFromProfileStore()
            AppFontManager.shared.reloadFromProfileStore()
            if newID != nil, activeScreen == .main {
                libraryViewModel.loadLibrary()
                Task { @MainActor in
                    await libraryViewModel.refreshSelectedLibrary()
                }
            }
        }
        // Backing out of the switch must not leave the cover behind.
        .onChange(of: isOnProfileSelection) { _, isSelecting in
            if isSelecting, isPreparingProfile {
                liftProfileGate()
            }
        }
        .onChange(of: selectedTab) { oldTab, tab in
            cancelTopShelfResumeProgressRefresh()
            partySourceNavigationRevision &+= 1
            // CloudStream searches stop once the search screen is left: nobody waits for them (CS3Bridge).
            if oldTab == .search, tab != .search { CS3Runtime.shared.stop([.search]) }
            if isPreparingProfile, tab != .home, tab != .profile {
                liftProfileGate(generation: profileGateGeneration)
            }
            // Leaving the browsing stack for any other tab clears it, so a
            // folder opened from Home doesn't linger in the sidebar. Selecting
            // one of the browsing tabs themselves keeps the stack.
            if !transientFolderStack.isEmpty,
               !transientFolderStack.contains(where: { .collection($0.id) == tab }) {
                transientFolderStack.removeAll()
            }
        }
        .onChange(of: activeScreen) { oldScreen, newScreen in
            if oldScreen != newScreen { cancelTopShelfResumeProgressRefresh() }
            TVHomeDebugTrace.log("app.activeScreen changed from \(oldScreen) to \(newScreen)")
            // A title opened from the search screen covers it: its CloudStream searches stop too.
            if oldScreen == .main, newScreen != .main, selectedTab == .search { CS3Runtime.shared.stop([.search]) }
            if oldScreen.isPlayer, !newScreen.isPlayer,
               let transitionID = watchPartyOwner.incomingMediaTransition?.id {
                watchPartyOwner.cancelIncomingMediaTransition(transitionID)
            }
            if oldScreen != newScreen, !newScreen.isPlayer, partyLaunchTask != nil {
                partyLaunchID = UUID(); partyLaunchTask?.cancel(); partyLaunchTask = nil
            }
            noteResumePromptScreenChange(from: oldScreen, to: newScreen)
        }
        .onChange(of: visibleAppNotice?.id) { _, noticeID in
            if noticeID != nil { appNoticeFocusRequestGeneration &+= 1 }
        }
        .overlay {
            if partyLaunchTask != nil {
                VStack(spacing: 24) {
                    ProgressView(L10n.string("party_preparing_room", fallback: "Preparing Watch Party…"))
                    Button(L10n.string("action_cancel", fallback: "Cancel")) {
                        partyLaunchID = UUID(); partyLaunchTask?.cancel(); partyLaunchTask = nil
                        creatingParty = false; choosingPartySource = false
                        selectedTab = .party; activeScreen = .main
                    }
                }
                .padding(50)
                .modifier(GlassOrMaterialBackground(shape: AppPanelStyle.shape(), material: .regularMaterial))
            }
        }
        .background(Color.black.ignoresSafeArea())
        // Safety net for the Menu button while an overlay is up. During the
        // overlay's insert animation focus is briefly in limbo (the tab view is
        // disabled, the overlay hasn't taken focus yet); a Menu press then finds
        // no `.onExitCommand` handler and tvOS quits the app. This root handler
        // catches those stray presses and dismisses the overlay instead. When
        // focus is settled inside Details/Player their own handler fires first,
        // so this only kicks in for the in-between frames.
        .onExitCommand(perform: visibleAppNotice != nil
            ? dismissVisibleAppNotice
            : (playerDismissalHandoffTarget == activeScreen
                ? ignorePlayerDismissalHandoffExit
                : (isOverlayPresented ? dismissOverlay : nil)))
        .sheet(item: $presentedAppNoticeDetails, onDismiss: {
            appNoticeFocusRequestGeneration &+= 1
        }) {
            AppNoticeDetailsSheet(notice: $0)
        }
        .onChange(of: watchPartyOwner.presentation?.id) { old, new in
            if old == nil, let new, activeScreen.isPlayer, playbackPartyID == nil {
                // InSight adopted the already-playing PlayerViewModel. Keep its view identity stable.
                playbackPartyID = new
            }
            if let old, old == playbackPartyID, new == nil {
                playbackPartyID = nil
                let keepPlayer = watchPartyOwner.consumePreservePlayerAfterRoomExit()
                if activeScreen.isPlayer, !keepPlayer {
                    activeScreen = .main; selectedTab = WatchPartyConfiguration.isEnabled ? .party : .home
                }
            }
        }
        .onChange(of: watchPartyOwner.incomingMediaTransition?.id) { _, transitionID in
            handleIncomingMediaTransitionChange(transitionID)
        }
        .onReceive(authManager.contextWillChange.merge(with: profileViewModel.contextWillChange)) { _ in
            partyDetailsOrigin = nil
            partyLaunchID = UUID()
            partyLaunchTask?.cancel(); partyLaunchTask = nil
            creatingParty = false; choosingPartySource = false
        }
        // Deep links, and "Find on AniList / MyAnimeList" from a card's long-press menu, in one
        // modifier: one more step in this chain is more than the type checker manages in time.
        .modifier(AnimeFindOpening(openURL: handleDeepLink, open: openFoundAnimeTitle))
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            watchPartyOwner.suspendForInactivity()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            watchPartyOwner.resumeAfterForeground()
        }
        .onAppear {
            Task { await releaseUpdateService.checkIfNeeded() }
            Task { await announcementService.checkIfNeeded() }
            startAIOStreamsAndPlugins()
            if WatchPartyConfiguration.isEnabled {
                watchPartyOwner.attach(authManager: authManager, profiles: profileViewModel)
            }
            syncManager.attach(authManager: authManager, profileViewModel: profileViewModel)
            ICloudSettingsSyncManager.shared.startForAppLaunch()
            setupPictureInPicture()
            resolveInitialScreenIfNeeded()
        }
        .onReceive(authManager.$authState.receive(on: RunLoop.main)) { state in
            let wasAuthenticated = previousAuthState?.isAuthenticated == true
            previousAuthState = state
            syncManager.authStateChanged(state)
            if wasAuthenticated, state == .signedOut, profileViewModel.activeProfile?.id != "guest" {
                profileViewModel.resetForSignedOut()
            }
        }
        .onReceive(syncManager.$isPullingAccountProfiles.receive(on: RunLoop.main)) { pulling in
            if !pulling, awaitingPostLoginSync {
                let shouldEnterMain = enterMainAfterPostLoginSync
                    && authManager.isAuthenticated
                    && syncManager.profileSyncError == nil
                    && profileViewModel.activeProfile?.id != "guest"
                    && profileViewModel.activeProfile?.isPinProtected != true
                withAnimation(.easeInOut(duration: 0.28)) {
                    awaitingPostLoginSync = false
                    enterMainAfterPostLoginSync = false
                    if shouldEnterMain {
                        beginProfileGate()
                        activeScreen = .main
                        resumePendingDeepLinkIfPossible()
                    }
                }
            }
        }
        .onReceive(profileViewModel.$activeProfile.receive(on: RunLoop.main)) { profile in
            syncManager.activeProfileChanged(profile)
            guard profile != nil else { return }
            SMBServerStore.shared.reload()
            JellyfinServerStore.shared.reload()
            PlexServerStore.shared.reload()
            PlexLibraryIndex.shared.reload()
            PlexCollectionStore.shared.reload()
            Task(priority: .utility) {
                await SMBSessionManager.shared.connectAll()
                await JellyfinSessionManager.shared.connectAll()
                await PlexSessionManager.shared.connectAll()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                watchPartyOwner.suspendForInactivity()
                backgroundedAt = Date()
                backgroundedDuringPlayback = isBuiltInPlaybackOpen
                syncManager.flushPendingPushes()
                TopShelfLibraryFeed.write()
                TopShelfBackgroundRefresh.schedule()
            case .active:
                TopShelfLibraryFeed.prefetchRemoteLibraryIfNeeded()
                if backgroundedAt != nil {
                    releaseUpdateService.beginForegroundSession()
                    announcementService.beginForegroundSession()
                    Task(priority: .utility) {
                        await JellyfinSessionManager.shared.handleForegroundSession()
                        await PlexSessionManager.shared.handleForegroundSession()
                    }
                    pluginsBecameActive()
                }
                Task { await releaseUpdateService.checkIfNeeded() }
                Task { await announcementService.checkIfNeeded() }
                syncManager.refreshAccountIfIdle()
                presentProfileSelectionAfterBackgroundIfNeeded()
                watchPartyOwner.resumeAfterForeground()
            default:
                break
            }
        }
    }

    /// Settings → Profile → Remember Last Profile and Choose Profile on Return.
    /// Settings saves them in the standard defaults; older builds saved them in
    /// the profile's. Kept out of ContentView's body, which is as long as the
    /// compiler will check.
    private static var remembersLastProfile: Bool {
        (UserDefaults.standard.object(forKey: SettingsKey.profileAutoSelectLast) as? Bool)
            ?? ProfileStartupSettings.remembersLastProfileFallback(in: ProfileSettings.current)
    }

    private static var requiresProfileSelectionOnEveryReturn: Bool {
        (UserDefaults.standard.object(forKey: SettingsKey.profileRequireSelectionAfterBackground) as? Bool)
            ?? ProfileStartupSettings.choosesOnReturnFallback(in: ProfileSettings.current)
    }

    /// Kept out of ContentView's body, which is already at the compiler's
    /// type-checking limit.
    private func resolveInitialScreenIfNeeded() {
        guard !resolvedInitialScreen else { return }
        resolvedInitialScreen = true
        // Skip the login gate if a session was restored or the user has
        // previously chosen to continue without an account.
        guard !authManager.shouldShowLoginGate else { return }
        // Auto-select-last-profile (Settings → Profile) skips the
        // who's-watching stop on launch; navigation is otherwise
        // driven only by an explicit pick via `profileChosen`.
        // Choose Profile on Return keeps the stop: tvOS often closes
        // Nuvio while it is in the background, so coming back is
        // often a fresh launch.
        // Every launch uses up the return an external player left.
        let fromExternalPlayer = ExternalPlayerReturn.consumeRecentReturn(
            profileID: profileViewModel.activeProfile?.id
        )
        let autoSelectLast = ProfileStartupSettings.opensLastProfileAtLaunch(
            remembers: Self.remembersLastProfile,
            choosesOnReturn: Self.requiresProfileSelectionOnEveryReturn,
            returnsFromExternalPlayer: fromExternalPlayer
        )
        // Signed in with the startup pull still running, so real
        // profiles are expected to land shortly and the local
        // placeholder must not be mistaken for the account.
        let awaitingRealProfiles = authManager.isAuthenticated
            && AuthConfig.isConfigured
            && syncManager.isPullingAccountProfiles
        if awaitingRealProfiles, hasOnlyLocalGuestPlaceholder {
            // Nothing real to show or enter yet — a restored Keychain
            // session can outlive missing/corrupt local profile data.
            // Gate that startup pull exactly like a fresh login instead
            // of auto-entering the local Guest.
            awaitingPostLoginSync = true
            enterMainAfterPostLoginSync = autoSelectLast
            activeScreen = .profileSelection
        } else if let activeProfile = profileViewModel.activeProfile,
                  ProfileStartupSettings.allowsLastProfileAtLaunch(
                      remembers: Self.remembersLastProfile,
                      choosesOnReturn: Self.requiresProfileSelectionOnEveryReturn,
                      returnsFromExternalPlayer: fromExternalPlayer,
                      pinProtected: activeProfile.isPinProtected
                  ),
                  !(awaitingRealProfiles && isGuestPlaceholder(activeProfile)) {
            beginProfileGate()
            activeScreen = .main
            resumePendingDeepLinkIfPossible()
        } else {
            // Profiles are already on disk, so the picker can be shown
            // right away and refreshes itself when the pull lands. This
            // is the ordinary cold launch: waiting behind the sync
            // screen every time taught nothing the picker didn't
            // already know.
            activeScreen = .profileSelection
        }
    }

    private var isBuiltInPlaybackOpen: Bool {
        switch activeScreen {
        case .player, .liveMultiview:
            return true
        default:
            return PictureInPictureManager.shared.isPictureInPictureActive
        }
    }

    /// Mirrors the cold-start profile decision when returning to the foreground
    /// (`ProfileStartupSettings.asksAfterBackground`). Choose Profile on Return
    /// asks every time, except on the first return after an external player.
    /// Remember Last Profile opens a profile without a PIN straight away, and
    /// one with a PIN on the first return after an external player, when
    /// built-in playback was open as Nuvio went to the background, or within
    /// the ten-minute grace period. With neither, every return asks.
    private func presentProfileSelectionAfterBackgroundIfNeeded() {
        guard let backgroundedAt else { return }
        let wasPlayingInBackground = backgroundedDuringPlayback
        self.backgroundedAt = nil
        backgroundedDuringPlayback = false
        guard resolvedInitialScreen, !isOnProfileSelection else { return }
        if case .login = activeScreen { return }

        // Every return that gets this far uses up the return an external player left.
        let fromExternalPlayer = ExternalPlayerReturn.consumeRecentReturn(
            profileID: profileViewModel.activeProfile?.id
        )
        let shouldRequireSelection = ProfileStartupSettings.asksAfterBackground(
            remembers: Self.remembersLastProfile,
            choosesOnReturn: Self.requiresProfileSelectionOnEveryReturn,
            returnsFromExternalPlayer: fromExternalPlayer,
            returnsToBuiltInPlayer: wasPlayingInBackground,
            pinProtected: profileViewModel.activeProfile?.isPinProtected,
            awayFor: Date().timeIntervalSince(backgroundedAt),
            pinGracePeriod: Self.profileSelectionBackgroundGracePeriod
        )
        guard shouldRequireSelection else { return }

        // Revoke transient Party work before a privacy gate, even if the selected ID stays equal.
        watchPartyOwner.invalidateContext()

        cancelTopShelfResumeProgressRefresh()
        continueWatchingPlaybackTask?.cancel()
        continueWatchingPlaybackTask = nil
        isResolvingContinueWatchingStream = false
        cardMenuMeta = nil
        continueWatchingMenuItem = nil
        withAnimation(.easeInOut(duration: 0.28)) {
            activeScreen = .profileSelection
        }
    }

    /// Whether Details, Player, or the card quick-actions menu is currently
    /// covering the tab view (drives `.disabled` and the Menu-button safety net).
    /// True when the profile list on disk holds nothing but the fresh-install
    /// placeholder, so there is no real profile to show or enter.
    ///
    /// This deliberately asks about the *list*, not about `activeProfile`. Having
    /// no active profile is the ordinary state on a cold launch — nothing has
    /// been picked yet — and blocking the who's-watching screen behind the
    /// account-sync gate for it made every relaunch wait on a pull whose result
    /// the picker was already showing from disk.
    private var hasOnlyLocalGuestPlaceholder: Bool {
        profileViewModel.profiles.allSatisfy(isGuestPlaceholder)
    }

    /// The placeholder profile a fresh install seeds, which account sync
    /// replaces with the real primary profile.
    private func isGuestPlaceholder(_ profile: Profile) -> Bool {
        if profile.id == "guest" { return true }
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return profile.id == "1" && !profile.isAdmin && profile.avatarId.isEmpty
            && name == "nuvio guest"
    }

    private var isOverlayPresented: Bool {
        if isResolvingContinueWatchingStream { return true }
        return fullScreenOverlayPresented
    }

    private var selectedAppNotice: AppNotice? {
        AppNotice.select(
            release: releaseUpdateService.latestRelease,
            releaseIsAvailable: releaseUpdateService.shouldShowNotice,
            announcementsEnabled: announcementService.isEnabled,
            activeAnnouncements: announcementService.activeAnnouncements,
            skippedAnnouncementIDs: announcementService.skippedAnnouncementIDs,
            dismissedAnnouncementIDs: announcementService.dismissedAnnouncementIDs
        )
    }

    private var visibleAppNotice: AppNotice? {
        guard resolvedInitialScreen,
              activeScreen == .main,
              !isPreparingProfile,
              !isOverlayPresented,
              partyLaunchTask == nil,
              selectedTab == .home else {
            return nil
        }
        return selectedAppNotice
    }

    private func dismissVisibleAppNotice() {
        guard let visibleAppNotice else { return }
        dismissAppNotice(visibleAppNotice)
    }

    /// The release notice while it is on screen with nothing over it (Home,
    /// nothing playing): the only time an automatic atvloadly install may
    /// count down.
    private var atvloadlyNoticeRelease: ReleaseUpdateMetadata? {
        guard scenePhase == .active, presentedAppNoticeDetails == nil,
              case .release(let release)? = visibleAppNotice else { return nil }
        return release
    }

    private func atvloadlyInstallAction(for notice: AppNotice) -> AppNoticeInstallAction? {
        guard atvloadlyService.isEnabled, case .release(let release) = notice else { return nil }
        return AppNoticeInstallAction(
            title: L10n.string("atvloadly_install", fallback: "Install"),
            message: atvloadlyService.noticeMessage(for: release),
            isCountingDown: atvloadlyService.isCountingDown,
            perform: { Task { await atvloadlyService.install(release: release) } },
            cancelCountdown: { atvloadlyService.cancelCountdown() }
        )
    }

    private func dismissAppNotice(_ notice: AppNotice) {
        switch notice {
        case .release(let release):
            atvloadlyService.noticeDismissed(tag: release.tagName)
            releaseUpdateService.dismissNotice(tag: release.tagName)
        case .announcement(let announcement):
            announcementService.dismiss(id: announcement.id)
        }
    }

    private func skipAppNotice(_ notice: AppNotice) {
        switch notice {
        case .release(let release):
            atvloadlyService.noticeDismissed(tag: release.tagName)
            releaseUpdateService.skipCurrentVersion(tag: release.tagName)
        case .announcement(let announcement):
            announcementService.skip(id: announcement.id)
        }
    }

    /// Full-screen overlays already hide Home with alpha zero. Propagating
    /// `.disabled` through that hidden tree changes `isEnabled` for every
    /// resident card and forces the shelves to lay themselves out again while
    /// Details is entering. Keep the environment lock for visible menus, where
    /// Home still needs to stay on screen but must not receive focus.
    private var shouldDisableHomeContent: Bool {
        visibleAppNotice != nil
            || presentedAppNoticeDetails != nil
            || (isOverlayPresented && !fullScreenOverlayPresented)
    }

    /// Details/Player fully replace Home, so the tab view fades to black under
    /// them. The card quick-actions menu is deliberately excluded — it keeps Home
    /// visible behind its glass panel.
    private var fullScreenOverlayPresented: Bool {
        if isResolvingContinueWatchingStream { return true }
        switch activeScreen {
        case .details, .player, .cloudLibrary, .productionBrowse, .personBrowse, .liveMultiview: return true
        default: return false
        }
    }

    private var isDetailsScreenShown: Bool {
        if case .details = activeScreen { return true }
        return false
    }

    private var isDetailsOrPlayerOverlayPresented: Bool {
        switch activeScreen {
        case .details, .player: return true
        default: return false
        }
    }

    /// Dismisses the current overlay to the same destination its own back action
    /// would (Player returns to Details for series/trailers, otherwise Home).
    /// Used only by the root Menu-button safety net; changing `activeScreen`
    /// tears the overlay down, so Player's `onDisappear` cleanup still runs.
    private func dismissOverlay() {
        if isResolvingContinueWatchingStream {
            cancelTopShelfResumeProgressRefresh()
            PlaybackStartupTiming.cancel(token: continueWatchingStartupBenchmarkToken)
            continueWatchingStartupBenchmarkToken = nil
            continueWatchingPlaybackTask?.cancel()
            continueWatchingPlaybackTask = nil
            resolvingContinueWatchingItem = nil
            isResolvingContinueWatchingStream = false
            return
        }
        switch activeScreen {
        case .details:
            leaveDetails()
        case let .player(_, meta, subtitle, _, _, _):
            dismissPlayer(meta: meta, subtitle: subtitle, protectsBackHandoff: true)
        case .cloudLibrary:
            withAnimation(.easeInOut(duration: 0.24)) {
                activeScreen = .main
            }
        case .productionBrowse:
            withAnimation(.easeInOut(duration: 0.24)) {
                if let ret = productionBrowseReturn {
                    pendingDetailsFocusRequest = ret
                    activeScreen = .details(id: ret.id, type: ret.type)
                    detailsLibraryWatchedContext = DetailsNavigationContextTransition.restoring(ret)
                } else {
                    activeScreen = .main
                    detailsLibraryWatchedContext = nil
                }
                productionBrowseReturn = nil
            }
        case .personBrowse:
            leaveDetails()
        case .liveMultiview:
            exitMultiviewToLiveTV(previewHandoff: nil)
        default:
            break
        }
    }

    private func ignorePlayerDismissalHandoffExit() {}

    /// Backs out of Details to the title it was opened from (a "More like this"
    /// chain), or to the screen that opened the root Details.
    ///
    /// Back to Home it goes in two steps. Home, kept still while Details covered it, catches up
    /// as it shows again, and Details out of focus redraws (80-130 ms of the main thread in all,
    /// more with a long series); done as Details began to fade, the fade's first frames were
    /// lost and Details jumped from whole to half gone, a blink. So that work is done first,
    /// with Details still whole over Home, and Details fades out on the next turn of the run
    /// loop.
    private func leaveDetails() {
        if isLeavingDetailsForHome { return }
        if detailsBackStack.isEmpty, case .main = detailsReturnDestination {
            isLeavingDetailsForHome = true
            DispatchQueue.main.async {
                defer { isLeavingDetailsForHome = false }
                guard case .details = activeScreen else { return }
                fadeOutDetails()
            }
            return
        }
        fadeOutDetails()
    }

    private func fadeOutDetails() {
        pendingDetailsPlaybackRequestID = nil
        TVHomeDebugTrace.log(
            "details.leave backStackRemaining=\(detailsBackStack.count) returnDest=\(detailsReturnDestination)"
        )
        withAnimation(.easeInOut(duration: 0.24)) {
            switch detailsBackStack.popLast() {
            case let .details(previous):
                activeScreen = .details(id: previous.id, type: previous.type)
                detailsLibraryWatchedContext = DetailsNavigationContextTransition.restoring(previous)
                if previous.focusTarget != nil,
                   let snapshot = previous.relatedItemsSnapshot,
                   snapshot.isValid(for: previous.id, type: previous.type) {
                    pendingDetailsFocusRequest = previous
                } else {
                    pendingDetailsFocusRequest = nil
                }
            case let .personBrowse(person):
                pendingDetailsFocusRequest = nil
                detailsLibraryWatchedContext = nil
                activeScreen = .personBrowse(person)
            case nil:
                pendingDetailsFocusRequest = nil
                activeScreen = .main
                detailsReturnDestination = .main
                detailsLibraryWatchedContext = nil
            }
        }
    }

    /// "Find on AniList / MyAnimeList" from a card's long-press menu.
    private func openFoundAnimeTitle(id: String, type: String) {
        switch activeScreen {
        case .login, .profileSelection:
            return
        default:
            openDetailsRoot(id: id, type: type)
        }
    }

    /// Opens Details as a fresh navigation (Home, search, a card menu, a deep
    /// link). Any "More like this" chain belongs to the flow being left, so the
    /// back stack starts empty and back from here returns to Home.
    private func openDetailsRoot(
        id: String,
        type: String,
        returnDestination: DetailsReturnDestination = .main,
        startPlayback: Bool = false,
        collectionContext: CollectionPlaybackContext? = nil,
        focusEpisode: DetailsEpisodeFocus? = nil,
        libraryWatchedContext: LibraryWatchedContext? = nil
    ) {
        TVHomeDebugTrace.log(
            "details.open.root id=\(id) type=\(type) returnDest=\(returnDestination)"
        )
        detailsBackStack.removeAll()
        pendingDetailsFocusRequest = nil
        detailsCollectionContext = collectionContext
        detailsFocusEpisode = focusEpisode
        detailsLibraryWatchedContext = libraryWatchedContext
        detailsReturnDestination = returnDestination
        if startPlayback {
            nextDetailsPlaybackRequestID &+= 1
            pendingDetailsPlaybackRequestID = nextDetailsPlaybackRequestID
            reopenStreamPickerOnDetails = false
            reopenStreamPickerEpisode = nil
            reopenStreamPickerResumePosition = nil
        } else {
            pendingDetailsPlaybackRequestID = nil
        }
        activeScreen = .details(id: id, type: type)
    }

    private func collectionContext(
        id: String, type: String, folder: TVCollectionFolderItem? = nil,
        resuming: Bool = false
    ) -> CollectionPlaybackContext {
        CollectionPlaybackContext(
            profileID: profileViewModel.activeProfile?.id ?? "none",
            contentID: id, type: type,
            origin: folder.flatMap { CollectionOriginPresentation.service(folder: $0)?.reference },
            preservesStoredOrigin: resuming
        )
    }

    /// Push a folder as a transient browsing tab under Home and select it.
    /// Nested folders stack; a depth-tagged collectionID keeps each `Tab`
    /// value distinct even if two folders share an id.
    private func pushTransientFolder(folder: TVCollectionFolderItem, collectionTitle: String) {
        // Already pinned to the sidebar? Select that tab rather than duplicate
        // it as a browsing tab. (The selectedTab change clears any open stack.)
        if let profileID = profileViewModel.activeProfile?.id,
           let pinned = CollectionHomeDestination.configured(profileID: profileID)
               .first(where: { $0.folder.id == folder.id }) {
            selectedTab = .collection(pinned.id)
            return
        }
        // A double-tap on the same folder card shouldn't stack a duplicate.
        if let top = transientFolderStack.last, top.folder.id == folder.id {
            selectedTab = .collection(top.id)
            return
        }
        let depth = transientFolderStack.count
        let id = CollectionHomeID(
            profileID: CollectionsStore.activeProfileId ?? "",
            collectionID: "browse:\(depth):\(folder.id)",
            folderID: folder.id
        )
        let destination = CollectionHomeDestination(
            id: id,
            collectionTitle: collectionTitle,
            folder: folder
        )
        transientFolderStack.append(destination)
        selectedTab = .collection(id)
    }

    /// Pop the top browsing tab and select the one beneath (or Home).
    /// The selection change is non-animated so returning to the restored Home
    /// (or parent) is instantaneous rather than sliding/cross-fading.
    private func popTransientFolder() {
        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if !transientFolderStack.isEmpty {
                transientFolderStack.removeLast()
            }
            let next: TVTab = transientFolderStack.last.map { .collection($0.id) } ?? .home
            selectedTab = next
        }
    }

    private var selectedCollectionFolder: TVCollectionFolderItem? {
        guard case .collection(let id) = selectedTab else { return nil }
        // Transient browsing tabs are not in `configured(...)`.
        if let folder = transientFolderStack.first(where: { $0.id == id })?.folder {
            return folder
        }
        guard id.profileID == profileViewModel.activeProfile?.id else { return nil }
        return CollectionHomeDestination.configured(profileID: id.profileID)
            .first { $0.id == id }?.folder
    }

    /// AIOStreams (when it starts with Nuvio), and the plugins' repository
    /// updates once the first screen has loaded. Out of `body`: its long chain of
    /// modifiers is all the type checker gets through in time.
    private func startAIOStreamsAndPlugins() {
        AIOStreamsHost.shared.startIfWanted()
        Task(priority: .utility) {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            await PluginStore.shared.appBecameActive()
        }
    }

    /// The plugins' repository updates when Nuvio comes back.
    private func pluginsBecameActive() {
        Task(priority: .utility) { await PluginStore.shared.appBecameActive() }
    }

    /// The card a Top Shelf Continue Watching entry resumes: the stored one,
    /// or the Plex card that Home shows in its place.
    @MainActor
    private static func continueWatchingItem(forShelfID id: String) -> ContinueWatchingItem? {
        let stored = ContinueWatchingStore.item(for: id)
        return PlexContinueWatchingMerge.mergedNow(into: stored.map { [$0] } ?? [])
            .first { $0.meta.id == id } ?? stored
    }

    private func cancelTopShelfResumeProgressRefresh() {
        guard isRefreshingTopShelfResumeProgress else { return }
        topShelfResumeRequestGeneration &+= 1
        continueWatchingPlaybackTask?.cancel()
        continueWatchingPlaybackTask = nil
        isRefreshingTopShelfResumeProgress = false
        isResolvingContinueWatchingStream = false
        resolvingContinueWatchingItem = nil
    }

    private func resumeTopShelfContinueWatching(_ initialItem: ContinueWatchingItem, shelfID: String) {
        cancelTopShelfResumeProgressRefresh()

        guard !ContinueWatchingDismissStore.isDismissed(initialItem) else {
            withAnimation(.easeInOut(duration: 0.28)) {
                openDetailsRoot(id: initialItem.meta.id, type: initialItem.meta.type)
            }
            return
        }

        guard let profileID = profileViewModel.activeProfile?.id,
              TraktSettingsStore.watchProgressSource(in: ProfileSettings.store(for: profileID)) == .nuvioSync,
              NuvioSyncManager.watchStateSyncEnabled(for: profileID) else {
            resumePlayback(initialItem)
            return
        }

        PlaybackStartupTiming.cancel(token: continueWatchingStartupBenchmarkToken)
        continueWatchingStartupBenchmarkToken = nil
        continueWatchingPlaybackTask?.cancel()
        continueWatchingPlaybackTask = nil
        topShelfResumeRequestGeneration &+= 1
        let requestGeneration = topShelfResumeRequestGeneration
        let requestedScreen = activeScreen
        let requestedTab = selectedTab
        isRefreshingTopShelfResumeProgress = true
        isResolvingContinueWatchingStream = true
        resolvingContinueWatchingItem = initialItem
        continueWatchingLoadingMessage = L10n.string(
            "player_checking_latest_progress",
            fallback: "Checking latest progress…"
        )

        continueWatchingPlaybackTask = Task { @MainActor in
            let remoteRecords = await syncManager.pullTopShelfResumeWatchProgress(profileId: profileID)

            guard !Task.isCancelled,
                  topShelfResumeRequestGeneration == requestGeneration else { return }

            guard profileViewModel.activeProfile?.id == profileID,
                  ProfileSettings.activeProfileID == profileID,
                  activeScreen == requestedScreen,
                  selectedTab == requestedTab else {
                cancelTopShelfResumeProgressRefresh()
                return
            }

            guard TraktSettingsStore.watchProgressSource(in: ProfileSettings.store(for: profileID)) == .nuvioSync else {
                finishTopShelfResumeProgressRefresh()
                if let currentItem = Self.continueWatchingItem(forShelfID: shelfID),
                   !ContinueWatchingDismissStore.isDismissed(currentItem) {
                    resumePlayback(currentItem)
                }
                return
            }

            guard let currentItem = Self.continueWatchingItem(forShelfID: shelfID),
                  currentItem.meta.id == shelfID,
                  !ContinueWatchingDismissStore.isDismissed(currentItem) else {
                finishTopShelfResumeProgressRefresh()
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(id: initialItem.meta.id, type: initialItem.meta.type)
                }
                return
            }

            let remoteSnapshot = remoteRecords ?? []
            let (selection, localRecords) = await Task.detached(priority: .userInitiated) {
                let localRecords = WatchProgressLedger.records(profileId: profileID)
                return (
                    TopShelfContinueWatchingResumeSelection.select(
                        item: currentItem,
                        remoteRecords: remoteSnapshot,
                        localRecords: localRecords
                    ),
                    localRecords
                )
            }.value
            guard !Task.isCancelled,
                  topShelfResumeRequestGeneration == requestGeneration else { return }

            guard profileViewModel.activeProfile?.id == profileID,
                  ProfileSettings.activeProfileID == profileID,
                  activeScreen == requestedScreen,
                  selectedTab == requestedTab else {
                cancelTopShelfResumeProgressRefresh()
                return
            }
            guard let latestItem = Self.continueWatchingItem(forShelfID: shelfID),
                  latestItem.meta.id == shelfID,
                  !ContinueWatchingDismissStore.isDismissed(latestItem) else {
                finishTopShelfResumeProgressRefresh()
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(id: initialItem.meta.id, type: initialItem.meta.type)
                }
                return
            }
            let finalSelection: TopShelfContinueWatchingResumeSelection
            if latestItem.isContentEqual(to: currentItem) {
                finalSelection = selection
            } else {
                finalSelection = await Task.detached(priority: .userInitiated) {
                    TopShelfContinueWatchingResumeSelection.select(
                        item: latestItem,
                        remoteRecords: remoteSnapshot,
                        localRecords: localRecords
                    )
                }.value
            }
            guard !Task.isCancelled,
                  topShelfResumeRequestGeneration == requestGeneration else { return }
            guard profileViewModel.activeProfile?.id == profileID,
                  ProfileSettings.activeProfileID == profileID,
                  activeScreen == requestedScreen,
                  selectedTab == requestedTab else {
                cancelTopShelfResumeProgressRefresh()
                return
            }
            guard !ContinueWatchingDismissStore.isDismissed(latestItem) else {
                finishTopShelfResumeProgressRefresh()
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(id: initialItem.meta.id, type: initialItem.meta.type)
                }
                return
            }
            finishTopShelfResumeProgressRefresh()

            switch finalSelection {
            case .resume(let seconds):
                resumePlayback(latestItem, resumePositionMode: .explicit(seconds))
            case .openDetails:
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(id: latestItem.meta.id, type: latestItem.meta.type)
                }
            }
        }
    }

    private func finishTopShelfResumeProgressRefresh() {
        isRefreshingTopShelfResumeProgress = false
        continueWatchingPlaybackTask = nil
        isResolvingContinueWatchingStream = false
        resolvingContinueWatchingItem = nil
    }

    /// Handles Top Shelf, `nuvio://` / `nuvio-tv://` title open, and
    /// `stremio://` add-on install deep links. Deferred while login/profile gate
    /// is up so Top Shelf cold-launch still works.
    private func handleDeepLink(_ url: URL) {
        let scheme = (url.scheme ?? "").lowercased()

        // stremio://host/path/manifest.json → install add-on
        if scheme == "stremio" {
            handleStremioInstallDeepLink(url)
            return
        }

        // nuvio://meta?type=&id=  |  nuvio-tv://details?…  |  nuvio-tv://continue-watching?…
        // Also accepts com.nuvio.app.tv and path-style /meta/… /details/…
        guard ["nuvio", "nuvio-tv", "com.nuvio.app.tv"].contains(scheme) else { return }

        // Infuse returns here after its player closes. Keep this before the
        // generic id guard: callback URLs intentionally carry only a session
        // UUID, not a title id.
        if let callback = ExternalPlaybackCallback.parse(url) {
            switch activeScreen {
            case .login, .profileSelection:
                pendingDeepLinkURL = url
            default:
                handleExternalPlaybackCallback(callback)
            }
            return
        }

        switch activeScreen {
        case .login, .profileSelection:
            pendingDeepLinkURL = url
            return
        default:
            break
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = (url.host ?? "").lowercased()
        let pathParts = url.path.split(separator: "/").map(String.init)

        // Install: nuvio://addon?url=… or nuvio://install?manifest=…
        if host == "addon" || host == "install" || pathParts.first == "addon" {
            let manifest = components?.queryItems?.first(where: {
                $0.name == "url" || $0.name == "manifest"
            })?.value
            if let manifest, CommunityAddonCatalog.install(manifestURL: manifest) {
                withAnimation(.easeInOut(duration: 0.28)) {
                    selectedTab = .settings
                }
            }
            return
        }

        let id = components?.queryItems?.first(where: { $0.name == "id" })?.value
            ?? pathParts.dropFirst().first
        guard let id, !id.isEmpty else { return }
        let type = components?.queryItems?.first(where: { $0.name == "type" })?.value
            ?? (pathParts.count >= 3 ? pathParts[1] : nil)
            ?? "movie"

        if host == "continue-watching" || pathParts.first == "continue-watching",
           let item = Self.continueWatchingItem(forShelfID: id) {
            resumeTopShelfContinueWatching(item, shelfID: id)
            return
        }

        withAnimation(.easeInOut(duration: 0.28)) {
            openDetailsRoot(id: id, type: type)
        }
    }

    private func handleExternalPlaybackCallback(_ callback: ExternalPlaybackCallback) {
        let profileID = profileViewModel.activeProfile?.id ?? WatchedStore.activeProfileId
        guard let session = ExternalPlaybackSessionStore.consume(id: callback.id, profileID: profileID) else {
            return
        }
        // An Infuse error callback means the handoff failed. Consuming the
        // session still makes retries/idempotent duplicate callbacks harmless.
        guard !callback.isError else { return }

        let store = ProfileSettings.current
        guard ProfileSettings.isActiveStore(store),
              ProfileSettings.activeProfileID == profileID,
              WatchedStore.activeProfileId == profileID else { return }

        let selectedSource = TraktSettingsStore.watchProgressSource(in: store)
        let usesRemoteProgress = RemoteTrackingState.isProgressSourceAuthenticated(in: store)
        let scrobbleSources = RemoteTrackingState.playbackScrobbleSources(in: store)
        let shouldSaveNuvioSync = RemoteTrackingState.shouldSaveNuvioSyncPlayback(
            usesRemoteProgress: usesRemoteProgress,
            in: store
        )
        let completionFraction = usesRemoteProgress && selectedSource == .mdblist
            ? MdbListProgressService.completionPercent / 100
            : WatchProgressLedger.completionFraction
        let report = callback.report(
            listedDuration: session.duration,
            startPosition: session.startPosition
        )
        // Infuse sends only a position. When there is no listed or recovered
        // runtime, preserve a moved position as an unknown-duration checkpoint;
        // never use this fallback to accept an invalid overrun against a known length.
        let positionOnlySeconds = session.duration == nil
            && callback.progress == nil
            && callback.duration == nil
            ? callback.position
            : nil
        let decision = ExternalPlaybackCallbackDecision.resolve(
            report: report,
            positionOnlySeconds: positionOnlySeconds,
            startPosition: session.startPosition,
            completionFraction: completionFraction,
            selectedSource: selectedSource,
            scrobbleSources: scrobbleSources,
            shouldSaveNuvioSync: shouldSaveNuvioSync
        )
        guard decision.outcome != .ignored else { return }
        let duration = decision.duration
        let position = decision.position

        // Plex hears about built-in playback while it plays, and nothing while
        // another app plays. Tell it where that app stopped, so its resume
        // point and watched state match. A player closed before anything
        // played says nothing new, and Plex may have a later position from
        // another Plex app.
        if let position {
            let sourceURL = session.sourceURL
            Task { @MainActor in
                await PlexPlaybackSync.shared.externalPlaybackEnded(
                    url: sourceURL,
                    position: position,
                    duration: duration
                )
            }
        }

        let isEpisode = session.meta.isSeries && session.season != nil && session.episode != nil
        guard !session.meta.isSeries || isEpisode else { return }

        if let context = session.collectionContext {
            CollectionPlaybackOriginStore.recordStarted(
                meta: session.meta, context: context,
                activeProfileID: profileID
            )
        }

        if decision.outcome == .progress {
            if decision.shouldReportRemoteProgress,
               let duration, duration > 0,
               let position, position > 0 {
                TraktProgressService.recordLocalPlaybackForScrobbleSources(
                    meta: session.meta,
                    position: position,
                    duration: duration,
                    season: session.season,
                    episode: session.episode,
                    primarySource: selectedSource,
                    scrobbleSources: scrobbleSources,
                    notify: decision.shouldNotifyRemoteCheckpoint
                )
            }

            if decision.shouldReportRemoteProgress,
               let reportPosition = decision.providerPosition,
               let reportDuration = decision.providerDuration {
                Task { @MainActor in
                    guard ProfileSettings.isActiveStore(store),
                          ProfileSettings.activeProfileID == profileID,
                          WatchedStore.activeProfileId == profileID else { return }
                    _ = await TraktProgressService.reportPlayback(
                        meta: session.meta,
                        position: reportPosition,
                        duration: reportDuration,
                        season: session.season,
                        episode: session.episode,
                        action: .pause,
                        store: store,
                        profileId: profileID
                    )
                }
            }

            if decision.shouldSaveNuvioSync, let position, position > 0 {
                if position >= WatchProgressLedger.minimumTrackableSeconds {
                    ContinueWatchingDismissStore.clear(contentId: session.meta.id)
                }
                ContinueWatchingStore.save(
                    meta: session.meta,
                    streamUrl: session.sourceURL,
                    position: position,
                    duration: duration ?? 0,
                    season: session.season,
                    episode: session.episode,
                    allowUnknownDuration: duration == nil
                )
                syncManager.schedulePush(scope: .progress, delay: 0)
            }
            return
        }

        guard decision.outcome == .complete,
              let reportPosition = decision.providerPosition,
              let reportDuration = decision.providerDuration,
              ProfileSettings.isActiveStore(store),
              ProfileSettings.activeProfileID == profileID,
              WatchedStore.activeProfileId == profileID else { return }

        if decision.shouldSaveNuvioSync, let duration {
            ContinueWatchingStore.markPlaybackCompleted(
                meta: session.meta,
                duration: duration,
                season: session.season,
                episode: session.episode
            )
            syncManager.schedulePush(scope: .progress, delay: 0)
        }

        guard WatchedStore.recordPlaybackCompletion(
            session.meta,
            season: session.season,
            episode: session.episode,
            completionID: session.id,
            source: selectedSource
        ) else { return }
        Task { @MainActor in
            guard ProfileSettings.isActiveStore(store),
                  ProfileSettings.activeProfileID == profileID,
                  WatchedStore.activeProfileId == profileID else { return }
            _ = await TraktProgressService.finishPlaybackForHistory(
                meta: session.meta,
                position: reportPosition,
                duration: reportDuration,
                season: session.season,
                episode: session.episode,
                store: store,
                profileId: profileID,
                completionID: session.id,
                source: selectedSource,
                expectedAccountID: nil,
                traktMirrorAccountID: nil
            )
        }
    }

    /// `stremio://…/manifest.json` installs the add-on (same as pasting the URL).
    private func handleStremioInstallDeepLink(_ url: URL) {
        switch activeScreen {
        case .login, .profileSelection:
            pendingDeepLinkURL = url
            return
        default:
            break
        }
        let raw = url.absoluteString
        let ok = CommunityAddonCatalog.install(manifestURL: raw)
        if ok {
            withAnimation(.easeInOut(duration: 0.28)) {
                selectedTab = .settings
            }
        }
    }

    /// A Top Shelf action can launch the app before authentication/profile
    /// routing has finished. Preserve it through that gate, then consume it on
    /// the next main-actor turn after the active profile has been installed.
    private func resumePendingDeepLinkIfPossible() {
        guard pendingDeepLinkURL != nil else { return }
        Task { @MainActor in
            await Task.yield()
            guard let url = pendingDeepLinkURL else { return }
            pendingDeepLinkURL = nil
            handleDeepLink(url)
        }
    }

    private var isOnProfileSelection: Bool {
        if case .profileSelection = activeScreen { return true }
        return false
    }

    private var currentHomeContentIdentity: TVHomeContentIdentity {
        TVHomeContentIdentity(
            profileId: profileViewModel.activeProfile?.id ?? "none",
            catalogRevision: syncManager.homeCatalogRevision
        )
    }

    /// Covers Home while the picked profile's stores are re-pointed and its rows
    /// rebuilt, so the user waits once instead of watching Home assemble itself.
    ///
    /// Empty or failed loads get a bounded escape. Populated content waits for
    /// Home's native focus acknowledgement, even after the deadline.
    private func beginProfileGate() {
        profileGateTask?.cancel()
        profileGateLiftTask?.cancel()
        profileGateGeneration &+= 1
        profileGateReadinessIdentity = nil
        profileGateReadiness = .waiting(hasFocusableContent: false, targetSignature: nil)
        isPreparingProfile = true
        profileGateStartedAt = Date()
        let generation = profileGateGeneration
        TVHomeDebugTrace.log("profileGate.begin gen=\(generation) timeout=\(Self.profileGateTimeout)s minDuration=\(Self.profileGateMinimumDuration)s")
        libraryViewModel.loadLibrary()
        if NSClassFromString("XCTestCase") == nil {
            Task { @MainActor in
                await libraryViewModel.refreshSelectedLibrary()
            }
        }
        profileGateTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.profileGateTimeout * 1_000_000_000))
            guard !Task.isCancelled,
                  isPreparingProfile,
                  generation == profileGateGeneration else {
                TVHomeDebugTrace.log("profileGate.watchdog cancelled or superseded gen=\(generation) currentGen=\(profileGateGeneration)")
                return
            }
            TVHomeDebugTrace.log("⚠️ profileGate.watchdog FIRED after \(Self.profileGateTimeout)s timeout! Force lifting gate for gen=\(generation)")
            liftProfileGate(generation: generation)
        }
    }

    private func profileGateReadinessChanged(
        _ identity: TVHomeContentIdentity,
        _ generation: UInt,
        _ readiness: TVProfileGateReadiness
    ) {
        TVHomeDebugTrace.log("profileGate.readinessChanged identity=\(identity.profileId):\(identity.catalogRevision) gen=\(generation) curGen=\(profileGateGeneration) readiness=\(readiness)")
        guard isPreparingProfile,
              generation == profileGateGeneration,
              identity == currentHomeContentIdentity else { return }
        profileGateReadinessIdentity = identity
        profileGateReadiness = readiness
        switch readiness {
        case .ready, .empty, .overlay:
            scheduleProfileGateLift(for: identity, generation: generation)
        case .waiting:
            profileGateLiftTask?.cancel()
            profileGateLiftTask = nil
        }
    }

    private func scheduleProfileGateLift(for identity: TVHomeContentIdentity, generation: UInt) {
        guard isPreparingProfile else { return }
        let elapsed = Date().timeIntervalSince(profileGateStartedAt ?? Date())
        let remaining = max(0, Self.profileGateMinimumDuration - elapsed)
        TVHomeDebugTrace.log("profileGate.scheduleLift gen=\(generation) elapsed=\(String(format: "%.2f", elapsed))s remaining=\(String(format: "%.2f", remaining))s readiness=\(profileGateReadiness)")
        profileGateLiftTask?.cancel()
        profileGateLiftTask = Task { @MainActor in
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
            guard !Task.isCancelled,
                  isPreparingProfile,
                  generation == profileGateGeneration,
                  identity == currentHomeContentIdentity,
                  profileGateReadinessIdentity == identity else {
                TVHomeDebugTrace.log("profileGate.liftTask cancelled or mismatched gen=\(generation)")
                return
            }
            switch profileGateReadiness {
            case .ready, .empty, .overlay:
                break
            case .waiting:
                TVHomeDebugTrace.log("profileGate.liftTask aborted: readiness still waiting gen=\(generation)")
                return
            }
            await waitForSidebarCollapseIfNeeded()
            guard !Task.isCancelled,
                  isPreparingProfile,
                  generation == profileGateGeneration,
                  identity == currentHomeContentIdentity,
                  profileGateReadinessIdentity == identity else {
                return
            }
            TVHomeDebugTrace.log("profileGate.liftTask executing normal lift for gen=\(generation)")
            liftProfileGate(generation: generation)
        }
    }

    /// Waits briefly (up to 0.45s) for tvOS 27's `TabView(.sidebarAdaptable)`
    /// sidebar collapse animation to finish so the profile curtain never lifts
    /// while the sidebar is still mid-collapse.
    private func waitForSidebarCollapseIfNeeded() async {
        let deadline = Date().addingTimeInterval(0.45)
        while Date() < deadline {
            guard !Task.isCancelled else { return }
            let isExpanded = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
                .map { Self.hasExpandedAdaptiveSidebar(in: $0) } ?? false
            if !isExpanded { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private static func hasExpandedAdaptiveSidebar(in root: UIView) -> Bool {
        var stack: [UIView] = [root]
        while let view = stack.popLast() {
            let name = String(describing: type(of: view))
            if name.contains("ListRepresentable") {
                if !view.isHidden && view.alpha > 0.01 && view.bounds.width > 1 {
                    return true
                }
            }
            stack.append(contentsOf: view.subviews)
        }
        return false
    }

    /// Used when the user backs out or the scoped deadline reaches an empty load.
    private func liftProfileGate(generation: UInt? = nil) {
        if let generation, generation != profileGateGeneration {
            TVHomeDebugTrace.log("profileGate.lift ignored mismatched gen=\(generation) currentGen=\(profileGateGeneration)")
            return
        }
        TVHomeDebugTrace.log("profileGate.lift executing (isPreparingProfile was \(isPreparingProfile), gen=\(generation.map { String($0) } ?? "nil"))")
        profileGateTask?.cancel()
        profileGateTask = nil
        profileGateLiftTask?.cancel()
        profileGateLiftTask = nil
        profileGateStartedAt = nil
        guard isPreparingProfile else { return }
        withAnimation(.easeInOut(duration: 0.22)) {
            isPreparingProfile = false
        }
    }

    /// Routes a chosen stream either to an installed external player (per the
    /// External Player setting) or the built-in mpv player. Trailers always use
    /// the built-in player since they are YouTube-resolved. If the external app
    /// isn't installed / declines to open, playback falls back to the built-in
    /// player so the user is never left on a dead end.
    /// Ordered episodes + the currently-resuming one for a Continue Watching /
    /// Next Up item, so Home-launched playback can also auto-advance.
    private static func episodeContext(for item: ContinueWatchingItem) -> (episodes: [NuvioVideo], current: NuvioVideo?) {
        guard item.meta.isSeries, let videos = item.meta.videos, !videos.isEmpty else { return ([], nil) }
        let sorted = videos.sorted {
            (seasonSortKey($0.season), $0.episode) < (seasonSortKey($1.season), $1.episode)
        }
        let numbers = item.episodeNumbers
        let current = sorted.first { $0.season == numbers?.season && $0.episode == numbers?.episode }
        return (sorted, current)
    }

    private static func resumePosition(for item: ContinueWatchingItem) -> Double? {
        let currentItem: ContinueWatchingItem
        if RemoteTrackingState.isProgressSourceAuthenticated,
           let latest = TraktProgressService.currentContinueWatchingItem(for: item.meta) {
            currentItem = latest
        } else {
            currentItem = item
        }

        if currentItem.meta.isSeries {
            // A Trakt card already carries the exact remote episode position.
            // Looking it up in Nuvio Sync's separate episode ledger can return
            // an older checkpoint for the same episode (or no checkpoint at
            // all), so never cross the two progress sources here.
            if RemoteTrackingState.isProgressSourceAuthenticated {
                return currentItem.isUpNextEntry ? nil : currentItem.resumePosition
            }
            guard let numbers = currentItem.episodeNumbers else { return nil }
            let episodeId = currentItem.meta.videos?.first {
                $0.season == numbers.season && $0.episode == numbers.episode
            }?.id
            return ContinueWatchingStore.resumePosition(
                for: currentItem.meta,
                season: numbers.season,
                episode: numbers.episode,
                episodeId: episodeId
            )
        }
        guard !continueWatchingMovieStartsOver(
            isWatched: WatchedStore.contains(meta: currentItem.meta),
            position: currentItem.position,
            duration: currentItem.duration
        ) else { return nil }
        return currentItem.resumePosition
    }

    /// A movie already marked watched can be back in Continue Watching because
    /// it is being watched again. Resume that rewatch; start over only when the
    /// saved progress is complete or unknown.
    static func continueWatchingMovieStartsOver(isWatched: Bool, position: Double, duration: Double) -> Bool {
        guard isWatched else { return false }
        guard position > 0, duration > 0 else { return true }
        return position / duration >= WatchProgressLedger.completionFraction
    }

    private static func resumePosition(for meta: NuvioMeta, episode: NuvioVideo?) -> Double? {
        if RemoteTrackingState.isProgressSourceAuthenticated {
            guard let item = TraktProgressService.currentContinueWatchingItem(for: meta),
                  !item.isUpNextEntry else { return nil }
            if meta.isSeries {
                guard let episode,
                      item.season == episode.season,
                      item.episode == episode.episode else { return nil }
            }
            return item.resumePosition
        }

        if meta.isSeries {
            guard let episode else { return nil }
            return ContinueWatchingStore.resumePosition(
                for: meta,
                season: episode.season,
                episode: episode.episode,
                episodeId: episode.id
            )
        }
        let item = ContinueWatchingStore.item(for: meta) ?? ContinueWatchingStore.item(for: meta.id)
        return detailsMovieResumePosition(
            isWatched: WatchedStore.contains(meta: meta),
            continueWatching: item.map { ($0.position, $0.duration, $0.resumePosition) },
            fallback: { ContinueWatchingStore.resumePosition(for: meta, season: nil, episode: nil) }
        )
    }

    /// Resume point for a movie started from its details page. Uses the same rule as the
    /// Continue Watching row: a movie already marked watched resumes a rewatch in progress
    /// and starts over only when that progress is complete or unknown. Without a Continue
    /// Watching entry, a watched movie starts over.
    static func detailsMovieResumePosition(
        isWatched: Bool,
        continueWatching: (position: Double, duration: Double, resumePosition: Double)?,
        fallback: () -> Double?
    ) -> Double? {
        if let progress = continueWatching {
            return continueWatchingMovieStartsOver(
                isWatched: isWatched,
                position: progress.position,
                duration: progress.duration
            ) ? nil : progress.resumePosition
        }
        return isWatched ? nil : fallback()
    }

    private func selectedResumePosition(
        for item: ContinueWatchingItem,
        mode: ContinueWatchingResumePositionMode
    ) -> Double? {
        switch mode {
        case .currentItem:
            return Self.resumePosition(for: item)
        case .explicit(let seconds):
            return seconds
        }
    }

    private static func seasonSortKey(_ season: Int) -> Int {
        season <= 0 ? Int.max : season
    }

    /// Starts a Continue Watching card. Normal resume uses Details' picker when
    /// Smart Playback is off; with Smart Playback on, locally played entries use
    /// their last stream URL and synced/Next Up entries smart-select in place.
    ///
    /// `startFromBeginning` plays the same episode with no resume point, for the
    /// card menu's "Start from beginning".
    /// Settings → Continue Watching → Resume prompt on launch: keeps
    /// `ResumePromptStore` in step with the player being on screen.
    private func noteResumePromptScreenChange(from oldScreen: TVScreen, to newScreen: TVScreen) {
        if case .player(_, let meta, let subtitle, _, _, _) = newScreen {
            // Once something has played, this run of the app is past its launch.
            didCheckResumePrompt = true
            let resumable = subtitle != PlaybackMarkers.trailerSubtitle
                && !playbackIsActionPlaybackSession
                && playbackPartyID == nil
                && playbackOrigin != .liveTV
            if resumable {
                ResumePromptStore.markPlayerEntered(metaID: meta.id)
            } else {
                ResumePromptStore.markPlayerExitedNormally()
            }
        } else if oldScreen.isPlayer {
            ResumePromptStore.markPlayerExitedNormally()
        }
        checkResumePromptOnLaunch()
    }

    /// Once per launch, when Home is first shown for the chosen profile:
    /// offers to resume the title the app was closed on.
    private func checkResumePromptOnLaunch() {
        guard !didCheckResumePrompt, activeScreen == .main, !isPreparingProfile,
              profileViewModel.activeProfile != nil else { return }
        didCheckResumePrompt = true
        let store = ProfileSettings.current
        // Read even with the option off, so an old mark cannot show up later.
        guard let metaID = ResumePromptStore.consume(in: store),
              store.bool(forKey: SettingsKey.resumePromptOnLaunch) else { return }
        resumePromptItem = ContinueWatchingStore.item(for: metaID)
    }

    private func resumePlayback(
        _ item: ContinueWatchingItem,
        startFromBeginning: Bool = false,
        resumePositionMode: ContinueWatchingResumePositionMode = .currentItem
    ) {
        continueWatchingPlaybackTask?.cancel()
        continueWatchingPlaybackTask = nil
        topShelfResumeRequestGeneration &+= 1
        isRefreshingTopShelfResumeProgress = false
        isResolvingContinueWatchingStream = false

        let item = RemoteTrackingState.isProgressSourceAuthenticated
            ? (TraktProgressService.currentContinueWatchingItem(for: item.meta) ?? item)
            : item
        let selectedResumePositionMode = startFromBeginning ? .explicit(nil) : resumePositionMode

        let profileId = profileViewModel.activeProfile?.id
        let profileStore = ProfileSettings.store(for: profileId)
        let smartStreamSelection = profileStore.bool(forKey: SettingsKey.smartStreamSelection)
        let reuseLastLink = profileStore.bool(forKey: SettingsKey.reuseLastLink)

        // Normal resume must let the viewer choose a source when Smart Playback
        // and Reuse Last Link are both disabled.
        // Start from beginning deliberately keeps its existing
        // direct/resolve path so it still starts at zero.
        if !startFromBeginning, !smartStreamSelection, !reuseLastLink {
            playContinueWatchingManually(item, resumePositionMode: selectedResumePositionMode)
            return
        }

        let context = Self.episodeContext(for: item)
        let savedEpisodeTarget: StreamEpisodeTarget? = {
            guard item.meta.isSeries || NuvioMeta.isSeriesType(item.meta.type) else { return nil }
            if let episode = context.current, episode.season >= 0, episode.episode > 0 {
                return StreamEpisodeTarget(season: episode.season, episode: episode.episode, allowsMismatch: !item.meta.isAnime)
            }
            if let season = item.season, let episode = item.episode, season >= 0, episode > 0 {
                return StreamEpisodeTarget(season: season, episode: episode, allowsMismatch: !item.meta.isAnime)
            }
            if let numbers = Self.episodeNumbers(fromSubtitle: item.episodeSubtitle ?? "") {
                return StreamEpisodeTarget(season: numbers.season, episode: numbers.episode, allowsMismatch: !item.meta.isAnime)
            }
            return nil
        }()
        let provenance = collectionContext(id: item.meta.id, type: item.meta.type, resuming: true)
        playbackEpisodes = context.episodes
        playbackCurrentEpisode = context.current

        let storedStream = item.isUpNextEntry
            ? nil
            : LastPlaybackStreamStore.load(
                metaId: item.meta.id,
                season: item.season,
                episode: item.episode,
                meta: item.meta,
                profileId: profileId
            )
        let streamURL = storedStream?.url ?? ""
        let httpHeaders = storedStream?.httpHeaders ?? [:]
        if !streamURL.isEmpty, let url = URL(string: streamURL) {
            let savedURLMatchesEpisode = savedEpisodeTarget.map { $0.match(url: url) != .mismatch } ?? true
            if savedURLMatchesEpisode {
                presentPlayback(
                    url: url,
                    meta: item.meta,
                    subtitle: item.episodeSubtitle ?? "",
                    externalSubtitles: [],
                    resumeFrom: selectedResumePosition(for: item, mode: selectedResumePositionMode),
                    httpHeaders: httpHeaders,
                    // The saved link is the resolved one, which matches no source, so
                    // without this the player's Sources panel can't mark the source playing.
                    sourceID: LastPlaybackStreamStore.sourceID(
                        metaId: item.meta.id,
                        season: item.season,
                        episode: item.episode,
                        meta: item.meta,
                        profileId: profileId
                    ),
                    collectionContext: provenance
                )
                return
            }
        }

        // If no cached stream is available and Auto Select Stream is off, open manual picker
        if !startFromBeginning, !smartStreamSelection {
            playContinueWatchingManually(item, resumePositionMode: selectedResumePositionMode)
            return
        }

        resolvingContinueWatchingItem = item
        continueWatchingLoadingMessage = L10n.string("player_searching_sources", fallback: "Searching sources…")
        let startupToken = PlaybackStartupTiming.start(title: item.meta.name)
        continueWatchingStartupBenchmarkToken = startupToken
        isResolvingContinueWatchingStream = true
        continueWatchingPlaybackTask = Task {
            let prepared: PreparedNextStream?
            if let episode = context.current {
                prepared = await Self.resolveNextEpisodeStream(
                    episode: episode,
                    seriesMeta: item.meta,
                    profileId: profileId,
                    startupToken: startupToken
                )
            } else if let episode = Self.manualPlaybackEpisode(for: item) {
                prepared = await Self.resolveNextEpisodeStream(
                    episode: episode,
                    seriesMeta: item.meta,
                    profileId: profileId,
                    startupToken: startupToken
                )
            } else {
                prepared = await Self.resolveStream(
                    contentId: item.meta.id,
                    type: item.meta.type,
                    subtitleLine: item.episodeSubtitle ?? "",
                    profileId: profileId,
                    episodeTarget: savedEpisodeTarget,
                    startupToken: startupToken
                )
            }

            guard !Task.isCancelled,
                  PlaybackStartupTiming.isActive(token: startupToken) else {
                PlaybackStartupTiming.cancel(token: startupToken)
                if continueWatchingStartupBenchmarkToken == startupToken {
                    continueWatchingStartupBenchmarkToken = nil
                }
                return
            }

            if let prepared {
                continueWatchingLoadingMessage = L10n.string("player_loading_building", fallback: "Building player…")
                continueWatchingPlaybackTask = nil
                presentPlayback(
                    url: prepared.url,
                    meta: item.meta,
                    subtitle: prepared.subtitleLine,
                    externalSubtitles: prepared.subtitles,
                    resumeFrom: selectedResumePosition(for: item, mode: selectedResumePositionMode),
                    httpHeaders: prepared.httpHeaders,
                    filename: prepared.filename,
                    videoSize: prepared.videoSize,
                    videoHash: prepared.videoHash,
                    startupBenchmarkToken: startupToken,
                    sourceID: prepared.sourceID,
                    collectionContext: provenance
                )
                if continueWatchingStartupBenchmarkToken == startupToken {
                    continueWatchingStartupBenchmarkToken = nil
                }
                isResolvingContinueWatchingStream = false
                resolvingContinueWatchingItem = nil
            } else {
                continueWatchingPlaybackTask = nil
                PlaybackStartupTiming.cancel(token: startupToken)
                if continueWatchingStartupBenchmarkToken == startupToken {
                    continueWatchingStartupBenchmarkToken = nil
                }
                // Keep the manual picker available when no add-on returns a
                // playable stream automatically.
                withAnimation(.easeInOut(duration: 0.28)) {
                    isResolvingContinueWatchingStream = false
                    resolvingContinueWatchingItem = nil
                    reopenStreamPickerOnDetails = true
                    reopenStreamPickerEpisode = context.current ?? Self.manualPlaybackEpisode(for: item)
                    reopenStreamPickerResumePosition = selectedResumePosition(for: item, mode: selectedResumePositionMode)
                    openDetailsRoot(id: item.meta.id, type: item.meta.type, collectionContext: provenance)
                }
            }
        }
    }

    /// Opens Details with the stream picker already raised for the episode the
    /// card would resume, so the user chooses the source by hand instead of
    /// taking the smart-selected one that pressing the card plays. The resume
    /// point still applies — Details' play path looks it up per episode.
    private func playContinueWatchingManually(
        _ item: ContinueWatchingItem,
        resumePositionMode: ContinueWatchingResumePositionMode = .currentItem
    ) {
        let episode = Self.manualPlaybackEpisode(for: item)
        let targetId = item.meta.id.lowercased().hasPrefix("cloud:") ? item.meta.streamId : item.meta.id
        let resumePosition = selectedResumePosition(for: item, mode: resumePositionMode)
        withAnimation(.easeInOut(duration: 0.28)) {
            continueWatchingMenuItem = nil
            reopenStreamPickerOnDetails = true
            reopenStreamPickerEpisode = episode
            reopenStreamPickerResumePosition = resumePosition
            openDetailsRoot(
                id: targetId, type: item.meta.type,
                collectionContext: collectionContext(id: targetId, type: item.meta.type, resuming: true)
            )
        }
    }

    /// Episode entry the stream picker should open on, or nil for a movie.
    /// Provider-backed rows often arrive without an episode guide, so fall back
    /// to the same `id:season:episode` video id the resume path already uses.
    private static func manualPlaybackEpisode(for item: ContinueWatchingItem) -> NuvioVideo? {
        guard item.meta.isSeries, let numbers = item.episodeNumbers else { return nil }
        if let current = episodeContext(for: item).current { return current }
        return NuvioVideo(
            id: "\(item.meta.id):\(numbers.season):\(numbers.episode)",
            title: item.episodeDisplayTitle ?? "Episode \(numbers.episode)",
            season: numbers.season,
            episode: numbers.episode,
            thumbnail: item.episodeArtworkURL,
            overview: item.episodeOverview,
            released: item.released,
            rating: nil
        )
    }

    /// Drops a card from Continue Watching for good.
    ///
    /// Local progress is deleted outright and retired on the account, since a
    /// pull would otherwise restore what the user just removed. Trakt/Simkl rows
    /// are owned by the provider and are rebuilt on every refresh, so the
    /// removal is also recorded on this device — that record is what makes the
    /// card stay gone until the title is watched again.
    private func removeFromContinueWatching(_ item: ContinueWatchingItem) {
        print("[ContinueWatching][Home] removeFromContinueWatching called: metaId=\(item.meta.id), S\(item.season.map(String.init) ?? "nil")E\(item.episode.map(String.init) ?? "nil")")
        var keysToDelete = Set<String>()
        keysToDelete.insert(item.meta.id)
        let itemProgressKey = WatchProgressLedger.progressKey(
            contentId: item.meta.id,
            season: item.episodeNumbers?.season,
            episode: item.episodeNumbers?.episode
        )
        keysToDelete.insert(itemProgressKey)

        let ledgerKeys = WatchProgressLedger.records()
            .filter { $0.contentId == item.meta.id }
            .map(\.progressKey)
        for key in ledgerKeys {
            keysToDelete.insert(key)
        }

        ContinueWatchingDismissStore.dismiss(item)
        ContinueWatchingDismissStore.dismiss(contentId: item.meta.id)

        _ = WatchProgressLedger.removeContent(id: item.meta.id)
        ContinueWatchingStore.remove(metaId: item.meta.id)
        TraktProgressService.forgetLocalPlayback(meta: item.meta)
        // Simkl owns its paused rows, so the local dismiss only hides the card
        // on this device. Retire the row on the account as well; it no-ops
        // unless Simkl is the selected progress source.
        Task { await SimklProgressService.removePlayback(for: item) }
        Task { @MainActor in await MdbListProgressService.removePlayback(for: item) }
        Task { @MainActor in await WeTrakrProgressService.removePlayback(for: item) }

        let keysArray = Array(keysToDelete)
        if !keysArray.isEmpty {
            Task { await syncManager.deleteRemoteWatchProgress(keys: keysArray) }
        }
    }

    private func presentPlayback(
        url: URL,
        meta: NuvioMeta,
        subtitle: String,
        externalSubtitles: [NuvioSubtitle],
        resumeFrom: Double?,
        httpHeaders: [String: String] = [:],
        origin: PlaybackOrigin = .main,
        customPlayer: ExternalPlayer? = nil,
        cacheFileIdentity: PlaybackCacheFileIdentity? = nil,
        filename: String? = nil,
        videoSize: Int64? = nil,
        videoHash: String? = nil,
        startupBenchmarkToken: UUID? = nil,
        sourceID: String? = nil,
        collectionContext: CollectionPlaybackContext? = nil,
        isActionPlaybackSession: Bool = false,
        liveProgrammes: [IPTVProgramme] = []
    ) {
        // Usenet streams arrive as nuvio-usenet:// URLs: start the local
        // engine first, then play its 127.0.0.1 URL like any other stream.
        if let usenet = UsenetStreamSpec(url: url) {
            Task { @MainActor in
                do {
                    let localURL = try await UsenetEngineManager.shared.startStream(usenet)
                    presentPlayback(
                        url: localURL, meta: meta, subtitle: subtitle, externalSubtitles: externalSubtitles,
                        resumeFrom: resumeFrom, httpHeaders: httpHeaders, origin: origin, customPlayer: customPlayer,
                        cacheFileIdentity: cacheFileIdentity, filename: filename, videoSize: videoSize,
                        videoHash: videoHash, startupBenchmarkToken: startupBenchmarkToken, sourceID: sourceID,
                        collectionContext: collectionContext, isActionPlaybackSession: isActionPlaybackSession,
                        liveProgrammes: liveProgrammes
                    )
                } catch {
                    PlaybackStartupTiming.cancel(token: startupBenchmarkToken)
                    usenetLog.error("usenet: playback not started: \(error.localizedDescription, privacy: .public)")
                }
            }
            return
        }
        playbackIsActionPlaybackSession = isActionPlaybackSession
        // The calendar episode focus applies to the first open only.
        detailsFocusEpisode = nil
        let isTrailer = subtitle == PlaybackMarkers.trailerSubtitle
        let isStandalonePlaybackSession = isTrailer || isActionPlaybackSession
        if !isStandalonePlaybackSession && (creatingParty || choosingPartySource) {
            launchPartyPlayback(url: url, meta: meta, subtitle: subtitle, httpHeaders: httpHeaders,
                externalSubtitles: externalSubtitles, cacheFileIdentity: cacheFileIdentity,
                filename: filename, videoSize: videoSize, videoHash: videoHash,
                startupBenchmarkToken: startupBenchmarkToken, sourceID: sourceID)
            return
        }
        if watchPartyOwner.presentation != nil {
            watchPartyOwner.finishPlayback()
            playbackPartyID = nil
        }
        let provenance = collectionContext ?? self.collectionContext(id: meta.id, type: meta.type)
        let store = ProfileSettings.store(for: profileViewModel.activeProfile?.id)
        let defaultPlayer = ExternalPlayer.from(store.string(forKey: SettingsKey.externalPlayer))
        let player = customPlayer ?? defaultPlayer
        let forwardSubtitles = (store.object(forKey: SettingsKey.externalPlayerForwardSubtitles) as? Bool) ?? true
        // Put the best complete (non-forced) preferred-language subtitle first: players
        // that read only the first `sub=` then get the full dialogue track, not a forced one.
        let subtitleURLs = forwardSubtitles
            ? SubtitleLanguagePreferences.bestCompleteFirst(
                externalSubtitles,
                preferredLanguages: SubtitleLanguagePreferences.orderedFromDefaults(defaults: store)
              ).compactMap { URL(string: $0.url) }
            : []

        let numbers: (season: Int, episode: Int)?
        if isActionPlaybackSession {
            numbers = nil
        } else if let current = playbackCurrentEpisode, current.season > 0, current.episode > 0 {
            numbers = (current.season, current.episode)
        } else if let parsed = Self.episodeNumbers(fromSubtitle: subtitle) {
            numbers = parsed
        } else {
            let parsed = Self.seasonEpisode(fromContentId: url.deletingPathExtension().lastPathComponent)
            numbers = parsed.season.flatMap { season in
                parsed.episode.map { (season: season, episode: $0) }
            }
        }

        let externalSession: ExternalPlaybackSession?
        let successCallback: URL?
        let errorCallback: URL?
        // Infuse, SenPlayer, and Native Player all take x-callback-url success/error
        // URLs and return here so we can report watch progress to continue-watching/Trakt.
        if !isActionPlaybackSession && (player == .infuse || player == .senplayer || player == .nativePlayer) {
            let id = UUID().uuidString
            let profileID = profileViewModel.activeProfile?.id ?? WatchedStore.activeProfileId
            let listedRuntime = Self.runtimeSeconds(meta.runtime)
            let plexDuration = PlexPlaybackSync.shared.duration(for: url)
                .flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let season = meta.isSeries ? numbers?.season : nil
            let episode = meta.isSeries ? numbers?.episode : nil
            let ledgerRecord = player == .infuse
                && listedRuntime == nil
                && (!meta.isSeries || (season != nil && episode != nil))
                ? WatchProgressLedger.candidateRecord(
                    for: meta,
                    season: season,
                    episode: episode,
                    profileId: profileID
                )
                : nil
            let sessionDuration = ExternalPlaybackDuration.resolve(
                player: player,
                plexDuration: plexDuration,
                listedDuration: listedRuntime,
                meta: meta,
                season: season,
                episode: episode,
                ledgerRecord: ledgerRecord
            )
            externalSession = ExternalPlaybackSession(
                id: id,
                meta: meta.persistenceSnapshot,
                sourceURL: url.absoluteString,
                season: season,
                episode: episode,
                // Plex has a Plex stream's exact length. A listed runtime
                // can be minutes off.
                duration: sessionDuration,
                profileID: profileID,
                collectionContext: provenance,
                startPosition: resumeFrom
            )
            successCallback = URL(string: "nuvio-tv://external-playback/\(id)")
            errorCallback = URL(string: "nuvio-tv://external-playback/error/\(id)")
        } else {
            externalSession = nil
            successCallback = nil
            errorCallback = nil
        }

        // Hand off to the external app only when it is actually installed
        // (`canOpenURL` needs its scheme in LSApplicationQueriesSchemes); if it
        // isn't, fall through to the built-in player instead of a dead launch.
        let episodeTitle = isActionPlaybackSession ? nil : (playbackCurrentEpisode?.title ?? (meta.isSeries ? subtitle : nil))
        let mediaFilename = filename ?? ExternalPlayer.mediaFilename(
            meta: meta,
            season: meta.isSeries ? numbers?.season : nil,
            episode: meta.isSeries ? numbers?.episode : nil,
            episodeTitle: episodeTitle
        )

        if !isStandalonePlaybackSession,
           url.scheme?.lowercased() != "smb",
           let launchURL = player.launchURL(
               for: PlexPlaybackSync.shared.urlForExternalPlayer(url),
               filename: mediaFilename,
               subtitleURLs: subtitleURLs,
               position: resumeFrom,
               title: ExternalPlayer.displayTitle(
                   name: meta.name,
                   season: meta.isSeries ? numbers?.season : nil,
                   episode: meta.isSeries ? numbers?.episode : nil,
                   episodeTitle: episodeTitle
               ),
               successURL: successCallback,
               errorURL: errorCallback
           ),
           UIApplication.shared.canOpenURL(launchURL) {
            IPTVLivePreviewHandoffStore.shared.discard()
            IPTVLivePreviewHandoffStore.shared.endFullscreenSessionWithoutReturn()
            PlaybackStartupTiming.cancel(token: startupBenchmarkToken)
            if let externalSession {
                ExternalPlaybackSessionStore.save(externalSession)
            }
            ExternalPlayerReturn.markOpened(profileID: profileViewModel.activeProfile?.id)
            UIApplication.shared.open(launchURL, options: [:]) { opened in
                // Nuvio stays in front when the player doesn't open, so its
                // next return isn't from the player.
                if !opened { ExternalPlayerReturn.clear() }
            }
            return
        }

        presentBuiltInPlayer(
            url: url,
            meta: meta,
            subtitle: subtitle,
            httpHeaders: httpHeaders,
            externalSubtitles: externalSubtitles,
            resumeFrom: isActionPlaybackSession ? nil : resumeFrom,
            origin: origin,
            cacheFileIdentity: cacheFileIdentity,
            filename: filename,
            videoSize: videoSize,
            videoHash: videoHash,
            startupBenchmarkToken: startupBenchmarkToken,
            sourceID: sourceID,
            collectionContext: provenance,
            liveProgrammes: liveProgrammes
        )
    }

    /// Host from Details without starting a stream. The server owns room-code
    /// generation; membership and uncertain outcomes stay in WatchPartyService.
    private func createWatchPartyFromDetails(meta: NuvioMeta, episode: NuvioVideo?) {
        guard WatchPartyConfiguration.isEnabled, case .details = activeScreen else { return }
        guard let service = watchPartyOwner.service, partyLaunchTask == nil else { return }
        guard authManager.isAuthenticated, !authManager.sessionNeedsReauthentication,
              profileViewModel.activeProfile != nil else {
            selectedTab = .party
            activeScreen = .main
            return
        }
        if service.session?.party != nil {
            selectedTab = .party
            activeScreen = .main
            return
        }
        guard !service.busy, !service.membershipOutcomeUncertain else {
            watchPartyOwner.message = "Check your previous room request before creating another."
            selectedTab = .party
            activeScreen = .main
            return
        }
        let media: WatchPartyMedia
        do {
            media = try WatchPartyLaunchPolicy.mediaForDetails(meta, episode: episode)
        } catch {
            watchPartyOwner.message = "Choose a valid movie or a specific episode to host a room."
            return
        }
        watchPartyOwner.message = nil
        let destination = PartyDetailsDestination(
            screen: activeScreen, tab: selectedTab, backStack: detailsBackStack,
            returnDestination: detailsReturnDestination, collectionContext: detailsCollectionContext,
            libraryWatchedContext: detailsLibraryWatchedContext
        )
        let detailsGeneration = detailsDidDisappearGeneration
        partyDetailsOrigin = nil
        let mark = UUID()
        partyLaunchID = mark
        partyLaunchTask = Task { @MainActor in
            defer { if partyLaunchID == mark { partyLaunchTask = nil } }
            do {
                try await service.create(media: media, playback: nil)
                guard !Task.isCancelled, partyLaunchID == mark,
                      watchPartyOwner.service === service,
                      activeScreen == destination.screen,
                      detailsDidDisappearGeneration == detailsGeneration else { return }
                rememberPartyDetailsOrigin(destination, media: media, service: service)
                creatingParty = false
                choosingPartySource = false
                partyLaunchTask = nil
                selectedTab = .party
                activeScreen = .main
            } catch {
                guard !Task.isCancelled, partyLaunchID == mark,
                      watchPartyOwner.service === service,
                      activeScreen == destination.screen,
                      detailsDidDisappearGeneration == detailsGeneration else { return }
                rememberPartyDetailsOrigin(destination, media: media, service: service)
                watchPartyOwner.message = L10n.string("party_error_could_not_create", fallback: "Watch Party could not create the room. Check the room status before retrying.")
                partyLaunchTask = nil
                selectedTab = .party
                activeScreen = .main
            }
        }
    }

    private func rememberPartyDetailsOrigin(_ destination: PartyDetailsDestination,
                                            media: WatchPartyMedia, service: WatchPartyService) {
        guard watchPartyOwner.service === service,
              let context = service.session?.playbackContext,
              service.isCurrent(context.request), context.mediaKey == media.key else { return }
        partyDetailsOrigin = PartyDetailsOrigin(context: context, media: media, destination: destination)
    }

    private var partyDetailsBackdrop: WatchPartyMedia? {
        guard let origin = partyDetailsOrigin, let service = watchPartyOwner.service,
              service.isCurrent(origin.context.request),
              let current = service.session?.playbackContext,
              WatchPartyDetailsPresentationPolicy.sameMembership(origin.context, current) else { return nil }
        return origin.media
    }

    private func didExitWatchPartyRoom(_ context: WatchPartyPlaybackContext) {
        guard let origin = partyDetailsOrigin,
              WatchPartyDetailsPresentationPolicy.sameMembership(origin.context, context) else { return }
        partyDetailsOrigin = nil
        guard let service = watchPartyOwner.service, service.isCurrent(context.request),
              service.session?.party == nil, activeScreen == .main, selectedTab == .party else { return }
        creatingParty = false; choosingPartySource = false
        pendingDetailsPlaybackRequestID = nil
        reopenStreamPickerOnDetails = false
        reopenStreamPickerResumePosition = nil
        reopenStreamPickerEpisode = nil
        detailsBackStack = origin.destination.backStack
        detailsReturnDestination = origin.destination.returnDestination
        detailsCollectionContext = origin.destination.collectionContext
        detailsLibraryWatchedContext = origin.destination.libraryWatchedContext
        selectedTab = origin.destination.tab
        withAnimation(.easeInOut(duration: 0.24)) {
            activeScreen = origin.destination.screen
        }
    }

    private func launchPartyPlayback(
        url: URL, meta: NuvioMeta, subtitle: String, httpHeaders: [String: String],
        externalSubtitles: [NuvioSubtitle], cacheFileIdentity: PlaybackCacheFileIdentity?,
        filename: String?, videoSize: Int64?, videoHash: String?,
        startupBenchmarkToken: UUID?, sourceID: String?
    ) {
        guard let service = watchPartyOwner.service else { return }
        let createsRoom = creatingParty
        let roomMedia = service.session?.party?.media
        let episode = meta.isSeries ? playbackCurrentEpisode : nil
        // Keep validation inside the launch task so its existing catch path
        // releases startup timing and any resolved torrent on failure.
        let mediaResult = Result {
            try WatchPartyLaunchPolicy.mediaForPlayback(
                meta, episode: episode, room: roomMedia
            )
        }
        partyLaunchTask?.cancel()
        let mark = UUID()
        partyLaunchID = mark
        partyLaunchTask = Task { @MainActor in
            defer { if partyLaunchID == mark { partyLaunchTask = nil } }
            do {
                let media = try mediaResult.get()
                try WatchPartyLaunchPolicy.validate(media)
                if createsRoom { try await service.create(media: media) }
                try Task.checkCancellation()
                guard partyLaunchID == mark, watchPartyOwner.service === service,
                      let current = service.session?.party?.media else { throw WatchPartyPlaybackRuntimeError.staleContext }
                try WatchPartyLaunchPolicy.validateSelection(media, room: current)
                let presentation = try watchPartyOwner.preparePlayback(media: current)
                creatingParty = false; choosingPartySource = false
                presentBuiltInPlayer(url: url, meta: meta, subtitle: subtitle, httpHeaders: httpHeaders,
                    externalSubtitles: externalSubtitles, resumeFrom: nil, origin: .main,
                    cacheFileIdentity: cacheFileIdentity, filename: filename, videoSize: videoSize,
                    videoHash: videoHash, startupBenchmarkToken: startupBenchmarkToken,
                    sourceID: sourceID, party: presentation)
            } catch {
                PlaybackStartupTiming.cancel(token: startupBenchmarkToken)
                if PictureInPictureManager.shared.activeCoordinator?.torrentStreamSourceURL != url {
                    await TorrentEngineManager.shared.stopActiveStream(for: url)
                    await UsenetEngineManager.shared.stopActiveStream(for: url)
                }
                guard partyLaunchID == mark, !Task.isCancelled else { return }
                watchPartyOwner.message = error is WatchPartyLaunchError
                    ? "That title or episode doesn't match the room. Choose the matching entry; you can use any source."
                    : "Watch Party could not start. Check the room status and choose your source again."
                selectedTab = .party; activeScreen = .main
            }
        }
    }

    @MainActor
    private func changeWatchPartyEpisode(
        _ episode: NuvioVideo,
        prepared: PreparedNextStream,
        sourceViewModel: PlayerViewModel,
        expectedPresentationID: UUID,
        expectedSurfaceID: UUID,
        meta: NuvioMeta
    ) async -> Bool {
        guard activeScreen.isPlayer, playerSurfaceID == expectedSurfaceID,
              playbackPartyID == expectedPresentationID,
              let presentation = watchPartyOwner.presentation,
              presentation.id == expectedPresentationID,
              presentation.mount.isCurrent,
              presentation.mount.viewModel === sourceViewModel,
              let service = watchPartyOwner.service,
              let room = service.session,
              room.connection == .ready,
              room.playbackContext == presentation.context,
              room.party?.hostMemberID == room.memberID else { return false }

        let startupToken = sourceViewModel.startupBenchmarkToken
        var nextStartupToken: UUID?
        do {
            let media = try WatchPartyLaunchPolicy.mediaForPlayback(
                meta, episode: episode, room: room.party?.media
            )
            try await watchPartyOwner.updateRoomMedia(media)
            try Task.checkCancellation()
            guard watchPartyOwner.service === service, service.session === room,
                  room.connection == .ready, room.party?.media.key == media.key,
                  activeScreen.isPlayer, playerSurfaceID == expectedSurfaceID else {
                throw WatchPartyPlaybackRuntimeError.staleContext
            }

            playbackCurrentEpisode = episode
            PlaybackStartupTiming.cancel(token: startupToken)
            nextStartupToken = PlaybackStartupTiming.start(title: meta.name)
            let nextPresentation = try watchPartyOwner.preparePlayback(media: media)
            presentBuiltInPlayer(
                url: prepared.url,
                meta: meta,
                subtitle: prepared.subtitleLine,
                httpHeaders: prepared.httpHeaders,
                externalSubtitles: prepared.subtitles,
                resumeFrom: nil,
                origin: playbackOrigin,
                cacheFileIdentity: prepared.cacheFileIdentity,
                filename: prepared.filename,
                videoSize: prepared.videoSize,
                videoHash: prepared.videoHash,
                startupBenchmarkToken: nextStartupToken,
                sourceID: prepared.sourceID,
                party: nextPresentation
            )
            return true
        } catch {
            PlaybackStartupTiming.cancel(token: startupToken)
            PlaybackStartupTiming.cancel(token: nextStartupToken)
            guard activeScreen.isPlayer, playerSurfaceID == expectedSurfaceID,
                  playbackPartyID == expectedPresentationID else { return false }
            if watchPartyOwner.presentation?.id == expectedPresentationID {
                watchPartyOwner.message = "Couldn't change the Watch Party episode. Try again."
            } else {
                playbackPartyID = nil
                selectedTab = .party
                activeScreen = .main
            }
            return false
        }
    }

    @MainActor
    private func handleIncomingMediaTransitionChange(_ transitionID: UUID?) {
        guard let transitionID,
              let transition = watchPartyOwner.incomingMediaTransition,
              transition.id == transitionID else { return }
        guard case let .player(_, meta, _, _, _, _) = activeScreen else {
            watchPartyOwner.cancelIncomingMediaTransition(transitionID)
            return
        }
        let expectedSurfaceID = playerSurfaceID
        Task { @MainActor in
            await handleIncomingWatchPartyMediaTransition(
                transition, expectedSurfaceID: expectedSurfaceID, meta: meta
            )
        }
    }

    @MainActor
    private func completeIncomingWatchPartyEpisode(
        transitionID: UUID,
        context: WatchPartyPlaybackContext,
        media: WatchPartyMedia,
        episode: NuvioVideo,
        prepared: PreparedNextStream,
        startupToken: UUID,
        expectedSurfaceID: UUID,
        meta: NuvioMeta
    ) async -> Bool {
        guard activeScreen.isPlayer, playerSurfaceID == expectedSurfaceID,
              watchPartyOwner.isCurrentIncomingMediaTransition(transitionID, context: context),
              let service = watchPartyOwner.service,
              let room = service.session,
              room.connection == .ready,
              room.playbackContext == context,
              room.party?.media.key == media.key,
              context.mediaKey == media.key else { return false }

        do {
            let presentation = try watchPartyOwner.preparePlayback(media: media)
            playbackCurrentEpisode = episode
            presentBuiltInPlayer(
                url: prepared.url,
                meta: meta,
                subtitle: prepared.subtitleLine,
                httpHeaders: prepared.httpHeaders,
                externalSubtitles: prepared.subtitles,
                resumeFrom: nil,
                origin: playbackOrigin,
                cacheFileIdentity: prepared.cacheFileIdentity,
                filename: prepared.filename,
                videoSize: prepared.videoSize,
                videoHash: prepared.videoHash,
                startupBenchmarkToken: startupToken,
                sourceID: prepared.sourceID,
                party: presentation
            )
            watchPartyOwner.completeIncomingMediaTransition(transitionID, context: context)
            return true
        } catch {
            PlaybackStartupTiming.cancel(token: startupToken)
            return false
        }
    }

    @MainActor
    private func handleIncomingWatchPartyMediaTransition(
        _ transition: WatchPartyAppOwner.IncomingMediaTransition,
        expectedSurfaceID: UUID,
        meta: NuvioMeta
    ) async {
        let id = transition.id
        let context = transition.context
        let viewModel = transition.viewModel
        guard activeScreen.isPlayer, playerSurfaceID == expectedSurfaceID,
              watchPartyOwner.isCurrentIncomingMediaTransition(id, context: context) else {
            watchPartyOwner.cancelIncomingMediaTransition(id)
            return
        }
        guard let plan = transition.plan,
              let service = watchPartyOwner.service,
              let room = service.session else {
            if !watchPartyOwner.showWatchPartyAfterIncomingMediaTransition(id) {
                selectedTab = .party
                activeScreen = .main
            }
            return
        }

        let isCurrent: @MainActor () -> Bool = {
            activeScreen.isPlayer && playerSurfaceID == expectedSurfaceID
                && watchPartyOwner.isCurrentIncomingMediaTransition(id, context: context)
        }
        let waitUntilReady: @MainActor () async -> Bool = {
            let deadline = Date().addingTimeInterval(20)
            while service.session === room, room.connection != .ready {
                guard !Task.isCancelled, isCurrent(),
                      Date() < deadline else { return false }
                do { try await Task.sleep(nanoseconds: 100_000_000) }
                catch { return false }
            }
            return !Task.isCancelled && isCurrent()
        }
        let resolved = await viewModel.resolveIncomingWatchPartyEpisode(
            plan, media: transition.media, context: context,
            transitionID: id, isCurrent: isCurrent,
            waitUntilReady: waitUntilReady
        )
        guard watchPartyOwner.incomingMediaTransition?.id == id else { return }
        guard activeScreen.isPlayer, playerSurfaceID == expectedSurfaceID else {
            watchPartyOwner.cancelIncomingMediaTransition(id)
            return
        }
        if !resolved {
            if !watchPartyOwner.showWatchPartyAfterIncomingMediaTransition(id) {
                selectedTab = .party
                activeScreen = .main
            }
        }
    }

    private func watchPartyMedia(
        for meta: NuvioMeta,
        episode: NuvioVideo? = nil,
        matchingRoom: WatchPartyMedia? = nil
    ) -> WatchPartyMedia {
        let identifiers = [meta.id, meta.imdbId].compactMap { $0 }
        let metaID = matchingRoom.flatMap { identifiers.contains($0.metaID) ? $0.metaID : nil }
            ?? meta.imdbId ?? meta.id
        let mediaType = meta.isSeries ? "series" : "movie"
        return WatchPartyMedia(
            type: mediaType,
            metaID: metaID,
            metaType: mediaType,
            videoID: episode?.id,
            season: episode?.season,
            episode: episode?.episode,
            title: meta.name,
            episodeTitle: episode?.title,
            description: meta.description,
            poster: meta.posterUrl,
            background: meta.backgroundUrl,
            logo: meta.logoUrl
        )
    }

    private func createWatchPartyRoom(media: WatchPartyMedia) {
        guard WatchPartyConfiguration.isEnabled else {
            creatingParty = false
            return
        }
        guard creatingParty, partyLaunchTask == nil else { return }
        guard let service = watchPartyOwner.service else {
            creatingParty = false
            watchPartyOwner.message = "Watch Party is unavailable on this server."
            selectedTab = .party; activeScreen = .main
            return
        }

        let mark = UUID()
        partyLaunchID = mark
        partyLaunchTask = Task { @MainActor in
            defer { if partyLaunchID == mark { partyLaunchTask = nil } }
            do {
                try WatchPartyLaunchPolicy.validate(media)
                try await service.create(media: media)
                try Task.checkCancellation()
                guard partyLaunchID == mark, watchPartyOwner.service === service,
                      let roomMedia = service.session?.party?.media else {
                    throw WatchPartyPlaybackRuntimeError.staleContext
                }
                try WatchPartyLaunchPolicy.validateSelection(media, room: roomMedia)

                creatingParty = false
                choosingPartySource = false
                watchPartyOwner.message = nil
                partyLaunchTask = nil
                selectedTab = .party
                activeScreen = .main
            } catch {
                guard partyLaunchID == mark, !Task.isCancelled else { return }
                creatingParty = false
                choosingPartySource = false
                watchPartyOwner.message = error is WatchPartyLaunchError
                    ? "That title or episode isn't supported for a Watch Party."
                    : "Watch Party could not be created. Check the room status and try again."
                partyLaunchTask = nil
                selectedTab = .party
                activeScreen = .main
            }
        }
    }

    private func chooseWatchPartySharedSource(_ stream: WatchPartyStream) {
        guard WatchPartyConfiguration.isEnabled, activeScreen == .main, selectedTab == .party,
              partyLaunchTask == nil, let service = watchPartyOwner.service,
              !service.busy, let room = service.session,
              let context = room.playbackContext, let media = room.party?.media,
              let memberID = room.memberID, let hostID = room.party?.hostMemberID,
              memberID != hostID, service.isCurrent(context.request) else { return }
        let selection: WatchPartySharedStreamSelection
        do { selection = try room.selectSharedStream(stream) }
        catch {
            watchPartyOwner.message = "The shared source changed or is unavailable. Ask the host to share again, or choose your own source."
            return
        }
        watchPartyOwner.message = nil
        let mark = UUID()
        let navigationRevision = partySourceNavigationRevision
        partyLaunchID = mark
        partyLaunchTask = Task { @MainActor in
            defer { if partyLaunchID == mark { partyLaunchTask = nil } }
            // Revalidate the accepted membership and exact source revision after metadata loading.
            // There is no source-URL probe, automatic playback, resend or persistence here.
            let isCurrent = {
                !Task.isCancelled && partyLaunchID == mark && activeScreen == .main
                    && partySourceNavigationRevision == navigationRevision
                    && selectedTab == .party && watchPartyOwner.service === service
                    && service.session === room && service.isCurrent(context.request)
                    && room.playbackContext == context
                    && room.isCurrentSharedStreamSelection(selection)
            }
            do {
                let target = try await WatchPartySharedPlaybackResolver.resolve(
                    stream: selection.candidate.metadata, room: media, isCurrent: isCurrent,
                    loadMetadata: { id, type in
                        try await CinemetaCatalogRepository().getMetadata(id: id, type: type)
                    }
                )
                guard isCurrent() else { return }
                let presentation = try watchPartyOwner.preparePlayback(media: media)
                presentation.mount.viewModel.markWatchPartySharedSource()
                creatingParty = false; choosingPartySource = false
                playbackIsActionPlaybackSession = false
                playbackEpisodes = target.meta.isSeries ? (target.meta.videos ?? []) : []
                playbackCurrentEpisode = target.episode
                reopenStreamPickerOnDetails = false
                reopenStreamPickerEpisode = nil
                reopenStreamPickerResumePosition = nil
                pendingDetailsPlaybackRequestID = nil
                let subtitle = target.episode.map { "S\($0.season) · E\($0.episode) · \($0.title)" } ?? ""
                presentBuiltInPlayer(
                    url: target.url, meta: target.meta, subtitle: subtitle,
                    httpHeaders: target.stream.headers, externalSubtitles: [], resumeFrom: nil,
                    origin: .main, filename: target.stream.filename, videoSize: target.stream.videoSize,
                    party: presentation
                )
            } catch {
                guard isCurrent() else { return }
                if error as? WatchPartySharedPlaybackError == .unsupportedResponseHeaders {
                    watchPartyOwner.message = "This shared source needs unsupported response headers. Choose your own source."
                } else if error as? WatchPartySharedPlaybackError == .missingEpisode {
                    watchPartyOwner.message = "The room's exact episode is unavailable in your catalog. Choose your own source."
                } else {
                    watchPartyOwner.message = "The shared source could not be prepared for this title or episode. Ask the host to share again, or choose your own source."
                }
            }
        }
    }

    private func presentBuiltInPlayer(
        url: URL,
        meta: NuvioMeta,
        subtitle: String,
        httpHeaders: [String: String],
        externalSubtitles: [NuvioSubtitle],
        resumeFrom: Double?,
        origin: PlaybackOrigin,
        cacheFileIdentity: PlaybackCacheFileIdentity? = nil,
        filename: String? = nil,
        videoSize: Int64? = nil,
        videoHash: String? = nil,
        startupBenchmarkToken: UUID? = nil,
        sourceID: String? = nil,
        collectionContext: CollectionPlaybackContext? = nil,
        party: WatchPartyAppOwner.Presentation? = nil,
        liveProgrammes: [IPTVProgramme] = [],
        animated: Bool = true
    ) {
        if party == nil {
            partyLaunchID = UUID()
            partyLaunchTask?.cancel(); partyLaunchTask = nil
            watchPartyOwner.finishPlayback()
        }
        playbackPartyID = party?.id
        if let party, PictureInPictureManager.shared.activeCoordinator !== party.mount.viewModel.sessionCoordinator {
            PictureInPictureManager.shared.invalidateSession()
        }
        if PictureInPictureManager.shared.isPictureInPictureActive,
           PictureInPictureManager.shared.activeContext?.url != url {
            PictureInPictureManager.shared.invalidateSession()
        }
        if origin != .liveTV {
            IPTVLivePlaybackBridge.shared.clear()
        }
        playbackOrigin = origin
        playbackLiveProgrammes = liveProgrammes
        playbackCollectionContext = collectionContext
        playbackLibraryWatchedContext = DetailsNavigationContextTransition.playbackContext(
            origin: origin,
            currentLibraryWatchedContext: detailsLibraryWatchedContext
        )
        if origin == .main {
            // Direct Continue Watching playback can return to Details for a
            // series, without calling openDetailsRoot first.
            detailsCollectionContext = collectionContext
        }
        playbackFilename = filename
        playbackSourceID = sourceID
        playbackVideoSize = videoSize
        playbackVideoHash = videoHash
        playbackCacheFileIdentity = cacheFileIdentity
        playbackStartupBenchmarkToken = startupBenchmarkToken
        playbackDidStart = false
        playerSurfaceID = UUID()
        let nextScreen: TVScreen = .player(
            url: url,
            meta: meta,
            subtitle: subtitle,
            httpHeaders: httpHeaders,
            externalSubtitles: externalSubtitles,
            resumeFrom: resumeFrom
        )
        if animated {
            withAnimation(.easeInOut(duration: 0.28)) {
                activeScreen = nextScreen
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                activeScreen = nextScreen
            }
        }
    }

    private func setupPictureInPicture() {
        PictureInPictureManager.shared.onDidLoseWatchPartyPiP = { coordinator in
            guard watchPartyOwner.owns(coordinator),
                  !activeScreen.isPlayer || UIApplication.shared.applicationState != .active else { return }
            watchPartyOwner.finishPlayback()
        }
        PictureInPictureManager.shared.onRestoreUI = { [self] context, completion in
            if watchPartyOwner.owns(PictureInPictureManager.shared.activeCoordinator) {
                guard let restored = watchPartyOwner.restorePlayback(for: PictureInPictureManager.shared.activeCoordinator) else {
                    completion(false)
                    watchPartyOwner.finishPlayback()
                    return
                }
                playbackPartyID = restored.id
            } else {
                guard PictureInPictureManager.shared.activeCoordinator?.aetherController?.isWatchPartyControlled != true else {
                    completion(false)
                    return
                }
                playbackPartyID = nil
            }
            withAnimation(.easeInOut(duration: 0.24)) {
                self.playbackIsActionPlaybackSession = false
                self.playerSurfaceID = UUID()
                self.playbackOrigin = context.playbackOrigin
                if context.playbackOrigin != .liveTV {
                    self.playbackLiveProgrammes = []
                }
                self.playbackCollectionContext = self.collectionContext(
                    id: context.meta.id, type: context.meta.type, resuming: true
                )
                self.playbackFilename = context.filename
                self.playbackSourceID = context.sourceID
                self.playbackVideoSize = context.videoSize
                self.playbackVideoHash = context.videoHash
                self.playbackCacheFileIdentity = context.cacheFileIdentity
                self.playbackEpisodes = context.episodes
                self.playbackCurrentEpisode = context.currentEpisode
                self.activeScreen = .player(
                    url: context.url,
                    meta: context.meta,
                    subtitle: context.subtitle,
                    httpHeaders: context.httpHeaders,
                    externalSubtitles: context.externalSubtitles,
                    resumeFrom: context.resumeFrom
                )
            }
            completion(true)
        }

        PictureInPictureManager.shared.onDidStopPiPWithoutRestoring = {
            if watchPartyOwner.owns(PictureInPictureManager.shared.activeCoordinator) {
                watchPartyOwner.finishPlayback()
                return
            }
            if let coordinator = PictureInPictureManager.shared.activeCoordinator {
                PlaybackWakeLock.release(ownerID: coordinator.wakeLockOwnerID)
            }
            let sourceURL = PictureInPictureManager.shared.activeCoordinator?.torrentStreamSourceURL
            Task {
                guard let sourceURL else { return }
                await TorrentEngineManager.shared.stopActiveStream(for: sourceURL)
                await UsenetEngineManager.shared.stopActiveStream(for: sourceURL)
            }
        }
    }

    /// The persistent tab view plus any Details/Player overlay. Keeping the tab
    /// view here (never swapped out) is what preserves Home's state across the
    /// details push. The tab view is disabled while an overlay is up so focus
    /// can't bleed to the cards behind it; re-enabling on return hands focus
    /// back to the card the user left on.
    @ViewBuilder
    private var appContainer: some View {
        ZStack {
            mainTabView
                .disabled(shouldDisableHomeContent)
                // `.disabled` stops the tab *content* from taking focus, but the
                // sidebar/tab bar itself can still attract the focus engine while
                // an overlay is settling; focus landing there un-highlights the
                // overlay's seeded item and makes the next Menu press suspend the
                // app (system behaviour for Menu on a root tab bar). Alpha-0
                // views are unfocusable, so fading the tab view out while it's
                // covered keeps focus inside the overlay. It stays mounted, so
                // Home's state and focus memory survive for the return trip.
                // The card quick-actions menu is the exception: it floats a
                // liquid-glass panel *over* a still-visible Home, so the tab view
                // stays on screen (fading it to black would leave the glass
                // nothing to refract) — it's only `.disabled` so its cards can't
                // steal focus, and the menu re-grabs focus if the engine drifts.
                .opacity(fullScreenOverlayPresented ? 0 : 1)
                // Going back from Details, Home is there again at once, under Details as it
                // fades out. Fading in while Details faded out, both were half see-through
                // midway and the dark background showed through: a blink. (Going in, Details
                // covers Home at once anyway.)
                .transaction(value: isDetailsScreenShown) { transaction in
                    transaction.animation = nil
                }

            if case .details(let contentId, let contentType) = activeScreen {
                detailsScreen(contentId: contentId, contentType: contentType)
                    .id("\(contentType):\(contentId)")
                    .modifier(LeavingScreenModifier(isLeaving: isLeavingDetailsForHome))
                    .transition(.steadyDetailsScreen)
                    .onDisappear {
                        detailsDidDisappearGeneration &+= 1
                    }
                    .zIndex(1)
            }

            if case .player(let url, let meta, let subtitle, let httpHeaders, let externalSubtitles, let resumeFrom) = activeScreen {
                playerScreen(
                    url: url,
                    meta: meta,
                    subtitle: subtitle,
                    httpHeaders: httpHeaders,
                    externalSubtitles: externalSubtitles,
                    resumeFrom: resumeFrom,
                    startupBenchmarkToken: playbackStartupBenchmarkToken
                )
                .transition(.leavingScreen)
                .onDisappear {
                    detailsDidDisappearGeneration &+= 1
                }
                .zIndex(2)
            }

            if case .liveMultiview(let id) = activeScreen,
               let multiviewContext = activeMultiviewContext,
               multiviewContext.id == id {
                IPTVMultiviewScreen(
                    context: multiviewContext,
                    onWatchFullScreen: { session in
                        launchFullScreenFromMultiview(session)
                    },
                    onExit: { previewHandoff in
                        exitMultiviewToLiveTV(previewHandoff: previewHandoff)
                    }
                )
                .ignoresSafeArea()
                .id(id)
                .onDisappear {
                    detailsDidDisappearGeneration &+= 1
                }
                .zIndex(2)
            }

            let showCloudLibrary = {
                if case .cloudLibrary = activeScreen { return true }
                if activeScreen.isPlayer, playbackOrigin == .cloudLibrary { return true }
                return false
            }()

            if showCloudLibrary {
                cloudLibraryScreen()
                    .disabled(activeScreen.isPlayer)
                    .transition(.leavingScreen)
                    .onDisappear {
                        detailsDidDisappearGeneration &+= 1
                    }
                    .zIndex(1)
            }

            if case .productionBrowse(let company) = activeScreen {
                ProductionBrowseView(
                    company: company,
                    onSelect: { title in
                        CinemetaCatalogRepository.cacheCatalogMetadata(title.asMeta)
                        withAnimation(.easeInOut(duration: 0.28)) {
                            if let ret = productionBrowseReturn {
                                // Keep the originating Details screen in the
                                // same navigation chain. Otherwise backing out
                                // of the selected title falls all the way home.
                                let transition = DetailsNavigationContextTransition.openingRelatedTitle(from: ret)
                                detailsBackStack.append(.details(transition.backStackEntry))
                                detailsLibraryWatchedContext = transition.activeLibraryWatchedContext
                                activeScreen = .details(id: title.id, type: title.type)
                            } else {
                                openDetailsRoot(id: title.id, type: title.type)
                            }
                            productionBrowseReturn = nil
                        }
                    },
                    onBack: {
                        withAnimation(.easeInOut(duration: 0.24)) {
                            if let ret = productionBrowseReturn {
                                pendingDetailsFocusRequest = ret
                                activeScreen = .details(id: ret.id, type: ret.type)
                                detailsLibraryWatchedContext = DetailsNavigationContextTransition.restoring(ret)
                            } else {
                                activeScreen = .main
                                detailsLibraryWatchedContext = nil
                            }
                            productionBrowseReturn = nil
                        }
                    }
                )
                .transition(.leavingScreen)
                .onDisappear {
                    detailsDidDisappearGeneration &+= 1
                }
                .zIndex(1)
            }

            if case .personBrowse(let person) = activeScreen {
                PersonBrowseView(
                    person: person,
                    onSelect: { title in
                        CinemetaCatalogRepository.cacheCatalogMetadata(title.asMeta)
                        withAnimation(.easeInOut(duration: 0.28)) {
                            detailsBackStack.append(.personBrowse(person))
                            activeScreen = .details(id: title.id, type: title.type)
                        }
                    },
                    onBack: { leaveDetails() }
                )
                .transition(.leavingScreen)
                .onDisappear {
                    detailsDidDisappearGeneration &+= 1
                }
                .zIndex(1)
            }

            if isResolvingContinueWatchingStream, let item = resolvingContinueWatchingItem {
                PlayerLoadingOverlay(
                    backdropUrl: item.meta.backgroundUrl ?? item.meta.landscapePosterUrl ?? item.meta.posterUrl,
                    logoUrl: item.meta.logoUrl,
                    title: item.meta.name,
                    message: continueWatchingLoadingMessage,
                    onDismiss: {
                        dismissOverlay()
                    },
                    // Settings → Player Interface → Loading Overlay.
                    spinnerOnly: ProfileSettings.current.object(forKey: SettingsKey.showLoadingOverlay) as? Bool == false
                )
                .transition(.leavingScreen)
                .onDisappear {
                    detailsDidDisappearGeneration &+= 1
                }
                .zIndex(3)
            }
        }
    }

    private var mainTabView: some View {
        TVMainTabView(
            selectedTab: $selectedTab,
            transientFolderStack: transientFolderStack,
            pushTransientFolder: { folder, title in
                pushTransientFolder(folder: folder, collectionTitle: title)
            },
            popTransientFolder: { popTransientFolder() },
            activeProfile: profileViewModel.activeProfile,
            searchViewModel: searchViewModel,
            netflixSearchViewModel: netflixSearchViewModel,
            libraryViewModel: libraryViewModel,
            homeStore: homeStore,
            homeCatalogRevision: syncManager.homeCatalogRevision,
            homeCollectionsRevision: syncManager.homeCollectionsRevision,
            isFullScreenOverlayPresented: fullScreenOverlayPresented,
            isDetailsOrPlayerOverlayPresented: isDetailsOrPlayerOverlayPresented,
            isVisibleCardMenuPresented: cardMenuMeta != nil,
            detailsDidDisappearGeneration: detailsDidDisappearGeneration,
            homeCatchesUp: isLeavingDetailsForHome,
            accountEmail: authManager.currentEmail,
            isAuthenticated: authManager.isAuthenticated,
            sessionNeedsReauthentication: authManager.sessionNeedsReauthentication,
            isProfileFocusPending: isPreparingProfile,
            profileGateGeneration: profileGateGeneration,
            onProfileGateReadinessChange: profileGateReadinessChanged,
            authManager: authManager,
            syncManager: syncManager,
            watchPartyOwner: watchPartyOwner,
            partyDetailsMedia: partyDetailsBackdrop,
            onPartyRoomExited: didExitWatchPartyRoom,
            onCreateParty: {
                partyDetailsOrigin = nil
                creatingParty = true; choosingPartySource = false
                reopenStreamPickerOnDetails = false
                reopenStreamPickerEpisode = nil
                reopenStreamPickerResumePosition = nil
                selectedTab = .search
            },
            onChoosePartySource: { media in
                // Honor upstream beta gating. Never detach the current player
                // for a stale or unauthorized Watch Party selection.
                guard WatchPartyConfiguration.isEnabled,
                      let room = watchPartyOwner.service?.session,
                      room.connection == .ready, room.membershipExit == nil,
                      let currentMedia = room.party?.media,
                      (try? WatchPartyLaunchPolicy.validateSelection(media, room: currentMedia)) != nil else {
                    watchPartyOwner.message = "The room or episode changed. Review the current room before choosing a source."
                    return
                }
                creatingParty = false; choosingPartySource = true
                watchPartyOwner.finishPlayback()
                reopenStreamPickerOnDetails = true
                if let season = media.season, let episode = media.episode {
                    reopenStreamPickerEpisode = NuvioVideo(
                        id: media.videoID ?? "\(media.metaID):\(season):\(episode)",
                        title: media.episodeTitle.flatMap { $0.isEmpty ? nil : $0 } ?? "Episode \(episode)",
                        season: season,
                        episode: episode
                    )
                } else {
                    reopenStreamPickerEpisode = nil
                }
                openDetailsRoot(id: media.metaID, type: media.metaType)
            },
            onChoosePartySharedSource: chooseWatchPartySharedSource,
            partyIsChoosing: creatingParty || choosingPartySource,
            onCancelPartySelection: {
                creatingParty = false; choosingPartySource = false
                partyLaunchID = UUID(); partyLaunchTask?.cancel(); partyLaunchTask = nil
            },
            onSwitchProfile: {
                // A fresh profile should get a fresh Home (different Continue
                // Watching, etc.), so drop the cached catalog.
                homeStore.reset()
                withAnimation(.easeInOut(duration: 0.28)) {
                    profileViewModel.activeProfile = nil
                    activeScreen = .profileSelection
                }
            },
            profiles: profileViewModel.profiles,
            onPickProfile: { profile in
                guard profile.id != profileViewModel.activeProfile?.id else { return }
                homeStore.reset()
                guard !profile.isPinProtected else {
                    // PIN entry lives on the who's-watching screen.
                    withAnimation(.easeInOut(duration: 0.28)) {
                        profileViewModel.activeProfile = nil
                        activeScreen = .profileSelection
                    }
                    return
                }
                profileViewModel.requestSwitch(to: profile)
                guard profileViewModel.activeProfile?.id == profile.id else { return }
                selectedTab = .home
                beginProfileGate()
            },
            onChangeProfileAvatar: { profileId, avatarId in
                profileViewModel.updateProfileAvatar(id: profileId, avatarId: avatarId)
                syncManager.syncProfilesAfterLocalEdit()
            },
            onChangeProfileBackground: { profileId, backgroundId, backgroundUrl in
                profileViewModel.updateProfileBackground(id: profileId, backgroundId: backgroundId, backgroundUrl: backgroundUrl)
                syncManager.syncProfilesAfterLocalEdit()
            },
            onChangeProfileName: { profileId, name in
                profileViewModel.updateProfileName(id: profileId, name: name)
                syncManager.syncProfilesAfterLocalEdit()
            },
            onChangeProfilePin: { profileId, pin, currentPin in
                if authManager.isAuthenticated {
                    return await syncManager.updateProfilePin(
                        profileId: profileId,
                        pin: pin,
                        currentPin: currentPin
                    )
                }
                return profileViewModel.updateProfilePin(id: profileId, pin: pin)
            },
            onVerifyProfilePin: { profileId, pin in
                if authManager.isAuthenticated {
                    return await syncManager.verifyProfilePin(profileId: profileId, pin: pin)
                }
                return profileViewModel.verifyProfilePin(id: profileId, pin: pin)
            },
            onSignIn: {
                authManager.requireLogin()
                homeStore.reset()
                withAnimation(.easeInOut(duration: 0.28)) {
                    selectedTab = .home
                    profileViewModel.activeProfile = nil
                    activeScreen = .login
                }
            },
            onSignOut: {
                // Order matters: signOut() flips auth state first so the sync
                // manager stops pushing before the local wipe below fires
                // store-changed notifications.
                authManager.signOut()
                profileViewModel.resetForSignedOut()
                homeStore.reset()
                libraryViewModel.loadLibrary()
                searchViewModel.clear()
                searchViewModel.clearRecent()
                netflixSearchViewModel.clear()
                netflixSearchViewModel.clearRecent()
                withAnimation(.easeInOut(duration: 0.28)) {
                    selectedTab = .home
                    profileViewModel.activeProfile = nil
                    activeScreen = .login
                }
            },
            onNavigateToDetails: { contentId, contentType in
                // Home defers its focus-restoration render until Details closes,
                // so every tab can now use the same presentation transaction.
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(
                        id: contentId, type: contentType,
                        collectionContext: collectionContext(id: contentId, type: contentType, folder: selectedCollectionFolder)
                    )
                }
            },
            onNavigateToLibraryDetails: { contentId, contentType, watchedContext in
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(
                        id: contentId,
                        type: contentType,
                        libraryWatchedContext: watchedContext
                    )
                }
            },
            onPlayTitle: { contentId, contentType in
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(
                        id: contentId, type: contentType, startPlayback: true,
                        collectionContext: collectionContext(id: contentId, type: contentType, folder: selectedCollectionFolder)
                    )
                }
            },
            onRequestAccountRefresh: { force in
                if force {
                    syncManager.forcePull()
                } else {
                    syncManager.refreshAccountIfIdle()
                }
            },
            onOpenCollectionFolder: { folder, collectionTitle in
                // Folders open as transient sidebar tabs under Home, not a
                // full-screen overlay. The STREAMING_SERVICE/STUDIO_FRANCHISE
                // nil-animation hand-off is no longer needed — tab selection
                // drives the native sidebar transition.
                pushTransientFolder(folder: folder, collectionTitle: collectionTitle)
            },
            onResumePlayback: { item in
                resumePlayback(item)
            },
            onNavigateToContinueWatchingDetails: { id, type in
                let resolvedId = Self.continueWatchingItem(forShelfID: id).map { item in
                    item.meta.id.lowercased().hasPrefix("cloud:") ? item.meta.streamId : id
                } ?? id
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(
                        id: resolvedId, type: type,
                        collectionContext: collectionContext(id: resolvedId, type: type, resuming: true)
                    )
                }
            },
            onPlayContinueWatchingManually: { item in
                playContinueWatchingManually(item)
            },
            onStartContinueWatchingFromBeginning: { item in
                resumePlayback(item, startFromBeginning: true)
            },
            onRemoveFromContinueWatching: { item in
                removeFromContinueWatching(item)
            },
            onLongPressCard: { meta in
                cardMenuReturnDestination = .main
                withAnimation(.easeInOut(duration: 0.2)) {
                    cardMenuMeta = meta
                }
            },
            onLongPressContinueWatching: { item in
                withAnimation(.easeInOut(duration: 0.2)) {
                    continueWatchingMenuItem = item
                }
            },
            onOpenCloudLibrary: {
                withAnimation(.easeInOut(duration: 0.28)) {
                    activeScreen = .cloudLibrary
                }
            },
            onPlayCloudFile: { selection in
                playCloudSelection(selection)
            },
            onPlayLiveChannel: { url, meta, headers, liveProgrammes in
                playbackEpisodes = []
                playbackCurrentEpisode = nil
                presentPlayback(
                    url: url,
                    meta: meta,
                    subtitle: "",
                    externalSubtitles: [],
                    resumeFrom: nil,
                    httpHeaders: headers,
                    origin: .liveTV,
                    filename: meta.name,
                    liveProgrammes: liveProgrammes
                )
            },
            onPlayVODItem: { url, meta, headers, subtitle, currentEpisode, episodes in
                playbackEpisodes = episodes
                playbackCurrentEpisode = currentEpisode
                presentPlayback(
                    url: url,
                    meta: meta,
                    subtitle: subtitle,
                    externalSubtitles: [],
                    resumeFrom: nil,
                    httpHeaders: headers,
                    origin: .liveTV,
                    filename: meta.name
                )
            },
            onOpenLiveMultiview: { context in
                openLiveMultiview(context, animated: true)
            },
            onOpenCalendarEntry: { entry in
                openCalendarEntry(entry)
            }
        )
    }

    /// Opens a calendar entry: a movie's details, or a series' details with
    /// the entry's episode selected.
    private func openCalendarEntry(_ entry: CalendarEntry) {
        let type = entry.itemType.isEmpty ? (entry.kind == .series ? "series" : "movie") : entry.itemType
        let focus = entry.seasonNumber.flatMap { season in
            entry.episodeNumber.map {
                DetailsEpisodeFocus(metaID: entry.itemId, season: season, episode: $0, airDate: entry.date)
            }
        }
        withAnimation(.easeInOut(duration: 0.28)) {
            openDetailsRoot(id: entry.itemId, type: type, focusEpisode: focus)
        }
    }

    private func detailsScreen(contentId: String, contentType: String) -> some View {
        let provenance = detailsCollectionContext
        let focusRestoreEntry: DetailsNavigationEntry? = pendingDetailsFocusRequest.flatMap { entry in
            guard entry.id == contentId,
                  entry.type == contentType,
                  entry.focusTarget != nil else {
                return nil
            }
            return entry
        }
        return DetailsScreen(
            id: contentId,
            type: contentType,
            libraryWatchedContext: detailsLibraryWatchedContext,
            repository: CinemetaCatalogRepository(),
            initialRelatedItemsSnapshot: focusRestoreEntry?.relatedItemsSnapshot,
            initialFocusTarget: focusRestoreEntry?.focusTarget,
            onFocusRequestFinished: { focusedTarget in
                guard pendingDetailsFocusRequest?.id == contentId,
                      pendingDetailsFocusRequest?.type == contentType,
                      pendingDetailsFocusRequest?.focusTarget == focusedTarget else { return }
                pendingDetailsFocusRequest = nil
            },
            initialPlaybackRequestID: pendingDetailsPlaybackRequestID,
            onInitialPlaybackRequestConsumed: { requestID in
                guard pendingDetailsPlaybackRequestID == requestID else { return }
                pendingDetailsPlaybackRequestID = nil
            },
            initiallyPresentStreamPicker: reopenStreamPickerOnDetails,
            initialStreamPickerEpisode: reopenStreamPickerEpisode,
            initialStreamPickerResumePosition: reopenStreamPickerResumePosition,
            initialFocusEpisode: detailsFocusEpisode.flatMap { $0.metaID == contentId ? $0 : nil },
            onInitialStreamPickerPresented: {
                reopenStreamPickerOnDetails = false
                reopenStreamPickerEpisode = nil
                reopenStreamPickerResumePosition = nil
            },
            onWatchPartyMovieReady: { meta in
                guard creatingParty, !meta.isSeries else { return }
                createWatchPartyRoom(media: watchPartyMedia(for: meta))
            },
            creatingWatchPartyRoom: creatingParty,
            onWatchPartyMediaSelected: { meta, episode in
                guard creatingParty else { return }
                createWatchPartyRoom(media: watchPartyMedia(for: meta, episode: episode))
            },
            onPlayClick: { streamUrlString, httpHeaders, meta, subtitle, externalSubtitles, currentEpisode, episodes, player, cacheFileIdentity, filename, videoSize, videoHash, resumeFrom, startupToken, sourceID, isActionPlaybackSession in
                if let url = URL(string: streamUrlString) {
                    let isTrailer = subtitle == PlaybackMarkers.trailerSubtitle
                    reopenStreamPickerOnDetails = false
                    reopenStreamPickerEpisode = nil
                    reopenStreamPickerResumePosition = nil
                    playbackEpisodes = episodes
                    playbackCurrentEpisode = currentEpisode
                    presentPlayback(
                        url: url,
                        meta: meta,
                        subtitle: subtitle,
                        externalSubtitles: externalSubtitles,
                        resumeFrom: isActionPlaybackSession ? nil : (isTrailer ? resumeFrom : (resumeFrom ?? Self.resumePosition(for: meta, episode: currentEpisode))),
                        httpHeaders: httpHeaders,
                        origin: .details,
                        customPlayer: player,
                        cacheFileIdentity: cacheFileIdentity,
                        filename: filename,
                        videoSize: videoSize,
                        videoHash: videoHash,
                        startupBenchmarkToken: startupToken,
                        sourceID: sourceID,
                        collectionContext: provenance,
                        isActionPlaybackSession: isActionPlaybackSession
                    )
                } else {
                    PlaybackStartupTiming.cancel(token: startupToken)
                }
            },
            onBack: { leaveDetails() },
            onCreateWatchParty: WatchPartyConfiguration.isEnabled ? { meta, episode in
                createWatchPartyFromDetails(meta: meta, episode: episode)
            } : nil,
            onOpenTitle: { nextId, nextType, focusTarget, displayedRelatedItems, displayedPeople, displayedCompanies, displayedSimklRatings, displayedCollection in
                pendingDetailsFocusRequest = nil
                var relatedSnapshot: DetailsRelatedItemsSnapshot? = nil
                if let focusTarget, let displayedRelatedItems {
                    relatedSnapshot = DetailsRelatedItemsSnapshot.capture(
                        parentID: contentId,
                        parentType: contentType,
                        focusTarget: focusTarget,
                        items: displayedRelatedItems,
                        people: displayedPeople,
                        companies: displayedCompanies,
                        simklRatings: displayedSimklRatings,
                        collection: displayedCollection
                    )
                }
                let transition = DetailsNavigationContextTransition.pushingCurrentDetails(
                    id: contentId,
                    type: contentType,
                    libraryWatchedContext: detailsLibraryWatchedContext,
                    focusTarget: relatedSnapshot == nil ? nil : focusTarget,
                    relatedItemsSnapshot: relatedSnapshot
                )
                detailsBackStack.append(.details(transition.backStackEntry))
                detailsLibraryWatchedContext = transition.activeLibraryWatchedContext
                withAnimation(.easeInOut(duration: 0.28)) {
                    activeScreen = .details(id: nextId, type: nextType)
                }
            },
            onOpenProduction: { company, focusTarget, displayedRelatedItems, displayedPeople, displayedCompanies, displayedSimklRatings in
                pendingDetailsFocusRequest = nil
                var relatedSnapshot: DetailsRelatedItemsSnapshot? = nil
                if let focusTarget {
                    relatedSnapshot = DetailsRelatedItemsSnapshot.capture(
                        parentID: contentId,
                        parentType: contentType,
                        focusTarget: focusTarget,
                        items: displayedRelatedItems ?? [],
                        people: displayedPeople,
                        companies: displayedCompanies,
                        simklRatings: displayedSimklRatings
                    )
                }
                productionBrowseReturn = DetailsNavigationEntry(
                    id: contentId,
                    type: contentType,
                    libraryWatchedContext: detailsLibraryWatchedContext,
                    focusTarget: relatedSnapshot == nil ? nil : focusTarget,
                    relatedItemsSnapshot: relatedSnapshot
                )
                withAnimation(.easeInOut(duration: 0.28)) {
                    activeScreen = .productionBrowse(company)
                }
            },
            onOpenPerson: { person, focusTarget, displayedRelatedItems, displayedPeople, displayedCompanies, displayedSimklRatings, peopleAreFallback in
                pendingDetailsFocusRequest = nil
                var relatedSnapshot: DetailsRelatedItemsSnapshot? = nil
                if let focusTarget {
                    relatedSnapshot = DetailsRelatedItemsSnapshot.capture(
                        parentID: contentId,
                        parentType: contentType,
                        focusTarget: focusTarget,
                        items: displayedRelatedItems ?? [],
                        people: displayedPeople,
                        peopleAreFallback: peopleAreFallback,
                        companies: displayedCompanies,
                        simklRatings: displayedSimklRatings
                    )
                }
                let transition = DetailsNavigationContextTransition.pushingCurrentDetails(
                    id: contentId,
                    type: contentType,
                    libraryWatchedContext: detailsLibraryWatchedContext,
                    focusTarget: relatedSnapshot == nil ? nil : focusTarget,
                    relatedItemsSnapshot: relatedSnapshot
                )
                withAnimation(.easeInOut(duration: 0.28)) {
                    detailsBackStack.append(.details(transition.backStackEntry))
                    detailsLibraryWatchedContext = transition.activeLibraryWatchedContext
                    activeScreen = .personBrowse(person)
                }
            }
        )
    }

    private func playCloudSelection(_ selection: CloudPlaybackSelection) {
        playbackEpisodes = selection.episodes
        playbackCurrentEpisode = selection.currentEpisode
        presentPlayback(
            url: selection.url,
            meta: selection.meta,
            subtitle: selection.subtitle,
            externalSubtitles: [],
            resumeFrom: nil,
            origin: .cloudLibrary,
            filename: selection.filename ?? selection.meta.name,
            videoSize: selection.videoSize
        )
    }

    private func cloudLibraryScreen() -> some View {
        let activeProfileId = profileViewModel.activeProfile?.id
        return CloudLibraryView(
            store: ProfileSettings.store(for: activeProfileId),
            onPlay: { [weak profileViewModel] selection in
                guard activeScreen == .cloudLibrary,
                      profileViewModel?.activeProfile?.id == activeProfileId else {
                    return
                }
                playCloudSelection(selection)
            },
            onBack: {
                withAnimation(.easeInOut(duration: 0.24)) {
                    activeScreen = .main
                }
            }
        )
    }

    /// Resolves a next episode into a ready-to-play stream for the player's
    /// seamless auto-advance: fetches the episode's streams (concurrently) and
    /// applies the same smart selection the details screen uses. Returns nil when
    /// nothing real is available, so the player falls back to a normal end.
    private static func resolveNextEpisodeStream(
        episode: NuvioVideo,
        seriesMeta: NuvioMeta,
        profileId: String?,
        startupToken: UUID? = nil,
        bingeUse: StreamBingeUse = .freshStart
    ) async -> PreparedNextStream? {
        let streamId = seriesMeta.canonicalEpisodeStreamId(for: episode)
        return await resolveStream(
            contentId: streamId,
            type: "series",
            subtitleLine: "S\(episode.season) · E\(episode.episode) · \(episode.title)",
            profileId: profileId,
            seriesMetaId: seriesMeta.id,
            episodeTarget: StreamEpisodeTarget(season: episode.season, episode: episode.episode, allowsMismatch: !seriesMeta.isAnime),
            startupToken: startupToken,
            bingeUse: bingeUse
        )
    }

    /// Fetches a content id's streams (concurrently) and applies smart selection,
    /// returning a ready-to-play stream. Used both to advance to the next episode
    /// and to reload a fresh link for the current title when one expires or fails.
    /// `excludingURLs` skips sources already tried this session (failover).
    /// Returns true when a stream matches the preferred binge group and is eligible
    /// for automatic selection, letting `collectStreams` return before slower add-ons finish.
    nonisolated static func streamMatchesPreferredBingeGroup(
        _ stream: NuvioStream,
        preferredBingeGroup: String,
        episodeTarget: StreamEpisodeTarget?,
        includeDebridOrTorrent: Bool,
        cachedOnly: Bool,
        excludingURLs: Set<String> = []
    ) -> Bool {
        guard !stream.isNotPlayable else { return false }
        let target = preferredBingeGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return false }
        guard let candidateGroup = (stream.bingeGroup ?? StreamQualityTags.syntheticBingeGroup(for: stream))?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              candidateGroup.caseInsensitiveCompare(target) == .orderedSame else {
            return false
        }
        if let episodeTarget,
           episodeTarget.match(filename: stream.filename ?? "") == .mismatch {
            return false
        }
        if let urlString = stream.directURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !urlString.isEmpty {
            if excludingURLs.contains(urlString)
                || UsenetEngineManager.isExcluded(sourceURL: urlString, excludedPlaybackURLs: excludingURLs) {
                return false
            }
            if let episodeTarget, let url = URL(string: urlString),
               episodeTarget.match(url: url) == .mismatch {
                return false
            }
            return true
        }
        guard includeDebridOrTorrent,
              let infoHash = stream.effectiveInfoHash,
              !infoHash.isEmpty else {
            return false
        }
        if cachedOnly && stream.isCached != true {
            return false
        }
        return true
    }

    private static func resolveStream(
        contentId: String,
        type: String,
        subtitleLine: String,
        profileId: String?,
        excludingURLs: Set<String> = [],
        seriesMetaId: String? = nil,
        episodeTarget: StreamEpisodeTarget? = nil,
        forceRefresh: Bool = false,
        startupToken: UUID? = nil,
        bingeUse: StreamBingeUse = .freshStart
    ) async -> PreparedNextStream? {
        let resolvedEpisodeTarget: StreamEpisodeTarget? = episodeTarget ?? {
            guard NuvioMeta.isSeriesType(type) else { return nil }
            let (season, episode) = Self.seasonEpisode(fromContentId: contentId)
            guard let season, let episode else { return nil }
            return StreamEpisodeTarget(
                season: season,
                episode: episode,
                allowsMismatch: Self.allowsEpisodeMismatch(type: type, contentId: contentId)
            )
        }()
        let store = ProfileSettings.store(for: profileId)
        // Settings → Stream Selection: how long to wait for add-ons, and
        // which sources may be picked. With the defaults both change nothing.
        let sourceFilter = StreamAutoPlaySources.Filter(settings: store)
        // Settings → Stream Selection → Auto-play regex match: only sources
        // matching the pattern are picked, the first in the list's order.
        // Nil when the mode is off or the pattern cannot be used. A reload
        // after a failed link keeps every source and tries matching ones first.
        let regexMatcher = StreamAutoPlayRegex.Matcher(settings: store)
        let isReload = !excludingURLs.isEmpty
        // Prefer the exact series meta id when resolving an episode stream.
        let resolvedSeriesId = seriesMetaId ?? StreamQualityTags.seriesId(fromContentId: contentId)
        let metaIdForTags = resolvedSeriesId.isEmpty ? contentId : resolvedSeriesId
        let preferredTags = LastStreamQualityStore.load(metaId: metaIdForTags, profileId: profileId)
            ?? LastStreamQualityStore.load(metaId: contentId, profileId: profileId)
        let preferBingeGroup = (store.object(forKey: SettingsKey.streamAutoPlayPreferBingeGroup) as? Bool) ?? true
        let reuseBingeGroup = (store.object(forKey: SettingsKey.streamAutoPlayReuseBingeGroup) as? Bool) ?? true
        let matchesPreferredBingeGroup: (NuvioStream, StreamQualityTags) -> Bool = { candidate, preferred in
            let tags = StreamQualityTags.parse(stream: candidate)
            if let pbg = preferred.bingeGroup, let sbg = tags.bingeGroup,
               pbg.compare(sbg, options: .caseInsensitive) == .orderedSame {
                return true
            }
            if let pfp = preferred.releaseFingerprint, let sfp = tags.releaseFingerprint,
               pfp.compare(sfp, options: .caseInsensitive) == .orderedSame {
                return true
            }
            return false
        }
        // Settings → Up Next → Fallback when binge group fails, switched off:
        // an episode the player advances to plays only a source of the same
        // binge group or release. With none, nothing is picked and the player
        // ends the episode as it does when no source is found. A title with
        // no remembered group has nothing to fail, so it is picked as usual.
        let bingeOnlyTags: StreamQualityTags? = {
            guard bingeUse == .nextEpisode,
                  NextEpisodeResolution.isAutoAdvance,
                  preferBingeGroup,
                  !NextEpisodeResolution.fallsBack(in: store),
                  let preferredTags,
                  preferredTags.bingeGroup != nil || preferredTags.releaseFingerprint != nil else { return nil }
            return preferredTags
        }()
        // While add-ons still answer, only a source these two rules would
        // pick counts as found, so the wait is not cut short by another one.
        var isPickable: ((NuvioStream) -> Bool)?
        if (regexMatcher != nil && !isReload) || bingeOnlyTags != nil {
            // Asked again on every poll, so each stream is judged once.
            var verdicts: [String: Bool] = [:]
            isPickable = { stream in
                let key = "\(stream.id)|\(stream.addonName ?? "")|\(stream.name ?? "")"
                if let known = verdicts[key] { return known }
                var verdict = true
                if let regexMatcher, !isReload, !regexMatcher.matches(stream) { verdict = false }
                if verdict, let bingeOnlyTags, !matchesPreferredBingeGroup(stream, bingeOnlyTags) { verdict = false }
                verdicts[key] = verdict
                return verdict
            }
        }

        let matchSubtitles = store.object(forKey: SettingsKey.smartSubtitleMatching) as? Bool ?? true
        let languages = SubtitleLanguagePreferences.orderedFromDefaults(defaults: store)
        let cachedOnlyPreference = (store.object(forKey: SettingsKey.cachedOnlyStreams) as? Bool) ?? false
        let cachedOnly = SmartPlaybackSelector.effectiveCachedOnly(
            cachedOnlyPreference,
            contentType: type
        )

        let debrid = DebridResolver(store: store)
        let useTopResult = (store.object(forKey: SettingsKey.smartStreamUseTopResult) as? Bool) ?? false
        let preserveAddonOrder = (store.object(forKey: SettingsKey.preserveAddonStreamOrder) as? Bool) ?? false
        let preferAV1Sources = (store.object(forKey: SettingsKey.preferAV1Sources) as? Bool) ?? false
        // Settings → Up Next: Prefer Binge Group covers the next episode in
        // the player, Reuse Binge Group a title started afresh. With both on,
        // as by default, this is the single option they used to be.
        let wantsBingeGroup: Bool
        switch bingeUse {
        case .nextEpisode: wantsBingeGroup = preferBingeGroup
        case .freshStart: wantsBingeGroup = reuseBingeGroup
        case .reload: wantsBingeGroup = preferBingeGroup || reuseBingeGroup
        }
        let includeDebridOrTorrent = debrid.isEnabled || TorrentSettings.isEnabled()
        // Main's early return: stop waiting once a source of the remembered
        // binge group has arrived, where this start prefers that group.
        let preferredBingeGroup = (wantsBingeGroup ? preferredTags : nil)?
            .bingeGroup?.trimmingCharacters(in: .whitespacesAndNewlines)
        let earlyMatch: (([NuvioStream]) -> Bool)? = preferredBingeGroup
            .flatMap { $0.isEmpty ? nil : $0 }
            .map { targetGroup in
                { streams in
                    streams.contains { stream in
                        Self.streamMatchesPreferredBingeGroup(
                            stream,
                            preferredBingeGroup: targetGroup,
                            episodeTarget: resolvedEpisodeTarget,
                            includeDebridOrTorrent: includeDebridOrTorrent,
                            cachedOnly: cachedOnly,
                            excludingURLs: excludingURLs
                        )
                    }
                }
            }

        let collected = await StreamsRepository.shared.collectStreams(
            type: type,
            videoId: contentId,
            season: resolvedEpisodeTarget?.season,
            episode: resolvedEpisodeTarget?.episode,
            forceRefresh: forceRefresh || !excludingURLs.isEmpty,
            waitRule: StreamSelectionTimeout.rule(in: store),
            sourceFilter: sourceFilter,
            isPickable: isPickable,
            earlyMatch: earlyMatch
        )
        var streams: [NuvioStream]
        if sourceFilter.isActive {
            let groups = await StreamsRepository.shared.state.groups
            streams = sourceFilter.candidates(from: collected, groups: groups)
            // A reload after a failed link is recovery, not auto-play. When
            // the allowed sources have nothing left, any source may be used,
            // as before the filter existed.
            if streams.isEmpty, !excludingURLs.isEmpty {
                streams = collected
            }
        } else {
            streams = collected
        }
        if let regexMatcher, !isReload {
            streams = regexMatcher.candidates(from: streams)
        }
        guard !streams.isEmpty else { return nil }
        let subtitleLanguages = matchSubtitles && !useTopResult && !preserveAddonOrder ? languages : []
        var ranked = StreamPickerListBuilder.automaticStreams(
            streams: streams,
            sortOption: StreamSortOption.configured(in: store),
            includeDebrid: includeDebridOrTorrent,
            cachedOnly: cachedOnly,
            preserveAddonStreams: preserveAddonOrder,
            episodeTarget: resolvedEpisodeTarget,
            preferredTags: wantsBingeGroup ? preferredTags : nil,
            subtitleLanguages: subtitleLanguages,
            preferAV1Sources: preferAV1Sources
        )
        if let regexMatcher, isReload {
            ranked = ranked.filter(regexMatcher.matches) + ranked.filter { !regexMatcher.matches($0) }
        }
        if let bingeOnlyTags {
            ranked = ranked.filter { matchesPreferredBingeGroup($0, bingeOnlyTags) }
        }
        guard !ranked.isEmpty else { return nil }
        // Failing over from a Usenet stream: Usenet again before anything else.
        let candidates = UsenetEngineManager.includesUsenet(excludingURLs)
            ? UsenetEngineManager.usenetFirst(ranked) : ranked

        for candidate in candidates {
            // Direct URL already known-bad this session.
            if let urlString = candidate.directURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !urlString.isEmpty,
               excludingURLs.contains(urlString)
                || UsenetEngineManager.isExcluded(sourceURL: urlString, excludedPlaybackURLs: excludingURLs) {
                continue
            }

            if candidate.isDebridResolvable {
                PlaybackStartupTiming.markSourcePicked(stream: candidate, token: startupToken)
                var resolvedURL: URL? = nil
                var resolvedFilename = candidate.filename
                var resolvedVideoSize = candidate.videoSize
                var providerName = debrid.selectedKind.rawValue
                if debrid.isEnabled {
                    let result = await debrid.resolvedURL(
                        for: candidate,
                        season: resolvedEpisodeTarget?.season,
                        episode: resolvedEpisodeTarget?.episode
                    )
                    if case let .success(url, filename, videoSize)? = result {
                        resolvedURL = url
                        resolvedFilename = filename ?? candidate.filename
                        resolvedVideoSize = videoSize ?? candidate.videoSize
                    } else if case .rateLimited? = result {
                        print("[NuvioTVApp] Debrid provider \(providerName) rate-limited (HTTP 429); halting candidate sweep.")
                        break
                    }
                }
                if resolvedURL == nil,
                   TorrentSettings.isEnabled(),
                   let infoHash = candidate.effectiveInfoHash,
                   !infoHash.isEmpty,
                   !TorrentEngineManager.isExcluded(
                       infoHash: infoHash,
                       fileIdx: candidate.effectiveFileIdx,
                       filename: candidate.filename,
                       excludedPlaybackURLs: excludingURLs
                   ) {
                    do {
                        resolvedURL = try await TorrentEngineManager.shared.startStream(
                            infoHash: infoHash,
                            fileIdx: candidate.effectiveFileIdx,
                            trackers: candidate.sources,
                            filename: candidate.filename
                        )
                        providerName = "P2P Torrent"
                    } catch {
                        print("[NuvioTVApp] Next episode torrent stream error: \(error)")
                    }
                }
                guard let url = resolvedURL else { continue }
                if let resolvedEpisodeTarget,
                   resolvedEpisodeTarget.match(filename: resolvedFilename ?? "") == .mismatch
                    || resolvedEpisodeTarget.match(url: url) == .mismatch {
                    continue
                }
                if excludingURLs.contains(url.absoluteString) { continue }
                PlaybackStartupTiming.markDebridResolved(token: startupToken)
                LastStreamQualityStore.save(
                    metaId: metaIdForTags,
                    stream: candidate,
                    profileId: profileId
                )
                BingeGroupStore.save(
                    seriesId: metaIdForTags,
                    stream: candidate,
                    profileId: profileId
                )
                return PreparedNextStream(
                    url: url,
                    httpHeaders: candidate.httpHeaders ?? [:],
                    subtitleLine: subtitleLine,
                    subtitles: candidate.subtitles,
                    streamName: candidate.name,
                    streamDescription: candidate.description,
                    filename: resolvedFilename,
                    addonName: candidate.addonName,
                    videoSize: resolvedVideoSize,
                    videoHash: candidate.videoHash,
                    provider: providerName,
                    bingeGroup: candidate.bingeGroup ?? StreamQualityTags.syntheticBingeGroup(for: candidate),
                    trickplayURL: candidate.trickplayURL,
                    sourceID: candidate.id
                )
            }

            guard let urlString = candidate.directURL, let rawURL = URL(string: urlString),
                  resolvedEpisodeTarget?.match(url: rawURL) != .mismatch,
                  let url = await Self.playableURL(for: rawURL, automatic: true) else { continue }
            PlaybackStartupTiming.markSourcePicked(stream: candidate, token: startupToken)
            LastStreamQualityStore.save(
                metaId: metaIdForTags,
                stream: candidate,
                profileId: profileId
            )
            BingeGroupStore.save(
                seriesId: metaIdForTags,
                stream: candidate,
                profileId: profileId
            )
            return PreparedNextStream(
                url: url,
                cacheFileIdentity: PlaybackCacheFileIdentity(infoHash: candidate.effectiveInfoHash, fileIndex: candidate.effectiveFileIdx),
                httpHeaders: candidate.httpHeaders ?? [:],
                subtitleLine: subtitleLine,
                subtitles: candidate.subtitles,
                streamName: candidate.name,
                streamDescription: candidate.description,
                filename: candidate.filename,
                addonName: candidate.addonName,
                videoSize: candidate.videoSize,
                videoHash: candidate.videoHash,
                provider: "Direct",
                bingeGroup: candidate.bingeGroup ?? StreamQualityTags.syntheticBingeGroup(for: candidate),
                trickplayURL: candidate.trickplayURL,
                sourceID: candidate.id
            )
        }
        return nil
    }

    /// Filters and orders sources exactly like the Details stream picker. This
    /// is applied to every progressive discovery update so the player can show
    /// the first usable source without waiting for every add-on.
    private static func displayedPlaybackSources(
        profileId: String?,
        type: String,
        streams: [NuvioStream],
        episodeTarget: StreamEpisodeTarget?
    ) -> [NuvioStream] {
        let store = ProfileSettings.store(for: profileId)
        let debrid = DebridResolver(store: store)
        let cachedOnlyPreference = (store.object(forKey: SettingsKey.cachedOnlyStreams) as? Bool) ?? false
        let cachedOnly = SmartPlaybackSelector.effectiveCachedOnly(
            cachedOnlyPreference,
            contentType: type
        )
        let preserveAddonOrder = (store.object(forKey: SettingsKey.preserveAddonStreamOrder) as? Bool) ?? false
        let preferAV1Sources = (store.object(forKey: SettingsKey.preferAV1Sources) as? Bool) ?? false
        let sortOption = StreamSortOption.configured(in: store)
        return StreamPickerListBuilder.displayedStreams(
            streams: streams,
            groups: [],
            selectedAddonId: nil,
            sortOption: sortOption,
            includeDebrid: debrid.isEnabled || TorrentSettings.isEnabled(),
            cachedOnly: cachedOnly,
            preserveAddonStreams: preserveAddonOrder,
            includeUnknownCacheStatus: true,
            episodeTarget: episodeTarget,
            preferAV1Sources: preferAV1Sources
        )
    }

    /// Source discovery used by the in-player picker. Subtitle decoration is
    /// still completed by the shared discovery job for smart playback, but it
    /// is unrelated to selecting a stream and must not block this panel.
    private static func playbackSourcesProgressively(
        contentId: String,
        type: String,
        profileId: String?,
        episodeTarget: StreamEpisodeTarget?
    ) -> AsyncStream<[NuvioStream]> {
        let repository = CinemetaCatalogRepository()
        let updates = repository.streamsProgressively(
            id: contentId,
            type: type,
            finishAfterStreamResults: true
        )
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                for await streams in updates {
                    guard !Task.isCancelled else { break }
                    continuation.yield(
                        Self.displayedPlaybackSources(
                            profileId: profileId,
                            type: type,
                            streams: streams,
                            episodeTarget: episodeTarget
                        )
                    )
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// A Usenet stream URL becomes the on-device engine's local URL (nil when
    /// it can't start); every other URL is returned unchanged. `automatic`: picked for the
    /// viewer (failover, the next episode), so an upload that failed already is passed by.
    /// Getting the next episode ready while Usenet plays (`UsenetPreparation.isAhead`), it is
    /// only got ready and comes back as it is, for the player to start when the episode begins.
    private static func playableURL(for url: URL, automatic: Bool = false) async -> URL? {
        guard let spec = UsenetStreamSpec(url: url) else { return url }
        if UsenetPreparation.isAhead {
            do {
                try await UsenetEngineManager.shared.prepare(spec, skippingFailedUploads: automatic)
                return url
            } catch {
                return nil
            }
        }
        do {
            return try await UsenetEngineManager.shared.startStream(spec, skippingFailedUploads: automatic)
        } catch {
            usenetLog.error("usenet: source not started: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Resolves one user-picked source (direct URL or debrid) for mid-playback switch.
    private static func resolveChosenStream(
        _ stream: NuvioStream,
        contentId: String,
        subtitleLine: String,
        seriesMetaId: String? = nil,
        profileId: String?,
        startupToken: UUID? = nil
    ) async -> PreparedNextStream? {
        guard stream.unavailabilityReason == nil else { return nil }
        PlaybackStartupTiming.markSourcePicked(stream: stream, token: startupToken)
        let store = ProfileSettings.store(for: profileId)
        let debrid = DebridResolver(store: store)
        let (season, episode) = seasonEpisode(fromContentId: contentId)
        let metaIdForTags = seriesMetaId ?? StreamQualityTags.seriesId(fromContentId: contentId)
        let bingeGroup = stream.bingeGroup ?? StreamQualityTags.syntheticBingeGroup(for: stream)

        if stream.isDebridResolvable {
            var resolvedURL: URL? = nil
            var resolvedFilename = stream.filename
            var resolvedVideoSize = stream.videoSize
            var providerName = debrid.selectedKind.rawValue
            if debrid.isEnabled {
                let result = await debrid.resolvedURL(
                    for: stream,
                    season: season,
                    episode: episode
                )
                if case let .success(url, filename, videoSize)? = result {
                    resolvedURL = url
                    resolvedFilename = filename ?? stream.filename
                    resolvedVideoSize = videoSize ?? stream.videoSize
                } else if case .rateLimited? = result {
                    print("[NuvioTVApp] Debrid provider \(providerName) rate-limited (HTTP 429) for stream.")
                    return nil
                }
            }
            if resolvedURL == nil, TorrentSettings.isEnabled(), let infoHash = stream.effectiveInfoHash, !infoHash.isEmpty {
                do {
                    resolvedURL = try await TorrentEngineManager.shared.startStream(
                        infoHash: infoHash,
                        fileIdx: stream.effectiveFileIdx,
                        trackers: stream.sources,
                        filename: stream.filename
                    )
                    providerName = "P2P Torrent"
                } catch {
                    print("[NuvioTVApp] Chosen torrent stream error: \(error)")
                }
            }
            guard let url = resolvedURL else { return nil }
            PlaybackStartupTiming.markDebridResolved(token: startupToken)
            LastStreamQualityStore.save(
                metaId: metaIdForTags,
                stream: stream,
                profileId: profileId
            )
            BingeGroupStore.save(
                seriesId: metaIdForTags,
                stream: stream,
                profileId: profileId
            )
            return PreparedNextStream(
                url: url,
                httpHeaders: stream.httpHeaders ?? [:],
                subtitleLine: subtitleLine,
                subtitles: stream.subtitles,
                streamName: stream.name,
                streamDescription: stream.description,
                filename: resolvedFilename,
                addonName: stream.addonName,
                videoSize: resolvedVideoSize,
                videoHash: stream.videoHash,
                provider: providerName,
                bingeGroup: bingeGroup,
                trickplayURL: stream.trickplayURL,
                sourceID: stream.id
            )
        }

        guard let urlString = stream.directURL, let rawURL = URL(string: urlString),
              let url = await playableURL(for: rawURL) else { return nil }
        LastStreamQualityStore.save(
            metaId: metaIdForTags,
            stream: stream,
            profileId: profileId
        )
        BingeGroupStore.save(
            seriesId: metaIdForTags,
            stream: stream,
            profileId: profileId
        )
        return PreparedNextStream(
            url: url,
            cacheFileIdentity: PlaybackCacheFileIdentity(infoHash: stream.effectiveInfoHash, fileIndex: stream.effectiveFileIdx),
            httpHeaders: stream.httpHeaders ?? [:],
            subtitleLine: subtitleLine,
            subtitles: stream.subtitles,
            streamName: stream.name,
            streamDescription: stream.description,
            filename: stream.filename,
            addonName: stream.addonName,
            videoSize: stream.videoSize,
            videoHash: stream.videoHash,
            provider: "Direct",
            bingeGroup: bingeGroup,
            trickplayURL: stream.trickplayURL,
            sourceID: stream.id
        )
    }

    /// Parses the season/episode out of a Stremio series content id of the form
    /// `tt1234567:2:5` (imdb-id : season : episode). Returns `(nil, nil)` for
    /// movies or ids without the trailing numbers.
    private static func seasonEpisode(fromContentId contentId: String) -> (season: Int?, episode: Int?) {
        let parts = contentId.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, let season = Int(parts[parts.count - 2]), let episode = Int(parts[parts.count - 1]) else {
            return (nil, nil)
        }
        return (season, episode)
    }

    private static func allowsEpisodeMismatch(type: String, contentId: String) -> Bool {
        let normalizedType = type.lowercased()
        let normalizedID = contentId.lowercased()
        let animeProviders = ["anilist:", "kitsu:", "mal:", "anidb:", "anime:"]
        return !normalizedType.contains("anime")
            && !animeProviders.contains(where: normalizedID.hasPrefix)
    }

    private static func episodeNumbers(fromSubtitle subtitle: String) -> (season: Int, episode: Int)? {
        let pattern = #"S(\d+)\s*[·.\-–—]?\s*E(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(
                  in: subtitle,
                  range: NSRange(subtitle.startIndex..., in: subtitle)
              ),
              let seasonRange = Range(match.range(at: 1), in: subtitle),
              let episodeRange = Range(match.range(at: 2), in: subtitle),
              let season = Int(subtitle[seasonRange]),
              let episode = Int(subtitle[episodeRange]) else { return nil }
        return (season, episode)
    }

    private static func runtimeSeconds(_ runtime: String?) -> Double? {
        guard let runtime = runtime?.lowercased(), !runtime.isEmpty else { return nil }
        let hours = firstRuntimeNumber(runtime, pattern: #"(\d+)\s*h"#) ?? 0
        let minutes = firstRuntimeNumber(runtime, pattern: #"(\d+)\s*m(?:in)?"#)
            ?? (hours == 0 ? firstRuntimeNumber(runtime, pattern: #"^\s*(\d+)\s*$"#) : 0)
        let seconds = (hours * 60 + (minutes ?? 0)) * 60
        return seconds > 0 ? Double(seconds) : nil
    }

    private static func firstRuntimeNumber(_ value: String, pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else { return nil }
        return Int(value[range])
    }

    @ViewBuilder
    private func playerScreen(
        url: URL,
        meta: NuvioMeta,
        subtitle: String,
        httpHeaders: [String: String],
        externalSubtitles: [NuvioSubtitle],
        resumeFrom: Double?,
        startupBenchmarkToken: UUID?
    ) -> some View {
        let isTrailer = subtitle == PlaybackMarkers.trailerSubtitle
        let isActionPlaybackSession = playbackIsActionPlaybackSession
        let isStandalonePlaybackSession = isTrailer || isActionPlaybackSession
        let store = ProfileSettings.store(for: profileViewModel.activeProfile?.id)
        let autoPlayNext = store.object(forKey: SettingsKey.autoPlayNext) as? Bool ?? true
        let autoPlayNextCountdown = store.object(forKey: SettingsKey.autoPlayNextCountdown) as? Int ?? 10
        let provenance = playbackCollectionContext
        let surfaceIdentity = playerSurfaceID
        let party = playbackPartyID.flatMap { id in
            watchPartyOwner.presentation.flatMap { $0.id == id && $0.mount.isCurrent ? $0.mount : nil }
        }
        let partyRoom = party == nil ? nil : watchPartyOwner.service?.session
        let partyIsHost = party == nil
            || (partyRoom?.memberID != nil && partyRoom?.party?.hostMemberID == partyRoom?.memberID)
        let incomingMediaCompletion: WatchPartyIncomingEpisodePlan.Completion? = {
            guard party != nil else { return nil }
            return { transitionID, context, media, episode, prepared, startupToken in
                await self.completeIncomingWatchPartyEpisode(
                    transitionID: transitionID, context: context, media: media,
                    episode: episode, prepared: prepared, startupToken: startupToken,
                    expectedSurfaceID: surfaceIdentity, meta: meta
                )
            }
        }()
        let hostEpisodeResolved: (@MainActor (NuvioVideo, PreparedNextStream) async -> Bool)? = {
            guard party != nil, partyIsHost else { return nil }
            return { episode, prepared in
                guard let party, let expectedID = playbackPartyID else { return false }
                return await self.changeWatchPartyEpisode(
                    episode, prepared: prepared, sourceViewModel: party.viewModel,
                    expectedPresentationID: expectedID, expectedSurfaceID: surfaceIdentity, meta: meta
                )
            }
        }()
        let watchPartySourceChanged: (@MainActor () async -> Void)? = {
            guard party != nil else { return nil }
            return {
                guard let room = watchPartyOwner.service?.session,
                      let roomParty = room.party,
                      roomParty.hostMemberID == room.memberID else { return }
                _ = try? await room.stopSharingStream()
            }
        }()
        if playbackPartyID == nil || party != nil {
        PlayerView(
            url: url,
            meta: meta,
            subtitle: subtitle,
            httpHeaders: httpHeaders,
            externalSubtitles: externalSubtitles,
            resumeFrom: resumeFrom,
            isActionPlaybackSession: isActionPlaybackSession,
            playbackOrigin: playbackOrigin,
            filename: isStandalonePlaybackSession ? nil : playbackFilename,
            videoSize: isStandalonePlaybackSession ? nil : playbackVideoSize,
            videoHash: isStandalonePlaybackSession ? nil : playbackVideoHash,
            cacheFileIdentity: isStandalonePlaybackSession ? nil : playbackCacheFileIdentity,
            sourceID: isStandalonePlaybackSession ? nil : playbackSourceID,
            episodes: isStandalonePlaybackSession ? [] : playbackEpisodes,
            currentEpisode: isStandalonePlaybackSession ? nil : playbackCurrentEpisode,
            liveProgrammes: isStandalonePlaybackSession ? [] : playbackLiveProgrammes,
            initialStartupBenchmarkToken: startupBenchmarkToken,
            autoPlayNextEnabled: party == nil && autoPlayNext,
            autoPlayNextCountdownSeconds: autoPlayNextCountdown,
            allowsManualEpisodeSelection: party == nil || partyIsHost,
            resolveNextStream: (isStandalonePlaybackSession || !meta.isSeries) ? nil : { episode, startupToken in
                await Self.resolveNextEpisodeStream(
                    episode: episode,
                    seriesMeta: meta,
                    profileId: profileViewModel.activeProfile?.id,
                    startupToken: startupToken,
                    bingeUse: .nextEpisode
                )
            },
            reloadCurrentStream: (isStandalonePlaybackSession || party != nil) ? nil : { currentEpisode, excludedURLs in
                let excluded = Set(excludedURLs)
                if playbackOrigin == .liveTV, IPTVLivePlaybackBridge.shared.isActive {
                    guard let backupStream = await IPTVLivePlaybackBridge.shared.nextBackupStream(excluding: excluded) else {
                        return nil
                    }
                    playbackLiveProgrammes = backupStream.programmes
                    return PreparedNextStream(
                        url: backupStream.url,
                        httpHeaders: backupStream.headers,
                        subtitleLine: "",
                        subtitles: [],
                        filename: backupStream.channel.name,
                        provider: backupStream.backupLabel
                    )
                }
                let profileId = profileViewModel.activeProfile?.id
                if let episode = currentEpisode {
                    let streamId = meta.canonicalEpisodeStreamId(for: episode)
                    return await Self.resolveStream(
                        contentId: streamId,
                        type: "series",
                        subtitleLine: "S\(episode.season) · E\(episode.episode) · \(episode.title)",
                        profileId: profileId,
                        excludingURLs: excluded,
                        seriesMetaId: meta.id,
                        episodeTarget: StreamEpisodeTarget(
                            season: episode.season,
                            episode: episode.episode,
                            allowsMismatch: !meta.isAnime
                        ),
                        forceRefresh: true,
                        startupToken: nil,
                        bingeUse: .reload
                    )
                }
                return await Self.resolveStream(
                    contentId: meta.subtitleContentId(currentEpisode: nil, subtitle: subtitle),
                    type: meta.type,
                    subtitleLine: subtitle,
                    profileId: profileId,
                    excludingURLs: excluded,
                    seriesMetaId: meta.isSeries ? meta.id : nil,
                    forceRefresh: true,
                    startupToken: nil,
                    bingeUse: .reload
                )
            },
            fetchPlaybackSources: isStandalonePlaybackSession ? nil : { contentId, type, episodeTarget in
                Self.playbackSourcesProgressively(
                    contentId: contentId,
                    type: type,
                    profileId: profileViewModel.activeProfile?.id,
                    episodeTarget: episodeTarget
                )
            },
            resolvePlaybackStream: isStandalonePlaybackSession ? nil : { stream, contentId, subtitleLine, startupToken in
                await Self.resolveChosenStream(
                    stream,
                    contentId: contentId,
                    subtitleLine: subtitleLine,
                    seriesMetaId: meta.isSeries ? meta.id : nil,
                    profileId: profileViewModel.activeProfile?.id,
                    startupToken: startupToken
                )
            },
            onWatchPartyIncomingMediaResolved: incomingMediaCompletion,
            onWatchPartyEpisodeResolved: hostEpisodeResolved,
            onWatchPartySourceChanged: watchPartySourceChanged,
            onEpisodeChanged: { newEpisode in
                playbackCurrentEpisode = newEpisode
            },
            onRequestSources: (isStandalonePlaybackSession || party != nil) ? nil : { targetEpisode in
                withAnimation(.easeInOut(duration: 0.28)) {
                    reopenStreamPickerOnDetails = true
                    reopenStreamPickerEpisode = targetEpisode ?? playbackCurrentEpisode
                    reopenStreamPickerResumePosition = nil
                    openDetailsRoot(
                        id: meta.id,
                        type: meta.type,
                        collectionContext: provenance,
                        libraryWatchedContext: playbackLibraryWatchedContext
                    )
                }
            },
            onFinished: isActionPlaybackSession ? {
                dismissPlayer(meta: meta, subtitle: subtitle)
            } : (isTrailer ? {
                withAnimation(.easeInOut(duration: 0.24)) {
                    activeScreen = .details(id: meta.id, type: meta.type)
                }
            // A movie or episode that ends with nothing to play next leaves
            // the player, as Back would, and doesn't stay on the last frame.
            } : (party == nil ? {
                dismissPlayer(meta: meta, subtitle: subtitle)
            } : nil)),
            onPlaybackStarted: {
                playbackDidStart = true
                if !isStandalonePlaybackSession, let provenance,
                   ProfileSettings.activeProfileID == provenance.profileID {
                    CollectionPlaybackOriginStore.recordStarted(
                        meta: meta, context: provenance,
                        activeProfileID: profileViewModel.activeProfile?.id
                    )
                }
            },
            onPlayRecommendation: (isStandalonePlaybackSession || party != nil) ? nil : { recMeta, playManually in
                dismissPlayer(meta: meta, subtitle: subtitle)
                playRecommendedTitle(meta: recMeta, playManually: playManually)
            },
            onOpenRecommendationDetails: (isStandalonePlaybackSession || party != nil) ? nil : { recMeta in
                dismissPlayer(meta: meta, subtitle: subtitle)
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(id: recMeta.id, type: recMeta.type)
                }
            },
            onOpenLiveMultiview: (isStandalonePlaybackSession || party != nil) ? nil : { context in
                openLiveMultiview(context, animated: false)
            },
            partyPlayback: party,
            partyPlaybackIdentity: playbackPartyID,
            watchPartyOwner: watchPartyOwner,
            isCurrentPlayerSurface: {
                self.activeScreen.isPlayer
                    && self.playerSurfaceID == surfaceIdentity
                    && UIApplication.shared.applicationState == .active
            },
            onOpenWatchPartyLobby: {
                guard WatchPartyConfiguration.isEnabled, party == nil else { return }
                selectedTab = .party
                activeScreen = .main
            },
            onBack: { dismissPlayer(meta: meta, subtitle: subtitle) },
            onRemoteBack: { dismissPlayer(meta: meta, subtitle: subtitle, protectsBackHandoff: true) }
        )
        .id(playerSurfaceID.uuidString)
        }
    }

    private func playRecommendedTitle(meta: NuvioMeta, playManually: Bool) {
        if playManually || meta.isSeries {
            withAnimation(.easeInOut(duration: 0.28)) {
                openDetailsRoot(id: meta.id, type: meta.type)
            }
            return
        }

        let profileId = profileViewModel.activeProfile?.id
        Task {
            let prepared = await Self.resolveStream(
                contentId: meta.streamId,
                type: meta.type,
                subtitleLine: "",
                profileId: profileId
            )
            guard !Task.isCancelled else { return }
            if let prepared {
                presentPlayback(
                    url: prepared.url,
                    meta: meta,
                    subtitle: prepared.subtitleLine,
                    externalSubtitles: prepared.subtitles,
                    resumeFrom: nil,
                    httpHeaders: prepared.httpHeaders,
                    filename: prepared.filename,
                    videoSize: prepared.videoSize,
                    videoHash: prepared.videoHash,
                    sourceID: prepared.sourceID
                )
            } else {
                withAnimation(.easeInOut(duration: 0.28)) {
                    openDetailsRoot(id: meta.id, type: meta.type)
                }
            }
        }
    }

    private func dismissPlayer(
        meta: NuvioMeta,
        subtitle: String,
        protectsBackHandoff: Bool = false
    ) {
        let isTrailer = subtitle == PlaybackMarkers.trailerSubtitle
        let isActionPlaybackSession = playbackIsActionPlaybackSession
        if protectsBackHandoff {
            let dismissalTarget: TVScreen
            if playbackPartyID != nil {
                dismissalTarget = .main
            } else {
                switch playbackOrigin {
                case .details:
                    dismissalTarget = .details(id: meta.id, type: meta.type)
                case .cloudLibrary:
                    dismissalTarget = .cloudLibrary
                case .liveTV:
                    dismissalTarget = .main
                case .main:
                    dismissalTarget = (isTrailer || isActionPlaybackSession || meta.isSeries)
                        ? .details(id: meta.id, type: meta.type)
                        : .main
                }
            }

            playerDismissalHandoffGeneration &+= 1
            let handoffGeneration = playerDismissalHandoffGeneration
            playerDismissalHandoffTarget = dismissalTarget
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                guard self.playerDismissalHandoffGeneration == handoffGeneration else { return }
                self.playerDismissalHandoffTarget = nil
            }
        }

        if playbackPartyID != nil {
            let pip = PictureInPictureManager.shared
            let keepsPiP = watchPartyOwner.owns(pip.activeCoordinator)
                && (pip.isPictureInPictureActive || pip.isRestoringUIInProgress)
            if !keepsPiP { watchPartyOwner.finishPlayback(); playbackPartyID = nil }
            selectedTab = WatchPartyConfiguration.isEnabled ? .party : .home
            activeScreen = .main
            return
        }
        withAnimation(.easeInOut(duration: 0.24)) {
            switch playbackOrigin {
            case .details:
                // A stream that never reached playback should return to the
                // exact decision point so another source is one click away.
                reopenStreamPickerOnDetails = isActionPlaybackSession || (!playbackDidStart && !isTrailer)
                reopenStreamPickerEpisode = reopenStreamPickerOnDetails ? playbackCurrentEpisode : nil
                reopenStreamPickerResumePosition = nil
                activeScreen = .details(id: meta.id, type: meta.type)
            case .cloudLibrary:
                detailsLibraryWatchedContext = nil
                activeScreen = .cloudLibrary
            case .liveTV:
                detailsLibraryWatchedContext = nil
                selectedTab = ProfileSettings.current.bool(forKey: SettingsKey.nativeIPTVEnabled) ? .liveTV : .home
                activeScreen = .main
            case .main:
                detailsLibraryWatchedContext = nil
                activeScreen = (isTrailer || isActionPlaybackSession || meta.isSeries)
                    ? .details(id: meta.id, type: meta.type)
                    : .main
            }
            playbackLibraryWatchedContext = nil
        }
    }

    private func openLiveMultiview(_ context: IPTVMultiviewLaunchContext, animated: Bool) {
        activeMultiviewContext = context
        let nextScreen: TVScreen = .liveMultiview(context.id)
        if animated {
            withAnimation(.easeInOut(duration: 0.24)) {
                activeScreen = nextScreen
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                activeScreen = nextScreen
            }
        }
    }

    private func launchFullScreenFromMultiview(_ session: IPTVMultiviewHandoffSession) {
        IPTVLivePreviewHandoffStore.shared.stage(
            IPTVLivePreviewHandoffStore.Session(
                engine: session.engine,
                url: session.url,
                headers: session.headers,
                probe: session.probe,
                startedAt: session.startedAt
            )
        )
        IPTVLivePreviewHandoffStore.shared.beginFullscreenSession(channelID: session.channel.id)
        IPTVLivePlaybackBridge.shared.markChannelTuned(session.channel)
        let meta = NuvioMeta(
            id: "iptv:\(session.channel.id)",
            name: session.channel.name,
            description: nil,
            posterUrl: session.channel.logoURL?.absoluteString,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: "channel",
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
            released: nil
        )
        playbackEpisodes = []
        playbackCurrentEpisode = nil
        activeMultiviewContext = nil
        presentBuiltInPlayer(
            url: session.url,
            meta: meta,
            subtitle: "",
            httpHeaders: session.headers,
            externalSubtitles: [],
            resumeFrom: nil,
            origin: .liveTV,
            filename: session.channel.name,
            liveProgrammes: IPTVLivePlaybackBridge.shared.programmes(for: session.channel),
            animated: false
        )
    }

    private func exitMultiviewToLiveTV(previewHandoff: IPTVMultiviewHandoffSession?) {
        if let handoff = previewHandoff {
            IPTVLivePlaybackBridge.shared.markChannelTuned(handoff.channel)
            IPTVLivePreviewHandoffStore.shared.stageReturn(
                IPTVLivePreviewHandoffStore.ReturnSession(
                    channelID: handoff.channel.id,
                    engine: handoff.engine,
                    url: handoff.url,
                    headers: handoff.headers,
                    probe: handoff.probe,
                    startedAt: handoff.startedAt
                )
            )
        } else {
            IPTVLivePreviewHandoffStore.shared.endFullscreenSessionWithoutReturn()
        }
        IPTVLivePlaybackBridge.shared.clear()
        activeMultiviewContext = nil
        selectedTab = ProfileSettings.current.bool(forKey: SettingsKey.nativeIPTVEnabled) ? .liveTV : .home
        withAnimation(.easeInOut(duration: 0.24)) {
            activeScreen = .main
        }
    }
}


private struct SimklHomeLoadingDebugReport: View {
    let report: String

    var body: some View {
        VStack(spacing: 12) {
            Text("SIMKL DEBUG REPORT")
                .font(.system(size: 20, weight: .bold, design: .monospaced))
                .foregroundColor(.yellow)

            ScrollView {
                Text(report)
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.86))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 250)
            .padding(16)
            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 14))

            Text(L10n.string("diagnostic_report_hint", fallback: "Read or screenshot this report and send it to the developer."))
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(.white.opacity(0.66))
        }
        .padding(22)
        .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.yellow.opacity(0.45), lineWidth: 1)
        }
    }
}

/// Shown between login and who's-watching while the first account pull is in
/// flight, so profile names arrive before the selection grid renders.
private struct AccountSyncWaitView: View {
    var body: some View {
        VStack(spacing: 26) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white)
                .scaleEffect(1.6)

            Text(L10n.string("account_sync_loading", fallback: "Syncing your account"))
                .font(.appFont(size: 44, weight: .bold))
                .foregroundColor(.white)

            Text(L10n.string(
                "account_sync_loading_subtitle",
                fallback: "Hang tight while we import your profiles and watch history."
            ))
                .font(.appFont(size: 28, weight: .regular))
                .foregroundColor(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Give the focus engine somewhere to land; with no focusable view on
        // screen a Menu press would quit the app.
        .focusable()
    }
}

/// Root background that reads the appearance settings from the active profile's
/// store (through the inherited `.defaultAppStorage`), so the theme color follows
/// the selected profile rather than being shared across all profiles.
private struct ProfileScopedRootBackground: View {
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue

    var body: some View {
        Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()
    }
}

/// Full-screen backdrop that crossfades between images without flashing the
/// placeholder colour. `AsyncImage(url:).id(url)` tears the current image down
/// the instant the URL changes and shows its placeholder until the next image
/// decodes — which is the "blink" seen when focus moves slowly poster-by-poster.
/// This keeps the current image on screen, decodes the next one in the
/// background, and only then fades it in. Rapid URL changes (fast scrolling)
/// cancel the in-flight load via `.task(id:)`, so the visible image never
/// changes mid-scroll.
///
/// `alignment` controls which edge of a taller/wider image stays visible when
/// aspect-filled (Android Modern Home uses top-trailing for hero art so faces
/// and subjects aren't cropped off the top).
struct CrossfadingBackdrop: View {
    let url: String?
    let placeholder: Color
    /// Crop anchor for `.fill`. Collection folder heroes use `.topTrailing`
    /// (Android `Alignment.TopEnd`); title posters keep center.
    var alignment: Alignment = .center

    @State private var image: UIImage?
    @State private var loadedURL: String?
    @State private var outgoingImage: UIImage?
    @State private var outgoingOpacity = 0.0
    @State private var imageOpacity = 1.0

    var body: some View {
        // Read the displayed state outside the GeometryReader so the body
        // depends on it. Reads that only happen inside the reader's content
        // closure did not re-render when a load finished, so the new image
        // only appeared on the next focus change (one title late).
        // A backdrop built anew (nothing loaded into it yet) shows its image straight from memory
        // when it is there, instead of the bare background for the frame or two its load takes:
        // that frame was a blink of the whole screen.
        let currentImage = image ?? memoryCachedImage
        let currentOutgoingImage = outgoingImage
        let currentImageOpacity = imageOpacity
        let currentOutgoingOpacity = outgoingOpacity
        let currentLoadedURL = loadedURL
        return GeometryReader { proxy in
            ZStack {
                placeholder
                if let currentOutgoingImage {
                    backdropImage(currentOutgoingImage, size: proxy.size)
                        .opacity(currentOutgoingOpacity)
                }
                if let currentImage {
                    backdropImage(currentImage, size: proxy.size)
                        .opacity(currentImageOpacity)
                        .id(currentLoadedURL)
                }
            }
            // Portrait poster fallbacks must be cropped inside the screen, not
            // enlarge the root Home layout and let tvOS pan the hero offscreen.
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .task(id: url) {
            guard let url, url != loadedURL, let imageURL = URL(string: url) else {
                outgoingImage = nil
                outgoingOpacity = 0
                return
            }
            guard let loaded = await BackdropImageCache.shared.image(for: imageURL) else { return }
            // Some catalog add-ons (including BetterPosters) only provide a
            // poster URL. PosterCard uses that same image for its landscape
            // state, so allow the full-screen aspect-fill to use it as well.
            // `.task(id:)` cancels when `url` changes, so reaching here means this
            // URL is still the focused one. Cancellation leaves the old image up.
            guard !Task.isCancelled else { return }
            let previousImage = image
            if previousImage != nil {
                outgoingImage = previousImage
                outgoingOpacity = 1
            }
            image = loaded
            loadedURL = url
            imageOpacity = previousImage == nil ? 1 : 0

            withAnimation(.easeInOut(duration: 0.30)) {
                imageOpacity = 1
                outgoingOpacity = 0
            }

            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, loadedURL == url else { return }
            outgoingImage = nil
            outgoingOpacity = 0
        }
    }

    /// The current URL's image when it is already decoded in memory; read only while nothing
    /// is loaded into the backdrop yet.
    private var memoryCachedImage: UIImage? {
        guard image == nil,
              let url,
              let imageURL = URL(string: url) else { return nil }
        return BackdropImageCache.shared.cachedImage(for: imageURL)
    }

    @ViewBuilder
    private func backdropImage(_ uiImage: UIImage, size: CGSize) -> some View {
        Image(uiImage: uiImage)
            .resizable()
            .aspectRatio(contentMode: .fill)
            // Alignment anchors the crop when the filled image overflows the
            // screen — critical for tall hero art (collection folder backdrops).
            .frame(width: size.width, height: size.height, alignment: alignment)
            .clipped()
    }
}

extension CrossfadingBackdrop: Equatable {
    static func == (lhs: CrossfadingBackdrop, rhs: CrossfadingBackdrop) -> Bool {
        lhs.url == rhs.url
            && lhs.placeholder == rhs.placeholder
            && lhs.alignment == rhs.alignment
    }
}

/// Shared full-screen or top-right masked backdrop + gradient scrims used by
/// both Home and collection folder Rows mode.
/// The gradient that darkens the leading side of a full-screen backdrop, behind the text.
/// With Increase Contrast on it is darker and reaches further across.
enum BackdropScrim {
    static func leadingStops(_ color: Color, contrast: ColorSchemeContrast) -> [Gradient.Stop] {
        if contrast == .increased {
            return [
                .init(color: color, location: 0),
                .init(color: color.opacity(0.96), location: 0.30),
                .init(color: color.opacity(0.86), location: 0.58),
                .init(color: color.opacity(0.50), location: 0.84),
                .init(color: .clear, location: 1)
            ]
        }
        return [
            .init(color: color.opacity(0.96), location: 0),
            .init(color: color.opacity(0.85), location: 0.22),
            .init(color: color.opacity(0.52), location: 0.46),
            .init(color: color.opacity(0.14), location: 0.76),
            .init(color: .clear, location: 1)
        ]
    }

    /// The share of the screen's width the gradient covers.
    static func widthShare(contrast: ColorSchemeContrast) -> CGFloat {
        contrast == .increased ? 0.72 : 0.58
    }
}

extension ColorSchemeContrast {
    /// The opacity for grey text over artwork: at least 0.9 with Increase Contrast on.
    func secondaryTextOpacity(_ base: Double) -> Double {
        self == .increased ? max(base, 0.9) : base
    }
}

struct HomeHeroBackdropView: View, Equatable {
    let url: String?
    var alignment: Alignment = .center
    let fullscreenHeroBackdrop: Bool
    let homeLayout: String
    let amoled: Bool
    let bodyColor: String
    @Environment(\.colorSchemeContrast) private var contrast

    static func == (lhs: HomeHeroBackdropView, rhs: HomeHeroBackdropView) -> Bool {
        lhs.url == rhs.url && lhs.alignment == rhs.alignment
            && lhs.fullscreenHeroBackdrop == rhs.fullscreenHeroBackdrop
            && lhs.homeLayout == rhs.homeLayout && lhs.amoled == rhs.amoled
            && lhs.bodyColor == rhs.bodyColor
    }

    var body: some View {
        let backdropColor = Color.nuvioBackground(amoled: amoled, body: bodyColor)
        ZStack(alignment: .topLeading) {
            GeometryReader { proxy in
                if fullscreenHeroBackdrop {
                    CrossfadingBackdrop(
                        url: url,
                        placeholder: backdropColor,
                        alignment: alignment
                    )
                    .equatable()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                } else {
                    let backdropWidth = proxy.size.width * 0.65
                    let backdropHeight: CGFloat = homeLayout == "Compact" ? 440 : 560
                    ZStack(alignment: .topTrailing) {
                        backdropColor
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        CrossfadingBackdrop(
                            url: url,
                            placeholder: backdropColor,
                            alignment: .topTrailing
                        )
                        .equatable()
                        .frame(width: backdropWidth, height: backdropHeight, alignment: .topTrailing)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .black.opacity(0.30), location: 0.28),
                                    .init(color: .black, location: 0.65)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black, location: 0.48),
                                    .init(color: .black.opacity(0.40), location: 0.78),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .clipped()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .ignoresSafeArea()
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if fullscreenHeroBackdrop {
                GeometryReader { proxy in
                    LinearGradient(
                        stops: BackdropScrim.leadingStops(backdropColor, contrast: contrast),
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: proxy.size.width * BackdropScrim.widthShare(contrast: contrast), height: proxy.size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .ignoresSafeArea()

                GeometryReader { proxy in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: backdropColor.opacity(0.20), location: 0.42),
                                .init(color: backdropColor.opacity(0.58), location: 0.78),
                                .init(color: backdropColor, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: proxy.size.height * 0.40)
                    }
                }
                .ignoresSafeArea()
            }
        }
        .allowsHitTesting(false)
    }
}

/// Small in-memory cache + loader for backdrop images so revisiting a poster is
/// instant (no decode flicker) and repeated focus changes don't refetch.
/// A lock-protected class rather than an actor, so a view can read an image
/// that is already decoded synchronously when it is created (rating icons are
/// then drawn on the first frame instead of popping in after an actor hop).
final class BackdropImageCache: @unchecked Sendable {
    static let shared = BackdropImageCache()
    private static let tracker = NSCacheMemoryTracker(
        maxCost: {
            let gib = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
            if gib > 3.5 {
                return 96 * 1024 * 1024 // 96 MB (Apple TV 4K Gen 2/3)
            } else if gib > 2.5 {
                return 64 * 1024 * 1024 // 64 MB (Apple TV 4K Gen 1)
            } else {
                return 40 * 1024 * 1024 // 40 MB (Apple TV HD)
            }
        }()
    )

    static func telemetryMetrics() -> (count: Int, totalBytes: Int, maxCost: Int) {
        tracker.metrics()
    }

    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    init() {
        cache.totalCostLimit = Self.tracker.maxCost
        cache.delegate = Self.tracker
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { _ in
            BackdropImageCache.shared.purge()
        }
        #endif
    }

    private static let maxPixelSize: CGFloat = 1920.0

    func purge() {
        cache.removeAllObjects()
        Self.tracker.reset()
    }

    /// The decoded image when it is already in memory. Never downloads.
    func cachedImage(for url: URL) -> UIImage? {
        cache.object(forKey: url.absoluteString as NSString)
    }

    /// `minimumBytes` rejects error pages posing as artwork; small rating
    /// icons pass 0. Non-HTTP responses (`data:` icon URLs) are accepted.
    func image(
        for url: URL,
        priority: TaskPriority = .userInitiated,
        minimumBytes: Int = 512
    ) async -> UIImage? {
        let key = url.absoluteString
        if let cached = cache.object(forKey: key as NSString) { return cached }
        let pixelSize = Self.maxPixelSize
        let task: Task<UIImage?, Never> = lock.withLock {
            if let pending = inFlight[key] { return pending }
            let task = Task.detached(priority: priority) { [weak self] () -> UIImage? in
                var decoded: UIImage?
                if let (data, response) = try? await URLSession.shared.data(from: url) {
                    let statusOK = (response as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? true
                    if statusOK, data.count > minimumBytes {
                        decoded = downsampleBackdropImage(data: data, maxPixelSize: pixelSize)
                    }
                }
                // Store before leaving the in-flight list, so a caller arriving
                // in between finds the image instead of downloading it again.
                self?.finishLoad(key: key, image: decoded)
                return decoded
            }
            inFlight[key] = task
            return task
        }
        return await task.value
    }

    private func finishLoad(key: String, image: UIImage?) {
        if let image {
            let cost = image.decodedByteCost
            cache.setObject(image, forKey: key as NSString, cost: cost)
            Self.tracker.recordInsertion(cost: cost)
        }
        lock.withLock { inFlight[key] = nil }
    }
}

private func downsampleBackdropImage(data: Data, maxPixelSize: CGFloat) -> UIImage? {
    TVHomeDebugTrace.measure("backdrop.downsampleBackdropImage dataBytes=\(data.count)", thresholdMs: 150.0) {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        guard CGImageSourceGetCount(source) > 0,
              CGImageSourceGetType(source) != nil else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(ceil(maxPixelSize))
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            thumbnailOptions as CFDictionary
        ) else {
            TVHomeDebugTrace.log("backdrop.downsample failed for dataBytes=\(data.count) maxPixelSize=\(Int(ceil(maxPixelSize)))")
            return nil
        }
        return UIImage(cgImage: image)
    }
}

/// Composites the active profile's avatar (catalog face or custom web image
/// over its accent circle)
/// into a static, circular bitmap for use as the profile tab's icon.
///
/// tvOS tab items can only display a still image, not a live `AsyncImage`/SwiftUI
/// view, so `ProfileAvatarView` can't be dropped into a `.tabItem` directly. We
/// draw the same composition off-screen once per avatar and hand the finished
/// bitmap to the tab bar; until it's ready (or when no avatar is set) the tab
/// falls back to the generic person symbol.
@MainActor
final class ProfileTabAvatarRenderer: ObservableObject {
    @Published private(set) var image: UIImage?
    /// The avatar id the current `image` (or in-flight render) belongs to, so we
    /// skip redundant work and ignore renders that finish after a profile swap.
    private var renderedAvatarId: String?

    /// Point size of the composited icon. tvOS scales tab images down to fit, so
    /// a generous size keeps the avatar crisp in the sidebar.
    private let diameter: CGFloat = 50

    func refresh(avatarId: String?) {
        guard let avatarId, !avatarId.isEmpty,
              let url = AvatarCatalogStore.shared.imageURL(for: avatarId) else {
            // No avatar chosen, or the catalog/custom URL is not available:
            // show the symbol. Clearing `renderedAvatarId` lets a later
            // refresh (once the catalog arrives) re-attempt the render.
            renderedAvatarId = nil
            image = nil
            return
        }
        guard avatarId != renderedAvatarId else { return }
        renderedAvatarId = avatarId
        image = nil
        let background = UIColor(
            AvatarCatalogStore.shared.item(for: avatarId)?.backgroundColor
                ?? Color(red: 0.12, green: 0.30, blue: 0.55)
        )
        Task { await render(avatarId: avatarId, url: url, background: background) }
    }

    private func render(avatarId: String, url: URL, background: UIColor) async {
        guard let face = await BackdropImageCache.shared.image(for: url) else { return }
        let size = CGSize(width: diameter, height: diameter)
        let composed = UIGraphicsImageRenderer(size: size).image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            ctx.cgContext.addEllipse(in: rect)
            ctx.cgContext.clip()
            background.setFill()
            ctx.fill(rect)

            // Aspect-fill the (transparent-PNG) face inside the circle.
            let faceSize = face.size
            guard faceSize.width > 0, faceSize.height > 0 else { return }
            let scale = max(rect.width / faceSize.width, rect.height / faceSize.height)
            let drawSize = CGSize(width: faceSize.width * scale, height: faceSize.height * scale)
            let origin = CGPoint(x: (rect.width - drawSize.width) / 2,
                                 y: (rect.height - drawSize.height) / 2)
            face.draw(in: CGRect(origin: origin, size: drawSize))
        }.withRenderingMode(.alwaysOriginal)

        // Bail if the active profile changed while the face was downloading.
        guard renderedAvatarId == avatarId else { return }
        image = composed
    }
}

/// Home, not redrawn from above while Details or the player (any full-screen overlay) covers
/// it: it is see-through then and draws nothing, and redrawn as Details opened, loaded, took
/// focus and closed, it was 9-22 times in 5 s (and its rows 16-41), 50-150 ms of the main
/// thread each, under Details' own first moves. Its inputs catch up at once as it shows again
/// (and on the change that covers it, which it handles). Its own state and store still update
/// it meanwhile.
private struct TVHomeCoveredFreeze<Content: View>: View, Equatable {
    let isCovered: Bool
    let content: Content

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isCovered && rhs.isCovered
    }

    var body: some View { content }
}

#if NUVIO_SIDEBAR_WATCHDOG
/// Temporary measurements for native sidebar reproduction; deliberately independent of focus events.
private final class TVSidebarWatchdog {
    private struct HomeOperation {
        let id: UInt64
        let name: String
        let start: TimeInterval
    }
    private struct SlowHomeOperation {
        let name: String
        let durationMs: Double
        let ended: TimeInterval
    }

    static let shared = TVSidebarWatchdog()
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pyksel.nuviotvos", category: "SidebarWatchdog")
    private let queue = DispatchQueue(label: "nuviotvos.sidebar-watchdog", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var previousCPU: (time: TimeInterval, usage: TimeInterval)?
    private var generation = 0
    private var pingInFlight = false
    private var pendingPingSince: TimeInterval?
    private var lastSpikeLog: TimeInterval = 0
    private var requestStarted: (from: TVTab, to: TVTab, time: TimeInterval)?
    private var stalled = false
    private var currentTab = "unknown"
    private var mainThreadPort: thread_act_t = 0
    private var lastHomeTransitionAt: TimeInterval = 0
    private let homeOperationLock = NSLock()
    private var nextHomeOperationID: UInt64 = 0
    private var homeOperations: [HomeOperation] = []
    private var recentHomeOperations: [SlowHomeOperation] = []
    private var homeBodyEvaluationTimes = Array(repeating: TimeInterval.zero, count: 128)
    private var homeBodyEvaluationCount = 0
    private var homeBodyEvaluationIndex = 0
    private var tabsBodyEvaluationTimes = Array(repeating: TimeInterval.zero, count: 128)
    private var tabsBodyEvaluationCount = 0
    private var tabsBodyEvaluationIndex = 0
    private var viewChangeSamples: [String: Int] = [:]
    private var lastViewChangeSample: [String: TimeInterval] = [:]
    private var scrollConfigurationWritesSinceReport = 0
    private var scrollKVOFixesSinceReport = 0

    private init() {}

    private func notice(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        mirrorToConsole(message)
    }

    private func warning(_ message: String) {
        logger.warning("\(message, privacy: .public)")
        mirrorToConsole(message)
    }

    private func mirrorToConsole(_ message: String) {
        guard ProcessInfo.processInfo.environment["NUVIO_SIDEBAR_CONSOLE"] == "1" else { return }
        fputs("[SidebarWatchdog] \(message)\n", stderr)
    }

    func beginHomeOperation(_ name: String) -> UInt64? {
        guard Thread.isMainThread else { return nil }
        homeOperationLock.lock()
        guard homeOperations.count < 32 else {
            homeOperationLock.unlock()
            return nil
        }
        nextHomeOperationID &+= 1
        let operation = HomeOperation(id: nextHomeOperationID, name: name, start: ProcessInfo.processInfo.systemUptime)
        homeOperations.append(operation)
        homeOperationLock.unlock()
        return operation.id
    }

    func beginMeasuredHomeOperation(_ label: String) -> UInt64? {
        let name: String
        if label.hasPrefix("home.focusedCardID.onChange") { name = "home.focus.change" }
        else if label.hasPrefix("home.publishHomeSections") { name = "home.sections.publish" }
        else if label.hasPrefix("home.setContinueWatching") { name = "home.cw.publish" }
        else if label.hasPrefix("home.refreshContinueWatching") { name = "home.cw.refresh" }
        else if label.hasPrefix("cw.snapshot.read") { name = "home.cw.snapshot.read" }
        else if label.hasPrefix("cw.snapshot.prepare") { name = "home.cw.snapshot.prepare" }
        else if label.hasPrefix("home.topShelf.write") { name = "home.account.topShelfWrite" }
        else if label.hasPrefix("home.account.refresh.dispatch") { name = "home.account.refreshDispatch" }
        else if label.hasPrefix("home.account.applyProfiles") { name = "home.account.applyProfiles" }
        else if label.hasPrefix("home.account.applyCatalogSettings") { name = "home.account.applyCatalogSettings" }
        else if label.hasPrefix("home.watched.snapshot") { name = "home.watched.snapshot" }
        else { return nil }
        return beginHomeOperation(name)
    }

    func endHomeOperation(_ id: UInt64?) {
        guard let id else { return }
        let now = ProcessInfo.processInfo.systemUptime
        homeOperationLock.lock()
        if let index = homeOperations.lastIndex(where: { $0.id == id }) {
            let operation = homeOperations.remove(at: index)
            let durationMs = (now - operation.start) * 1000
            if durationMs >= 8 {
                recentHomeOperations.append(SlowHomeOperation(name: operation.name, durationMs: durationMs, ended: now))
                if recentHomeOperations.count > 24 {
                    recentHomeOperations.removeFirst(recentHomeOperations.count - 24)
                }
            }
        }
        homeOperationLock.unlock()
    }

    func recordBodyEvaluation(view: String) {
        guard Thread.isMainThread else { return }
        let now = ProcessInfo.processInfo.systemUptime
        homeOperationLock.lock()
        if view == "Home" {
            homeBodyEvaluationTimes[homeBodyEvaluationIndex] = now
            homeBodyEvaluationIndex = (homeBodyEvaluationIndex + 1) % homeBodyEvaluationTimes.count
            homeBodyEvaluationCount = min(homeBodyEvaluationCount + 1, homeBodyEvaluationTimes.count)
        } else if view == "Tabs" {
            tabsBodyEvaluationTimes[tabsBodyEvaluationIndex] = now
            tabsBodyEvaluationIndex = (tabsBodyEvaluationIndex + 1) % tabsBodyEvaluationTimes.count
            tabsBodyEvaluationCount = min(tabsBodyEvaluationCount + 1, tabsBodyEvaluationTimes.count)
        }
        homeOperationLock.unlock()
    }

    func shouldSampleViewChanges(_ view: String) -> Bool {
        guard Thread.isMainThread else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        homeOperationLock.lock()
        let samples = viewChangeSamples[view, default: 0]
        let last = lastViewChangeSample[view, default: 0]
        guard samples < 12, now - last >= 0.2 else {
            homeOperationLock.unlock()
            return false
        }
        let times = view == "Home" ? homeBodyEvaluationTimes : tabsBodyEvaluationTimes
        let count = view == "Home" ? homeBodyEvaluationCount : tabsBodyEvaluationCount
        let recentEvaluations = times.prefix(count).filter { now - $0 <= 1 }.count
        guard recentEvaluations >= 3 else {
            homeOperationLock.unlock()
            return false
        }
        viewChangeSamples[view] = samples + 1
        lastViewChangeSample[view] = now
        homeOperationLock.unlock()
        return true
    }

    func recordScrollConfigurationWrite(isKVOCorrection: Bool = false) {
        homeOperationLock.lock()
        if isKVOCorrection { scrollKVOFixesSinceReport += 1 }
        else { scrollConfigurationWritesSinceReport += 1 }
        homeOperationLock.unlock()
    }

    func measureHomeOperation<T>(_ name: String, _ block: () throws -> T) rethrows -> T {
        let id = beginHomeOperation(name)
        defer { endHomeOperation(id) }
        return try block()
    }

    private func isHomeDiagnosticRelevant(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let requestFresh = requestStarted.map { now - $0.time <= 3 } ?? false
        return currentTab == Self.label(.home)
            || (requestFresh && (requestStarted?.from == .home || requestStarted?.to == .home))
            || now - lastHomeTransitionAt < 3
    }

    private func homeOperationContext() -> String {
        let now = ProcessInfo.processInfo.systemUptime
        homeOperationLock.lock()
        let inFlight = homeOperations
        let recent = recentHomeOperations.filter { now - $0.ended <= 3 }
        let bodyEvaluations = homeBodyEvaluationTimes.prefix(homeBodyEvaluationCount).filter { now - $0 <= 1 }.count
        let tabsBodyEvaluations = tabsBodyEvaluationTimes.prefix(tabsBodyEvaluationCount).filter { now - $0 <= 1 }.count
        let scrollWrites = scrollConfigurationWritesSinceReport
        let scrollCorrections = scrollKVOFixesSinceReport
        scrollConfigurationWritesSinceReport = 0
        scrollKVOFixesSinceReport = 0
        homeOperationLock.unlock()
        let active = inFlight.isEmpty ? "noneInstrumented" : inFlight.map {
            "\($0.name):\(Int(max(0, now - $0.start) * 1000))ms"
        }.joined(separator: ",")
        let slow = recent.isEmpty ? "noneInstrumented" : recent.map {
            "\($0.name):\(Int($0.durationMs))ms"
        }.joined(separator: ",")
        return "homeOps{active=\(active); recentSlow=\(slow); bodyEvals1s=\(bodyEvaluations); tabBodyEvals1s=\(tabsBodyEvaluations); scrollWrites=\(scrollWrites); scrollKVOCorrections=\(scrollCorrections)}"
    }

    func start(currentTab: TVTab) {
        let borrowedMainThread = pthread_mach_thread_np(pthread_self())
        queue.async { [weak self] in
            guard let self, self.timer == nil else { return }
            self.generation &+= 1
            let activeGeneration = self.generation
            self.previousCPU = nil
            self.mainThreadPrevious = nil
            self.lastSpikeLog = 0
            self.lastMainLog = 0
            self.stalled = false
            self.pendingPingSince = nil
            self.currentTab = Self.label(currentTab)
            if currentTab == .home { self.lastHomeTransitionAt = ProcessInfo.processInfo.systemUptime }
            self.mainThreadPort = borrowedMainThread
            self.notice("enabled: native sidebar watchdog started")
            self.notice("Home main-thread operation attribution enabled")
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.sample(generation: activeGeneration) }
            self.timer = timer
            timer.resume()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.generation &+= 1
            self.timer?.setEventHandler {}
            self.timer?.cancel()
            self.timer = nil
            self.previousCPU = nil
            self.mainThreadPrevious = nil
            self.requestStarted = nil
            self.pingInFlight = false
            self.pendingPingSince = nil
            self.stalled = false
        }
    }

    func requestedTabChange(from: TVTab, to: TVTab) {
        let requestedAt = ProcessInfo.processInfo.systemUptime
        queue.async { [weak self] in
            guard let self, self.timer != nil, from != to else { return }
            let fromName = Self.label(from), toName = Self.label(to)
            self.requestStarted = (from, to, requestedAt)
            self.notice("tab request \(fromName) -> \(toName)")
        }
    }

    func committedTabChange(from: TVTab, to: TVTab) {
        let committedAt = ProcessInfo.processInfo.systemUptime
        queue.async { [weak self] in
            guard let self, self.timer != nil, from != to else { return }
            let fromName = Self.label(from), toName = Self.label(to)
            self.currentTab = toName
            if from == .home || to == .home { self.lastHomeTransitionAt = committedAt }
            if let request = self.requestStarted, request.from == from, request.to == to {
                let elapsed = (committedAt - request.time) * 1000
                self.notice("tab committed \(fromName) -> \(toName), request-to-commit \(Int(elapsed))ms")
                self.requestStarted = nil
            } else {
                self.notice("tab committed \(fromName) -> \(toName)")
            }
        }
    }

    private func sample(generation activeGeneration: Int) {
        guard generation == activeGeneration, timer != nil else { return }
        var usage = rusage()
        let now = ProcessInfo.processInfo.systemUptime
        if getrusage(RUSAGE_SELF, &usage) == 0 {
            let cpu = Self.seconds(usage.ru_utime) + Self.seconds(usage.ru_stime)
            if let previousCPU {
                let elapsed = now - previousCPU.time
                if elapsed > 0 {
                    let percent = (cpu - previousCPU.usage) / elapsed * 100
                    if percent >= 125, now - lastSpikeLog >= 1 {
                        lastSpikeLog = now
                        warning("process CPU \(Int(percent))% of one core over \(Int(elapsed * 1000))ms; selected tab \(currentTab)")
                    }
                }
            }
            previousCPU = (now, cpu)
        } else {
            previousCPU = nil
        }
        sampleMainThreadCPU()
        if let pendingPingSince, !stalled, now - pendingPingSince >= 0.150 {
            stalled = true
            let context = isHomeDiagnosticRelevant(now: now) ? " \(homeOperationContext())" : ""
            warning("main queue stalled: no ping for \(Int((now - pendingPingSince) * 1000))ms; selected tab \(currentTab)\(context)")
        }
        guard !pingInFlight else { return }
        pingInFlight = true
        let dispatchedAt = now
        pendingPingSince = now
        DispatchQueue.main.async { [weak self] in
            let delay = ProcessInfo.processInfo.systemUptime - dispatchedAt
            self?.queue.async {
                guard let self, self.generation == activeGeneration else { return }
                self.pingInFlight = false
                let shouldAttachHomeContext = self.stalled || delay >= 0.150
                let homeContext = shouldAttachHomeContext && self.isHomeDiagnosticRelevant() ? " \(self.homeOperationContext())" : ""
                if delay >= 0.150 && !self.stalled {
                    self.warning("main queue stalled: ping delayed \(Int(delay * 1000))ms; selected tab \(self.currentTab)\(homeContext)")
                }
                if self.stalled || delay >= 0.150 {
                    self.notice("main queue recovered; ping delay \(Int(delay * 1000))ms; selected tab \(self.currentTab)\(homeContext)")
                    self.stalled = false
                }
                self.pendingPingSince = nil
            }
        }
    }

    private func sampleMainThreadCPU() {
        let thread = mainThreadPort
        guard thread != 0 else { return }
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let mainCPU = Self.seconds(info.user_time) + Self.seconds(info.system_time)
        let now = ProcessInfo.processInfo.systemUptime
        // Main-thread usage comes from a separate cumulative sample; keep its baseline local.
        if let old = mainThreadPrevious {
            let percent = (mainCPU - old.usage) / (now - old.time) * 100
            if percent >= 80, now - lastMainLog >= 1 {
                lastMainLog = now
                let context = isHomeDiagnosticRelevant(now: now) ? " \(homeOperationContext())" : ""
                warning("main-thread CPU \(Int(percent))% of one core; selected tab \(currentTab)\(context)")
            }
        }
        mainThreadPrevious = (now, mainCPU)
    }

    private var mainThreadPrevious: (time: TimeInterval, usage: TimeInterval)?
    private var lastMainLog: TimeInterval = 0

    private static func seconds(_ time: timeval) -> TimeInterval { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
    private static func seconds(_ time: time_value_t) -> TimeInterval { Double(time.seconds) + Double(time.microseconds) / 1_000_000 }
    private static func label(_ tab: TVTab) -> String {
        if case .collection = tab { return "Collection" }
        return String(describing: tab)
    }
}

private struct TVSidebarWatchdogView: View {
    @Environment(\.scenePhase) private var scenePhase
    let isEligible: Bool
    let selectedTab: TVTab
    var body: some View {
        Color.clear
            .onAppear(perform: update)
            .onChange(of: scenePhase) { _, _ in update() }
            .onChange(of: isEligible) { _, _ in update() }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onDisappear { TVSidebarWatchdog.shared.stop() }
    }
    private func update() {
        if isEligible && scenePhase == .active { TVSidebarWatchdog.shared.start(currentTab: selectedTab) }
        else { TVSidebarWatchdog.shared.stop() }
    }
}
#endif

/// Settings → Appearance → Sidebar → Press Back Twice to Exit. A Back press
/// that nothing on screen handles reaches this handler, and without one tvOS
/// leaves the app. The first press shows a reminder. While it shows, the
/// handler is off, so a second press leaves the usual way and tvOS keeps the
/// app's state. The state lives here, so a press redraws the reminder and not
/// the tab view this wraps: until that redraw, the handler stays on and would
/// take the second press too.
private struct TVExitGuard: ViewModifier {
    /// How long the reminder shows and waits for the second press.
    private static let seconds: Double = 3

    let isEnabled: Bool
    @State private var isHintVisible = false
    @State private var hideTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onExitCommand(perform: isEnabled && !isHintVisible ? showHint : nil)
            .overlay(alignment: .bottom) {
                if isHintVisible {
                    TVExitHint()
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { hideHint() }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { hideHint() }
            }
    }

    private func showHint() {
        hideTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { isHintVisible = true }
        // RemoteBackGuard swallows a Back that comes right after another, and
        // the second press of a double press does. It lets Back through while
        // the reminder shows.
        BackGuardHostView.passBackUntil = CACurrentMediaTime() + Self.seconds
        UIAccessibility.post(notification: .announcement, argument: TVExitHint.message)
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.seconds))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { isHintVisible = false }
        }
    }

    private func hideHint() {
        hideTask?.cancel()
        hideTask = nil
        isHintVisible = false
        BackGuardHostView.passBackUntil = -.infinity
    }
}

/// The reminder for Settings → Appearance → Sidebar → Press Back Twice to Exit.
private struct TVExitHint: View {
    static var message: String {
        L10n.string("tvos_exit_press_back_again", fallback: "Press Back again to exit")
    }

    var body: some View {
        Text(Self.message)
            .font(.appFont(size: 26, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 34)
            .padding(.vertical, 18)
            .background(Capsule().fill(Color.black.opacity(0.72)))
            .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
            .padding(.bottom, 64)
            .allowsHitTesting(false)
    }
}

private struct TVMainTabSettings: Equatable {
    let profileID: String?
    let amoled: Bool
    let bodyColor: String
    let discoverLocation: String
    let showCalendarTab: Bool
    let showSurpriseMeTab: Bool
    let useTopNavigation: Bool
    let useNuvioRail: Bool
    let doubleBackToExit: Bool
    let showWatchPartyTab: Bool
    let nativeIPTVEnabled: Bool
    let searchStyle: String
    let detectedKeyboardMode: TVOSKeyboardLayoutMode
    let profileName: String

    static func read(profileID: String?) -> Self {
        let defaults = ProfileSettings.store(for: profileID)
        return Self(
            profileID: profileID,
            amoled: defaults.object(forKey: SettingsKey.amoled) as? Bool ?? false,
            bodyColor: defaults.string(forKey: SettingsKey.bodyColor) ?? SettingsBackground.charcoal.rawValue,
            discoverLocation: defaults.string(forKey: SettingsKey.discoverLocation) ?? "Search",
            showCalendarTab: defaults.object(forKey: SettingsKey.showCalendarTab) as? Bool ?? true,
            showSurpriseMeTab: defaults.object(forKey: SettingsKey.showSurpriseMeTab) as? Bool ?? false,
            useTopNavigation: defaults.object(forKey: SettingsKey.useTopNavigation) as? Bool ?? false,
            useNuvioRail: defaults.object(forKey: SettingsKey.useNuvioRail) as? Bool ?? false,
            doubleBackToExit: defaults.object(forKey: SettingsKey.doubleBackToExit) as? Bool ?? false,
            showWatchPartyTab: defaults.object(forKey: SettingsKey.showWatchPartyTab) as? Bool ?? true,
            nativeIPTVEnabled: defaults.object(forKey: SettingsKey.nativeIPTVEnabled) as? Bool ?? false,
            searchStyle: defaults.string(forKey: SettingsKey.searchStyle) ?? "Netflix",
            detectedKeyboardMode: TVOSKeyboardLayoutMode(
                rawValue: defaults.string(forKey: "nuvio.keyboard.detectedLayout") ?? TVOSKeyboardLayoutMode.linear.rawValue
            ) ?? .linear,
            profileName: defaults.string(forKey: SettingsKey.profileName) ?? "Nuvio User"
        )
    }
}

/// Read-through is lazy and cached per current profile until the @AppStorage leaf publishes.
private final class TVMainTabSettingsReadThrough {
    private var cached: TVMainTabSettings?

    func snapshot(profileID: String?) -> TVMainTabSettings {
        if let cached, cached.profileID == profileID { return cached }
        let snapshot = TVMainTabSettings.read(profileID: profileID)
        cached = snapshot
        return snapshot
    }
}

/// Isolates raw @AppStorage invalidations from the tab shell. The shell only sees Equatable snapshots.
private struct TVMainTabSettingsObserver: View {
    let profileID: String?
    let onChange: (TVMainTabSettings) -> Void
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.discoverLocation) private var discoverLocation = "Search"
    @AppStorage(SettingsKey.showCalendarTab) private var showCalendarTab = true
    @AppStorage(SettingsKey.showSurpriseMeTab) private var showSurpriseMeTab = false
    @AppStorage(SettingsKey.useTopNavigation) private var useTopNavigation = false
    @AppStorage(SettingsKey.useNuvioRail) private var useNuvioRail = false
    @AppStorage(SettingsKey.doubleBackToExit) private var doubleBackToExit = false
    @AppStorage(SettingsKey.showWatchPartyTab) private var showWatchPartyTab = true
    @AppStorage(SettingsKey.nativeIPTVEnabled) private var nativeIPTVEnabled = false
    @AppStorage(SettingsKey.searchStyle) private var searchStyle = "Netflix"
    @AppStorage("nuvio.keyboard.detectedLayout") private var detectedKeyboardMode: TVOSKeyboardLayoutMode = .linear
    @AppStorage(SettingsKey.profileName) private var profileName = "Nuvio User"

    private var snapshot: TVMainTabSettings {
        TVMainTabSettings(
            profileID: profileID,
            amoled: amoled,
            bodyColor: bodyColor,
            discoverLocation: discoverLocation,
            showCalendarTab: showCalendarTab,
            showSurpriseMeTab: showSurpriseMeTab,
            useTopNavigation: useTopNavigation,
            useNuvioRail: useNuvioRail,
            doubleBackToExit: doubleBackToExit,
            showWatchPartyTab: showWatchPartyTab,
            nativeIPTVEnabled: nativeIPTVEnabled,
            searchStyle: searchStyle,
            detectedKeyboardMode: detectedKeyboardMode,
            profileName: profileName
        )
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: snapshot, initial: true) { _, newSnapshot in onChange(newSnapshot) }
    }
}

private struct TVMainTabView: View {
    @Binding var selectedTab: TVTab
    /// Transient browsing tabs (folders opened from Home), rendered as a
    /// "Browsing" section under Home. Owned by `ContentView`.
    let transientFolderStack: [CollectionHomeDestination]
    let pushTransientFolder: (TVCollectionFolderItem, String) -> Void
    let popTransientFolder: () -> Void
    let activeProfile: Profile?
    let searchViewModel: SearchViewModel
    let netflixSearchViewModel: NetflixSearchViewModel
    let libraryViewModel: LibraryViewModel
    let homeStore: TVHomeStore
    let homeCatalogRevision: UInt
    let homeCollectionsRevision: UInt
    let isFullScreenOverlayPresented: Bool
    let isDetailsOrPlayerOverlayPresented: Bool
    let isVisibleCardMenuPresented: Bool
    let detailsDidDisappearGeneration: UInt
    /// Home catches up though still covered: Details is about to fade out (see
    /// `ContentView.leaveDetails`).
    var homeCatchesUp = false
    let accountEmail: String?
    let isAuthenticated: Bool
    let sessionNeedsReauthentication: Bool
    let isProfileFocusPending: Bool
    let profileGateGeneration: UInt
    let onProfileGateReadinessChange: (TVHomeContentIdentity, UInt, TVProfileGateReadiness) -> Void
    let authManager: AuthManager
    let syncManager: NuvioSyncManager
    @ObservedObject var watchPartyOwner: WatchPartyAppOwner
    var partyDetailsMedia: WatchPartyMedia? = nil
    var onPartyRoomExited: (WatchPartyPlaybackContext) -> Void = { _ in }
    let onCreateParty: () -> Void
    let onChoosePartySource: (WatchPartyMedia) -> Void
    var onChoosePartySharedSource: (WatchPartyStream) -> Void = { _ in }
    let partyIsChoosing: Bool
    let onCancelPartySelection: () -> Void
    let onSwitchProfile: () -> Void
    /// Every profile, for the Nuvio sidebar's inline list.
    var profiles: [Profile] = []
    /// Switches to a profile picked in the Nuvio sidebar.
    var onPickProfile: (Profile) -> Void = { _ in }
    let onChangeProfileAvatar: (String, String) -> Void
    var onChangeProfileBackground: ((String, String?, String?) -> Void)? = nil
    let onChangeProfileName: (String, String) -> Void
    let onChangeProfilePin: (String, String?, String?) async -> Bool
    let onVerifyProfilePin: (String, String) async -> Bool
    let onSignIn: () -> Void
    let onSignOut: () -> Void
    let onNavigateToDetails: (String, String) -> Void
    var onNavigateToLibraryDetails: ((String, String, LibraryWatchedContext) -> Void)? = nil
    let onPlayTitle: (String, String) -> Void
    let onRequestAccountRefresh: (Bool) -> Void
    let onOpenCollectionFolder: (TVCollectionFolderItem, String) -> Void
    let onResumePlayback: (ContinueWatchingItem) -> Void
    var onNavigateToContinueWatchingDetails: ((String, String) -> Void)? = nil
    var onPlayContinueWatchingManually: ((ContinueWatchingItem) -> Void)? = nil
    var onStartContinueWatchingFromBeginning: ((ContinueWatchingItem) -> Void)? = nil
    var onRemoveFromContinueWatching: ((ContinueWatchingItem) -> Void)? = nil
    let onLongPressCard: (NuvioMeta) -> Void
    /// Long press on a Continue Watching card, which gets its own resume-centric
    /// menu instead of the generic title actions.
    let onLongPressContinueWatching: (ContinueWatchingItem) -> Void
    let onOpenCloudLibrary: () -> Void
    let onPlayCloudFile: (CloudPlaybackSelection) -> Void
    let onPlayLiveChannel: (URL, NuvioMeta, [String: String], [IPTVProgramme]) -> Void
    var onPlayVODItem: ((URL, NuvioMeta, [String: String], String, NuvioVideo?, [NuvioVideo]) -> Void)? = nil
    var onOpenLiveMultiview: ((IPTVMultiviewLaunchContext) -> Void)? = nil
    var onOpenCalendarEntry: ((CalendarEntry) -> Void)? = nil
    @State private var observedTabSettings: TVMainTabSettings?
    @State private var tabSettingsReadThrough = TVMainTabSettingsReadThrough()
    @FocusState private var railFocus: TVTab?
    /// The profile focused in the Nuvio sidebar's inline list.
    @FocusState private var railProfileFocus: String?
    /// Counts the times focus has left the Nuvio sidebar for the page.
    @State private var nuvioRailExitCount = 0
    @State private var selectedSettingsCategory: SettingsCategory = WhatsNewSettings.isDismissed() ? .account : .whatsNew
    /// Settings' search, kept here as the category is: see `SettingsSearchState`.
    @State private var settingsSearch = SettingsSearchState()
    @State private var collectionDestinations: [CollectionHomeDestination] = []
    @State private var directCollectionDestinations: [CollectionHomeDestination] = []
    @State private var genreCollectionDestinations: [CollectionHomeDestination] = []
    @StateObject private var collectionSidebarArtwork = CollectionSidebarArtwork()
    @StateObject private var profileTabAvatar = ProfileTabAvatarRenderer()
    @State private var showingReauthSheet = false
    @State private var liveTVLoadedCache = IPTVLiveView.LoadedCache()
    @State private var lastNonHomeTab: TVTab?
    @Environment(\.isEnabled) private var tabViewIsEnabled

    private var displayedProfile: Profile? {
        activeProfile
    }

    private var profileID: String? { activeProfile?.id }

    private var tabSettings: TVMainTabSettings {
        if let observedTabSettings, observedTabSettings.profileID == profileID {
            return observedTabSettings
        }
        return tabSettingsReadThrough.snapshot(profileID: profileID)
    }

    private var amoled: Bool { tabSettings.amoled }
    private var bodyColor: String { tabSettings.bodyColor }
    private var discoverLocation: String { tabSettings.discoverLocation }
    private var showCalendarTab: Bool { tabSettings.showCalendarTab }
    private var showSurpriseMeTab: Bool { tabSettings.showSurpriseMeTab }
    private var useTopNavigation: Bool { tabSettings.useTopNavigation }
    private var useNuvioRail: Bool { tabSettings.useNuvioRail }
    private var doubleBackToExit: Bool { tabSettings.doubleBackToExit }
    private var showWatchPartyTab: Bool { tabSettings.showWatchPartyTab }
    private var nativeIPTVEnabled: Bool { tabSettings.nativeIPTVEnabled }
    private var searchStyle: String { tabSettings.searchStyle }
    private var detectedKeyboardMode: TVOSKeyboardLayoutMode { tabSettings.detectedKeyboardMode }
    private var settingsProfileName: String { tabSettings.profileName }

    private func receiveTabSettings(_ snapshot: TVMainTabSettings) {
        guard snapshot.profileID == profileID, observedTabSettings != snapshot else { return }
        observedTabSettings = snapshot
    }

    /// Name shown on the profile tab, mirroring the sidebar header's
    /// display-name logic.
    private var profileTabTitle: String {
        guard let displayedProfile else {
            return L10n.string("tvos_settings_nuvio_guest", fallback: "Nuvio Guest")
        }
        return ProfileDisplayName.resolve(profile: displayedProfile, settingsName: settingsProfileName)
    }

    private var activeTabBinding: Binding<TVTab> {
        Binding(
            get: { selectedTab },
            set: { newTab in
                #if NUVIO_SIDEBAR_WATCHDOG
                TVSidebarWatchdog.shared.requestedTabChange(from: selectedTab, to: newTab)
                #endif
                selectedTab = newTab
            }
        )
    }

    var body: some View {
#if NUVIO_SIDEBAR_WATCHDOG
        let _ = TVHomeDebugTrace.recordTabsBodyEvaluation()
        let _ = TVHomeDebugTrace.sampleViewChanges("Tabs") { Self._printChanges() }
#endif
        Group {
            if #available(tvOS 18.0, *), !useTopNavigation, !useNuvioRail {
                tabs
                    .tabViewStyle(.sidebarAdaptable)
                    #if NUVIO_SIDEBAR_WATCHDOG
                    .background(TVSidebarWatchdogView(isEligible: !isFullScreenOverlayPresented, selectedTab: selectedTab))
                    #endif
            } else {
                tabs
            }
        }
        .onChange(of: showCalendarTab) { _, isShown in
            if !isShown, selectedTab == .calendar { selectedTab = .home }
        }
        .onChange(of: showWatchPartyTab) { _, isShown in
            if !isShown, selectedTab == .party { selectedTab = .home }
        }
        .onChange(of: showSurpriseMeTab) { _, isShown in
            if !isShown, selectedTab == .surprise { selectedTab = .home }
        }
        .onChange(of: nativeIPTVEnabled) { _, enabled in
            if !enabled, selectedTab == .liveTV { selectedTab = .home }
        }
        // Settings → Appearance → Sidebar → Press Back Twice to Exit. Not
        // with the top tab bar: there tvOS moves focus to the bar on Back,
        // and the guard would take that press too.
        .modifier(TVExitGuard(isEnabled: doubleBackToExit && !useTopNavigation && !isFullScreenOverlayPresented))
    }

    /// Search screen chosen in Settings → Layout & Discovery → Search Style.
    @ViewBuilder
    private var searchTab: some View {
        if searchStyle == "Classic" {
            SearchView(
                viewModel: searchViewModel,
                showDiscover: discoverLocation == "Search",
                onContentClick: onNavigateToDetails,
                onLongPress: onLongPressCard
            )
        } else if searchStyle == "Grid" && !useTopNavigation {
            // Grid hides the tab bar for its side-by-side keyboard. With the native top bar
            // that left no way back to the other tabs, so Grid falls through to Native there
            // (the stored choice is kept for the sidebar layout).
            NativeSearchView(
                viewModel: searchViewModel,
                showDiscover: discoverLocation == "Search",
                forcedLayoutMode: .grid,
                isFullScreenOverlayPresented: isFullScreenOverlayPresented,
                detailsDidDisappearGeneration: detailsDidDisappearGeneration,
                isActive: selectedTab == .search,
                onContentClick: onNavigateToDetails,
                onLongPress: onLongPressCard
            )
        } else if searchStyle == "Native" || searchStyle == "Grid" {
            NativeSearchView(
                viewModel: searchViewModel,
                showDiscover: discoverLocation == "Search",
                forcedLayoutMode: detectedKeyboardMode == .grid ? .grid : .linear,
                isFullScreenOverlayPresented: isFullScreenOverlayPresented,
                detailsDidDisappearGeneration: detailsDidDisappearGeneration,
                isActive: selectedTab == .search,
                onContentClick: onNavigateToDetails,
                onLongPress: onLongPressCard
            )
        } else {
            NetflixSearchView(
                viewModel: netflixSearchViewModel,
                showDiscover: discoverLocation == "Search",
                isFullScreenOverlayPresented: isFullScreenOverlayPresented,
                detailsDidDisappearGeneration: detailsDidDisappearGeneration,
                isActive: selectedTab == .search,
                onContentClick: onNavigateToDetails,
                onLongPress: onLongPressCard
            )
        }
    }

    private func collectionTabTitle(_ destination: CollectionHomeDestination) -> String {
        let duplicates = collectionDestinations.filter {
            $0.sidebarTitle.caseInsensitiveCompare(destination.sidebarTitle) == .orderedSame
        }.count
        return duplicates > 1
            ? "\(destination.sidebarTitle) • \(destination.collectionTitle)"
            : destination.sidebarTitle
    }

    private func refreshCollectionDestinations() {
        collectionDestinations = CollectionHomeDestination.configured(
            profileID: activeProfile?.id ?? "none"
        )
        directCollectionDestinations = collectionDestinations.filter { !$0.isGenreDestination }
        genreCollectionDestinations = collectionDestinations.filter(\.isGenreDestination)
        if case .collection(let id) = selectedTab,
           collectionDestinationRoute(for: id, transient: transientFolderStack,
                                      configured: collectionDestinations) == nil {
            selectedTab = .home
        }
    }

    private var profileTabLabel: some View {
        Label {
            Text(profileTabTitle)
        } icon: {
            if sessionNeedsReauthentication {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
            } else if let avatar = profileTabAvatar.image {
                Image(uiImage: avatar).renderingMode(.original)
            } else {
                Image(systemName: ProfileAvatarCatalog.symbolName(for: displayedProfile?.avatarId))
            }
        }
    }

    private var homeTabContent: some View {
        TVHomeCoveredFreeze(
            isCovered: isFullScreenOverlayPresented && !homeCatchesUp,
            content: TVHomeView(
                store: homeStore,
                repository: homeStore.mainCatalogRepository,
                isActive: selectedTab == .home,
                isFullScreenOverlayPresented: isFullScreenOverlayPresented,
                isDetailsOrPlayerOverlayPresented: isDetailsOrPlayerOverlayPresented,
                isVisibleCardMenuPresented: isVisibleCardMenuPresented,
                isReturningFromSettings: lastNonHomeTab == .settings,
                detailsDidDisappearGeneration: detailsDidDisappearGeneration,
                isProfileFocusPending: isProfileFocusPending,
                profileGateGeneration: profileGateGeneration,
                onProfileGateReadinessChange: onProfileGateReadinessChange,
                contentIdentity: TVHomeContentIdentity(
                    profileId: activeProfile?.id ?? "none",
                    catalogRevision: homeCatalogRevision
                ),
                collectionsRevision: homeCollectionsRevision,
                sessionNeedsReauthentication: sessionNeedsReauthentication,
                onNavigateToDetails: onNavigateToDetails,
                onPlayTitle: onPlayTitle,
                onOpenCollectionFolder: onOpenCollectionFolder,
                onResumePlayback: onResumePlayback,
                onNavigateToContinueWatchingDetails: onNavigateToContinueWatchingDetails,
                onPlayContinueWatchingManually: onPlayContinueWatchingManually,
                onStartContinueWatchingFromBeginning: onStartContinueWatchingFromBeginning,
                onRemoveFromContinueWatching: onRemoveFromContinueWatching,
                onLongPressCard: onLongPressCard,
                onLongPressContinueWatching: onLongPressContinueWatching,
                onRequestAccountRefresh: onRequestAccountRefresh,
                onRequestReauth: { showingReauthSheet = true },
                onOpenCalendarEntry: onOpenCalendarEntry,
                onOpenLiveTVHomeChannel: { channelID in
                    openLiveTVChannelFromHome(channelID)
                }
            )
            .id(activeProfile?.id ?? "none")
        )
        .equatable()
        .overlay {
            if selectedTab == .home && !isFullScreenOverlayPresented && !isVisibleCardMenuPresented {
                SeasonalHomeSnow()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // tvOS 27.2+ TabView(.sidebarAdaptable) injects isEnabled=false into tab
        // content while the sidebar starts open, preventing @FocusState from
        // moving focus to Home. Forward tabViewIsEnabled instead so ContentView's
        // modal/notice/rail disable locks still apply without stalling startup focus.
        .environment(
            \.isEnabled,
            tabViewIsEnabled && (!useNuvioRail || selectedTab == .home || selectedTab == .profile)
        )
    }

    private var libraryTabContent: some View {
        LibraryView(
            viewModel: libraryViewModel,
            store: ProfileSettings.store(for: activeProfile?.id),
            onContentClick: onNavigateToDetails,
            onLibraryContentClick: { contentId, contentType, watchedContext in
                if let onNavigateToLibraryDetails {
                    onNavigateToLibraryDetails(contentId, contentType, watchedContext)
                } else {
                    withAnimation(.easeInOut(duration: 0.28)) {
                        onNavigateToDetails(contentId, contentType)
                    }
                }
            },
            onLongPress: onLongPressCard,
            onOpenCloudLibrary: onOpenCloudLibrary,
            onPlayCloudFile: onPlayCloudFile,
            isCovered: isFullScreenOverlayPresented,
            detailsClosedGeneration: detailsDidDisappearGeneration,
            isActive: selectedTab == .library
        )
            .id(activeProfile?.id ?? "none")
    }

    private var calendarTabContent: some View {
        CalendarView(
            onOpenEntry: { entry in onOpenCalendarEntry?(entry) },
            onOpenSettings: { selectedTab = .settings },
            isCovered: isFullScreenOverlayPresented,
            detailsClosedGeneration: detailsDidDisappearGeneration
        )
            .id(activeProfile?.id ?? "none")
    }

    /// Settings → Appearance → Sidebar → Surprise Me (off until the viewer turns it on).
    private var surpriseMeTabContent: some View {
        SurpriseMeView(
            homeStore: homeStore,
            isActive: selectedTab == .surprise,
            isCovered: isFullScreenOverlayPresented,
            detailsClosedGeneration: detailsDidDisappearGeneration,
            onOpenDetails: { meta in onNavigateToDetails(meta.id, meta.type) }
        )
            .id(activeProfile?.id ?? "none")
    }

    private var liveTVTabContent: some View {
        IPTVLiveView(
            profileID: activeProfile?.id ?? "",
            isActive: selectedTab == .liveTV && !isFullScreenOverlayPresented,
            loadedCache: liveTVLoadedCache,
            onPlay: onPlayLiveChannel,
            onPlayVOD: onPlayVODItem,
            onOpenMultiview: onOpenLiveMultiview
        )
            .id(activeProfile?.id ?? "none")
    }

    private func openLiveTVChannelFromHome(_ channelID: String) {
        let profileId = activeProfile?.id ?? ""
        guard let item = IPTVHomeLiveSnapshotStore.shared.item(for: profileId, channelID: channelID) else {
            selectedTab = .liveTV
            return
        }
        if let rawURL = item.streamURL,
           let parsedURL = URL(string: rawURL),
           let scheme = parsedURL.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            let savedSource = (try? IPTVSourceStore().load(profileID: profileId))?.first(where: { $0.id == item.sourceID })
            let resolvedURL = savedSource?.transportPreference.resolvedStreamURL(from: parsedURL) ?? parsedURL
            var headers: [String: String] = [:]
            if let customUA = savedSource?.customUserAgent?.trimmingCharacters(in: .whitespacesAndNewlines),
               !customUA.isEmpty {
                headers["User-Agent"] = customUA
            }
            var guideProgrammes: [IPTVProgramme] = []
            if let source = savedSource,
               let cachedGuide = IPTVLineupDiskCache.shared.loadGuide(profileID: profileId, source: source) {
                let channelPrefix = IPTVPreparedLineup.guidePrefix(for: source.id)
                let matching = cachedGuide.filter { $0.channelID.hasPrefix(channelPrefix) }
                if !matching.isEmpty {
                    guideProgrammes = matching
                }
            }
            let meta = NuvioMeta(
                id: "iptv:\(item.id)",
                name: item.name,
                description: item.currentProgrammeTitle,
                posterUrl: item.logoURL,
                backgroundUrl: nil,
                logoUrl: nil,
                imdbId: nil,
                tmdbId: nil,
                type: "channel",
                year: nil,
                genres: nil,
                rating: nil,
                releaseInfo: item.currentProgrammeTitle,
                runtime: nil,
                cast: nil,
                director: nil,
                writer: nil,
                certification: nil,
                country: nil,
                released: nil
            )
            onPlayLiveChannel(resolvedURL, meta, headers, guideProgrammes)
            return
        }
        IPTVHomeLiveSnapshotStore.shared.setPendingAutoTuneChannelID(channelID)
        selectedTab = .liveTV
    }

    private var settingsTabContent: some View {
        SettingsView(
            selectedCategory: $selectedSettingsCategory,
            search: $settingsSearch,
            activeProfile: displayedProfile,
            accountEmail: accountEmail,
            isAuthenticated: isAuthenticated,
            sessionNeedsReauthentication: sessionNeedsReauthentication,
            onChangeProfileName: onChangeProfileName,
            onChangeProfileAvatar: onChangeProfileAvatar,
            onChangeProfileBackground: onChangeProfileBackground,
            onChangeProfilePin: onChangeProfilePin,
            onVerifyProfilePin: onVerifyProfilePin,
            onSignIn: {
                if sessionNeedsReauthentication {
                    showingReauthSheet = true
                } else {
                    onSignIn()
                }
            },
            onSignOut: onSignOut,
            onSwitchProfile: {
                syncManager.flushPendingPushes()
                onSwitchProfile()
            },
            // The lobby is drawn only while its tab is shown.
            onOpenWatchParty: WatchPartyConfiguration.isEnabled && showWatchPartyTab
                ? { selectedTab = .party }
                : nil
        )
    }

    private func collectionTabContent(_ destination: CollectionHomeDestination) -> some View {
        CollectionHomeTab(
            destination: destination,
            catalogRevision: homeCatalogRevision,
            isActive: selectedTab == .collection(destination.id),
            isFullScreenOverlayPresented: isFullScreenOverlayPresented,
            isDetailsOrPlayerOverlayPresented: isDetailsOrPlayerOverlayPresented,
            isVisibleCardMenuPresented: isVisibleCardMenuPresented,
            detailsDidDisappearGeneration: detailsDidDisappearGeneration,
            collectionArtwork: collectionSidebarArtwork.images[destination.id],
            onNavigateToDetails: onNavigateToDetails,
            onPlayTitle: onPlayTitle,
            onLongPressCard: onLongPressCard,
            onReturnToHome: { selectedTab = .home }
        )
        .id(destination.revision)
    }

    /// A transient browsing tab. Hero/cinematic folders run on the Home engine
    /// (same as a pinned collection tab) but with overlay-flavored flags — they
    /// mount immediately, keep catalogs across a Details round-trip, and Back
    /// pops the tab. Grid folders keep the poster-grid browser. Drilling into a
    /// subfolder pushes the next browsing tab.
    @ViewBuilder
    private func transientFolderTabContent(_ destination: CollectionHomeDestination) -> some View {
        let folder = destination.folder
        if collectionFolderUsesHomeEngine(folder) {
            CollectionHomeContainer(
                destination: destination,
                catalogRevision: homeCatalogRevision,
                isActive: selectedTab == .collection(destination.id),
                isFullScreenOverlayPresented: isFullScreenOverlayPresented,
                isDetailsOrPlayerOverlayPresented: isDetailsOrPlayerOverlayPresented,
                isVisibleCardMenuPresented: isVisibleCardMenuPresented,
                detailsDidDisappearGeneration: detailsDidDisappearGeneration,
                activationDelayNanos: 0,
                releasesWhenInactive: false,
                onNavigateToDetails: onNavigateToDetails,
                onPlayTitle: onPlayTitle,
                onLongPressCard: onLongPressCard,
                onOpenCollectionFolder: pushTransientFolder,
                onBack: { popTransientFolder() }
            )
            .id(destination.revision)
        } else {
            CollectionFolderBrowseView(
                folder: folder,
                collectionTitle: destination.collectionTitle,
                repository: CinemetaCatalogRepository(),
                onSelect: { meta in
                    CinemetaCatalogRepository.cacheCatalogMetadata(meta)
                    onNavigateToDetails(meta.id, meta.type)
                },
                onLongPress: { meta in onLongPressCard(meta) },
                onBack: { popTransientFolder() }
            )
            .id(destination.revision)
        }
    }

    private func collectionTabLabel(_ destination: CollectionHomeDestination) -> some View {
        Label {
            Text(collectionTabTitle(destination))
        } icon: {
            if let image = collectionSidebarArtwork.images[destination.id] {
                Image(uiImage: image.withRenderingMode(.alwaysOriginal)).renderingMode(.original)
            } else {
                Image(systemName: "rectangle.stack")
            }
        }
    }

    /// Top bar tab items reset their symbol configuration on tab switches; baking
    /// `.preferringMonochrome()` at tvOS's native 29pt medium tab-bar size prevents
    /// SF Symbol `"tv"` from falling back to its default hierarchical screen fill.
    private static let topBarLiveTVIcon: UIImage? = {
        let config = UIImage.SymbolConfiguration(pointSize: 29, weight: .medium, scale: .medium)
            .applying(UIImage.SymbolConfiguration.preferringMonochrome())
        return UIImage(systemName: TVTab.liveTV.symbol, withConfiguration: config)?
            .withRenderingMode(.alwaysTemplate)
    }()

    private var topBarLiveTVTabLabel: some View {
        Label {
            Text(TVTab.liveTV.title)
        } icon: {
            if let icon = Self.topBarLiveTVIcon {
                Image(uiImage: icon)
            } else {
                Image(systemName: TVTab.liveTV.symbol)
                    .symbolRenderingMode(.monochrome)
                    .symbolVariant(.none)
            }
        }
    }

    private var liveTVTabLabel: some View {
        Label(TVTab.liveTV.title, systemImage: TVTab.liveTV.symbol)
            .symbolRenderingMode(.monochrome)
            .symbolVariant(.none)
    }

    private var settingsTabLabel: some View {
        Label(
            TVTab.settings.title,
            systemImage: sessionNeedsReauthentication ? "exclamationmark.circle" : TVTab.settings.symbol
        )
    }

    // Compatibility shell for systems predating native tab sections.
    private var standardTabs: some View {
        TabView(selection: activeTabBinding) {
            homeTabContent
                .tabItem { Label(TVTab.home.title, systemImage: TVTab.home.symbol) }
                .tag(TVTab.home)
            if WatchPartyConfiguration.isEnabled && showWatchPartyTab {
                partyTabContent
                    .tabItem { Label(TVTab.party.title, systemImage: TVTab.party.symbol) }
                    .tag(TVTab.party)
            }
            searchTab
                .environment(\.tvTopBarScrollEnabled, useTopNavigation && selectedTab == .search)
                .tabItem { Label(TVTab.search.title, systemImage: TVTab.search.symbol) }
                .tag(TVTab.search)
            libraryTabContent
                .environment(\.tvTopBarScrollEnabled, useTopNavigation && selectedTab == .library)
                .tabItem { Label(TVTab.library.title, systemImage: TVTab.library.symbol) }
                .tag(TVTab.library)
            if nativeIPTVEnabled {
                liveTVTabContent
                    .tabItem { topBarLiveTVTabLabel }
                    .tag(TVTab.liveTV)
            }
            if showCalendarTab {
                calendarTabContent
                    .tabItem { Label(TVTab.calendar.title, systemImage: TVTab.calendar.symbol) }
                    .tag(TVTab.calendar)
            }
            if showSurpriseMeTab {
                surpriseMeTabContent
                    .tabItem { Label(TVTab.surprise.title, systemImage: TVTab.surprise.symbol) }
                    .tag(TVTab.surprise)
            }
            settingsTabContent
                .tabItem { settingsTabLabel }.tag(TVTab.settings)
            ForEach(transientFolderStack) { destination in
                transientFolderTabContent(destination)
                    .tabItem { collectionTabLabel(destination) }
                    .tag(TVTab.collection(destination.id))
            }
            ForEach(directCollectionDestinations + genreCollectionDestinations) { destination in
                collectionTabContent(destination)
                    .tabItem { collectionTabLabel(destination) }
                    .tag(TVTab.collection(destination.id))
            }
        }
    }

    private var topBarProfileContent: some View {
        VStack(spacing: 24) {
            ProfileAvatarView(
                avatarId: displayedProfile?.avatarId ?? ProfileAvatarCatalog.defaultId,
                size: 144,
                showsFocusOutline: false
            )
            Text(profileTabTitle)
                .font(.title2.bold())
            Button {
                guard !isProfileFocusPending else { return }
                onSwitchProfile()
            } label: {
                Label(L10n.string("profile_change", fallback: "Change Profile"), systemImage: "arrow.left.arrow.right")
            }
            .disabled(isProfileFocusPending)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var partyTabContent: some View {
        if let service = watchPartyOwner.service {
            WatchPartyLobbyView(owner: watchPartyOwner, service: service,
                onChooseSharedSource: onChoosePartySharedSource,
                onReturnToPlayer: { PictureInPictureManager.shared.restoreFullscreenFromApp() },
                canUseAccount: isAuthenticated && !sessionNeedsReauthentication && activeProfile != nil,
                isChoosing: partyIsChoosing, onCreate: onCreateParty,
                onChooseSource: onChoosePartySource, onCancelSelection: onCancelPartySelection,
                onOpenProfile: {
                    if !isAuthenticated || sessionNeedsReauthentication {
                        onSignIn()
                    } else {
                        onSwitchProfile()
                    }
                },
                detailsMedia: partyDetailsMedia, onRoomExited: onPartyRoomExited)
        } else {
            Text(L10n.string("party_signin_profile_prompt", fallback: "Sign in and choose a profile to use Watch Party."))
        }
    }

    @available(tvOS 18.0, *)
    @TabContentBuilder<TVTab>
    private var coreTabs: some TabContent<TVTab> {
        Tab(TVTab.home.title, systemImage: TVTab.home.symbol, value: TVTab.home) {
            homeTabContent
        }
        if WatchPartyConfiguration.isEnabled && showWatchPartyTab {
            Tab(TVTab.party.title, systemImage: TVTab.party.symbol, value: TVTab.party) {
                partyTabContent
            }
        }
        Tab(TVTab.search.title, systemImage: TVTab.search.symbol, value: TVTab.search) {
            searchTab
        }
        Tab(TVTab.library.title, systemImage: TVTab.library.symbol, value: TVTab.library) {
            libraryTabContent
        }
    }

    @available(tvOS 18.0, *)
    private var groupedCollectionTabs: some View {
        TabView(selection: activeTabBinding) {
            // tvOS 27 opens the profile picker from the sidebar header instead.
            if #unavailable(tvOS 27.0) {
                Tab(value: TVTab.profile) { Color.clear } label: { profileTabLabel }
            }
            coreTabs
            if nativeIPTVEnabled {
                Tab(value: TVTab.liveTV) {
                    liveTVTabContent
                } label: {
                    liveTVTabLabel
                }
            }
            if showCalendarTab {
                Tab(TVTab.calendar.title, systemImage: TVTab.calendar.symbol, value: TVTab.calendar) {
                    calendarTabContent
                }
            }
            if showSurpriseMeTab {
                Tab(TVTab.surprise.title, systemImage: TVTab.surprise.symbol, value: TVTab.surprise) {
                    surpriseMeTabContent
                }
            }
            Tab(value: TVTab.settings) {
                settingsTabContent
            } label: { settingsTabLabel }
            // A tab builder takes at most 10 direct children.
            Group {
                if !directCollectionDestinations.isEmpty || !transientFolderStack.isEmpty {
                    TabSection {
                        // Folders opened from Home sit at the top of Collections
                        // (newest first) until the stack is left for another tab.
                        ForEach(transientFolderStack.reversed()) { destination in
                            Tab(value: TVTab.collection(destination.id)) {
                                transientFolderTabContent(destination)
                            } label: {
                                collectionTabLabel(destination)
                            }
                        }
                        ForEach(directCollectionDestinations) { destination in
                            Tab(value: TVTab.collection(destination.id)) {
                                collectionTabContent(destination)
                            } label: {
                                collectionTabLabel(destination)
                            }
                        }
                    } header: {
                        Text(L10n.string("tmdb_collections_title", fallback: "Collections"))
                    }
                }
                if !genreCollectionDestinations.isEmpty {
                    genreTabSection
                }
            }
        }
    }

    @available(tvOS 18.0, *)
    private var genreTabSection: some TabContent<TVTab> {
        TabSection {
            ForEach(genreCollectionDestinations) { destination in
                Tab(value: TVTab.collection(destination.id)) {
                    collectionTabContent(destination)
                } label: {
                    collectionTabLabel(destination)
                }
            }
        } header: {
            Label(L10n.string("sidebar_genres_title", fallback: "Genres"), systemImage: "square.grid.2x2.fill")
        }
    }

    // MARK: - Nuvio icon rail (Settings > Sidebar > Nuvio Icon Sidebar)

    /// The sections the rail shows, in the sidebar's order.
    private var nuvioRailTabs: [TVTab] {
        var tabs: [TVTab] = [.home]
        if WatchPartyConfiguration.isEnabled && showWatchPartyTab { tabs.append(.party) }
        tabs += [.search, .library]
        if nativeIPTVEnabled { tabs.append(.liveTV) }
        if showCalendarTab { tabs.append(.calendar) }
        if showSurpriseMeTab { tabs.append(.surprise) }
        tabs.append(.settings)
        return tabs
    }

    /// A slim icon rail over the leading edge, as in Nuvio's desktop and
    /// mobile apps, in place of the Apple TV sidebar. Select switches section;
    /// Menu in a section moves focus back to the rail.
    private var nuvioRailShell: some View {
        ZStack(alignment: .leading) {
            ZStack {
                // Home stays alive so its rows and scroll position survive a
                // visit to another section.
                homeTabContent
                    .opacity(selectedTab == .home || selectedTab == .profile ? 1 : 0)
                    .disabled(!(selectedTab == .home || selectedTab == .profile))
                nuvioRailSection
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The content's focus section starts past the closed sidebar, so
            // Right from any sidebar row finds it, whether or not a row of the
            // page lines up with that row. The page itself still fills the screen.
            .padding(.leading, -TVNuvioRail.collapsedWidth)
            .focusSection()
            .padding(.leading, TVNuvioRail.collapsedWidth)
            .environment(\.nuvioRailExitCount, nuvioRailExitCount)
            .onChange(of: nuvioRailHasFocus) { wasInside, isInside in
                guard wasInside, !isInside else { return }
                // Focus is briefly nowhere while the sidebar moves it to the
                // current section. Only a lasting exit counts.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if !nuvioRailHasFocus { nuvioRailExitCount += 1 }
                }
            }
            .onExitCommand { railFocus = nuvioRailTabs.contains(selectedTab) ? selectedTab : .home }

            TVNuvioRail(
                tabs: nuvioRailTabs,
                selection: selectedTab,
                focus: $railFocus,
                profileFocus: $railProfileFocus,
                isDisabled: isProfileFocusPending,
                avatarId: displayedProfile?.avatarId ?? ProfileAvatarCatalog.defaultId,
                profileName: profileTabTitle,
                profiles: profiles,
                activeProfileId: displayedProfile?.id,
                needsAttention: sessionNeedsReauthentication,
                backgroundColor: Color.nuvioBackground(amoled: amoled, body: bodyColor),
                onSelect: { selectedTab = $0 },
                onProfile: {
                    guard !isProfileFocusPending else { return }
                    if selectedTab == .settings { syncManager.flushPendingPushes() }
                    onSwitchProfile()
                },
                onPickProfile: { profile in
                    guard !isProfileFocusPending else { return }
                    if selectedTab == .settings { syncManager.flushPendingPushes() }
                    onPickProfile(profile)
                }
            )
            .onAppear {
                if isProfileFocusPending {
                    railFocus = nil
                    railProfileFocus = nil
                }
            }
            .onChange(of: isProfileFocusPending) { _, pending in
                if pending {
                    railFocus = nil
                    railProfileFocus = nil
                }
            }
        }
    }

    private var nuvioRailHasFocus: Bool { railFocus != nil || railProfileFocus != nil }

    @ViewBuilder
    private var nuvioRailSection: some View {
        switch selectedTab {
        case .home, .profile: EmptyView()
        case .party: partyTabContent
        case .search: searchTab
        case .library: libraryTabContent
        case .liveTV: liveTVTabContent
        case .calendar: calendarTabContent
        case .surprise: surpriseMeTabContent
        case .settings: settingsTabContent
        case .collection(let id):
            if let route = collectionDestinationRoute(for: id, transient: transientFolderStack,
                                                      configured: collectionDestinations) {
                switch route {
                case .transient(let destination): transientFolderTabContent(destination)
                case .configured(let destination): collectionTabContent(destination)
                }
            }
        }
    }

    @ViewBuilder
    private var tabShell: some View {
        if useTopNavigation {
            standardTabs
        } else if useNuvioRail {
            nuvioRailShell
        } else if #available(tvOS 27.0, *) {
            groupedCollectionTabs
                .tabViewSidebarHeader {
                    TVSidebarProfileHeader(profile: displayedProfile) {
                        guard !isProfileFocusPending else { return }
                        if selectedTab == .settings { syncManager.flushPendingPushes() }
                        onSwitchProfile()
                    }
                    .disabled(isProfileFocusPending)
                }
        } else if #available(tvOS 18.0, *) {
            groupedCollectionTabs
        } else {
            standardTabs
        }
    }

    private var topBarItemsSignature: String {
        "\(showWatchPartyTab)|\(nativeIPTVEnabled)|\(showCalendarTab)|\(showSurpriseMeTab)|\(sessionNeedsReauthentication)|\(collectionDestinations.count)|\(transientFolderStack.count)"
    }

    private var tabs: some View {
        tabShell
        .background(
            TVMainTabSettingsObserver(profileID: profileID, onChange: receiveTabSettings)
                .defaultAppStorage(ProfileSettings.store(for: profileID))
                .id(profileID ?? "none")
        )
        .background(
            NativeTopBarProfilePlaceholder(
                enabled: useTopNavigation,
                title: profileTabTitle,
                avatar: profileTabAvatar.image,
                avatarSymbol: ProfileAvatarCatalog.symbolName(for: displayedProfile?.avatarId),
                needsReauth: sessionNeedsReauthentication,
                tabItemsSignature: topBarItemsSignature
            )
        )
        .background(NativeTopBarClock(enabled: useTopNavigation))
        .background(Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea())
        .sheet(isPresented: $showingReauthSheet) {
            ReauthSheet(auth: authManager) {
                syncManager.beginPostLoginSync()
            }
        }
        .onAppear {
#if NUVIO_SIDEBAR_WATCHDOG
            let operation = TVHomeDebugTrace.beginHomeOperation("home.tabShell.appear")
            defer { TVHomeDebugTrace.endHomeOperation(operation) }
#endif
            if selectedTab != .home { lastNonHomeTab = selectedTab }
            TVHomeDebugTrace.startWatchdogIfNeeded()
            refreshCollectionDestinations()
            AvatarCatalogStore.shared.loadIfNeeded()
            profileTabAvatar.refresh(avatarId: displayedProfile?.avatarId)
            if sessionNeedsReauthentication {
                showingReauthSheet = true
            }
        }
        .onChange(of: sessionNeedsReauthentication) { _, needsReauth in
            if needsReauth {
                showingReauthSheet = true
            }
        }
        .onChange(of: activeProfile?.id) { _, newProfileID in
            if observedTabSettings?.profileID != newProfileID { observedTabSettings = nil }
            liveTVLoadedCache.clear()
            refreshCollectionDestinations()
        }
        // A title the last launch left playing (killed or crashed) gets its missing Trakt pause.
        .task(id: activeProfile?.id) {
            guard activeProfile != nil else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            await TraktOpenPlaybackRecovery.recoverIfNeeded()
        }
        .task(id: collectionDestinations.map(\.revision)) {
            await collectionSidebarArtwork.load(collectionDestinations)
        }
        .onChange(of: homeCollectionsRevision) { _, _ in refreshCollectionDestinations() }
        .onReceive(NotificationCenter.default.publisher(for: CollectionsStore.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshCollectionDestinations()
        }
        .onReceive(NotificationCenter.default.publisher(for: CollectionSidebarPreferences.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshCollectionDestinations()
        }
        .onChange(of: displayedProfile?.avatarId) { _, newValue in
            profileTabAvatar.refresh(avatarId: newValue)
        }
        .onReceive(NotificationCenter.default.publisher(for: TVHomeCatalogOrder.forceRefreshNotification).receive(on: RunLoop.main)) { _ in
            homeStore.requestManualCatalogRefresh(profileID: activeProfile?.id)
        }
        .onChange(of: selectedTab) { oldTab, tab in
            TVHomeDebugTrace.log("app.selectedTab changed from \(oldTab.rawValue) to \(tab.rawValue)")
            if tab != .home { lastNonHomeTab = tab }
            #if NUVIO_SIDEBAR_WATCHDOG
            TVSidebarWatchdog.shared.committedTabChange(from: oldTab, to: tab)
            #endif
            if oldTab == .settings {
                syncManager.flushPendingPushes()
            }
            if tab == .profile {
                if isProfileFocusPending {
                    TVHomeDebugTrace.log("app.selectedTab reset from Profile to Home because isProfileFocusPending is true")
                    selectedTab = .home
                    return
                }
                if !useTopNavigation { onSwitchProfile() }
            }
        }
        // Re-attempt once the catalog finishes loading, since the first refresh
        // can't resolve the avatar image before then.
        .onReceive(AvatarCatalogStore.shared.$items.receive(on: RunLoop.main)) { _ in
            profileTabAvatar.refresh(avatarId: displayedProfile?.avatarId)
        }
    }
}

/// Nuvio's sidebar: an icon rail on the leading edge with the profile at the
/// top and one row per section. Like the desktop app's, which opens on hover,
/// it opens while it has focus to show the profile name and section labels,
/// and closes to icons when focus returns to the content. In Settings it stays
/// closed, as on desktop, because the Settings list sits right beside it.
private struct TVNuvioRail: View {
    let tabs: [TVTab]
    let selection: TVTab
    var focus: FocusState<TVTab?>.Binding
    var profileFocus: FocusState<String?>.Binding
    var isDisabled: Bool = false
    let avatarId: String
    let profileName: String
    let profiles: [Profile]
    let activeProfileId: String?
    let needsAttention: Bool
    let backgroundColor: Color
    let onSelect: (TVTab) -> Void
    /// Opens the full who's-watching screen.
    let onProfile: () -> Void
    let onPickProfile: (Profile) -> Void

    private var avatarFocused: Bool { focus.wrappedValue == .profile }
    private var hasFocus: Bool { focus.wrappedValue != nil || profileFocus.wrappedValue != nil }
    /// Focus is outside the sidebar, so the next row it reaches is an entry.
    @State private var cameFromContent = true
    /// The list of profiles under the profile row is open.
    @State private var showsProfiles = false
    @FocusState private var entryStripFocused: Bool

    static let collapsedWidth: CGFloat = 96
    static let expandedWidth: CGFloat = 340
    /// The desktop sidebar's timing: 200 ms, fast out, slow in.
    static let motion = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.2)

    private var isExpanded: Bool {
        guard hasFocus || entryStripFocused else { return false }
        return selection != .settings || showsProfiles
    }

    /// The row focus lands on when it enters the closed sidebar.
    private var landingTab: TVTab? { tabs.contains(selection) ? selection : tabs.first }

    /// The filled variant of a section's symbol when there is one, as the
    /// desktop sidebar's icons are solid (Live TV stays outlined with no fill).
    static func filledSymbol(_ name: String) -> String {
        let filled = name.hasSuffix(".fill") ? name : name + ".fill"
        return UIImage(systemName: filled) != nil ? filled : name
    }

    static func railSymbol(for tab: TVTab) -> String {
        guard tab != .liveTV else { return tab.symbol }
        return filledSymbol(tab.symbol)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                // One profile has nothing to list, so it goes to the full screen.
                if profiles.count > 1 { showsProfiles.toggle() } else { onProfile() }
            } label: {
                TVNuvioRailRow(isFocused: avatarFocused, isExpanded: isExpanded, label: profileName, labelIsProminent: true) {
                    ProfileAvatarView(avatarId: avatarId, size: 46, isFocused: false, showsFocusOutline: false)
                }
            }
            .buttonStyle(TVNuvioRailButtonStyle())
            .focused(focus, equals: .profile)
            .focusEffectDisabledIfAvailable()
            .accessibilityLabel(TVTab.profile.title)
            .padding(.top, 56)

            if showsProfiles {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(profiles) { profile in
                        let isActive = profile.id == activeProfileId
                        Button {
                            showsProfiles = false
                            if !isActive { onPickProfile(profile) }
                        } label: {
                            TVNuvioRailRow(
                                isFocused: profileFocus.wrappedValue == profile.id,
                                isExpanded: isExpanded,
                                label: ProfileDisplayName.resolve(profile: profile, settingsName: ""),
                                labelIsProminent: isActive,
                                iconSize: 38
                            ) {
                                ProfileAvatarView(avatarId: profile.avatarId, size: 34, isFocused: false, showsFocusOutline: false)
                                    .opacity(isActive || profileFocus.wrappedValue == profile.id ? 1 : 0.7)
                            }
                        }
                        .buttonStyle(TVNuvioRailButtonStyle())
                        .focused(profileFocus, equals: profile.id)
                        .focusEffectDisabledIfAvailable()
                        .accessibilityLabel(profile.name)
                        .accessibilityAddTraits(isActive ? .isSelected : [])
                    }
                }
                .padding(.leading, 7)
                .padding(.top, 8)
                .transition(.opacity)
            }

            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(tabs) { tab in
                    let isFocused = focus.wrappedValue == tab
                    let isSelected = tab == selection
                    Button { onSelect(tab) } label: {
                        TVNuvioRailRow(isFocused: isFocused, isExpanded: isExpanded, label: tab.title, labelIsProminent: isSelected) {
                            Image(systemName: Self.railSymbol(for: tab))
                                .symbolRenderingMode(.monochrome)
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(isSelected ? Color.black : Color.white.opacity(isFocused ? 1 : 0.62))
                                .frame(width: 52, height: 52)
                                .background(
                                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                                        .fill(isSelected ? Color.white : Color.clear)
                                )
                                .overlay(alignment: .topTrailing) {
                                    if tab == .settings && needsAttention {
                                        Circle().fill(Color.orange).frame(width: 12, height: 12).offset(x: 2, y: -2)
                                    }
                                }
                        }
                    }
                    .buttonStyle(TVNuvioRailButtonStyle())
                    .focused(focus, equals: tab)
                    .focusEffectDisabledIfAvailable()
                    .accessibilityLabel(tab.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            Spacer(minLength: 0)
            // Balances the profile row so the sections sit at the screen's centre.
            Color.clear.frame(height: showsProfiles ? 0 : 128)
        }
        // tvOS only moves Left onto a row that is level with the focused
        // item, so from the top of a page it would not reach the sidebar. This
        // full-height strip is level with everything. It takes the focus and
        // passes it to the current section.
        .disabled(isDisabled)
        .background(alignment: .leading) {
            Color.clear
                .frame(width: 64)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .focusable(!hasFocus && !isDisabled)
                .focused($entryStripFocused)
                .focusEffectDisabledIfAvailable()
                .accessibilityHidden(true)
        }
        .onChange(of: entryStripFocused) { _, focused in
            guard focused, !isDisabled, let landingTab else { return }
            cameFromContent = false
            DispatchQueue.main.async { focus.wrappedValue = landingTab }
        }
        .padding(.leading, 16)
        .frame(width: isExpanded ? Self.expandedWidth : Self.collapsedWidth, alignment: .leading)
        .frame(maxHeight: .infinity)
        // A solid panel with a hard edge, as on desktop: the page never shows
        // through the labels.
        .background(backgroundColor)
        .animation(Self.motion, value: isExpanded)
        .animation(Self.motion, value: showsProfiles)
        .focusSection()
        // tvOS moves focus to the row nearest the one it came from. Arriving
        // from the content, it goes to the current section instead.
        // Do NOT attach `.defaultFocus(..., priority: .userInitiated)` here: on a
        // fresh launch that steals initial focus from Home and pops the sidebar open.
        .onChange(of: hasFocus) { _, isInside in
            guard !isInside else { return }
            // Focus is briefly nowhere while it moves between rows, so only a
            // lasting exit closes the profile list and counts as leaving.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                guard !hasFocus else { return }
                cameFromContent = true
                showsProfiles = false
            }
        }
        .onChange(of: focus.wrappedValue) { previous, current in
            guard cameFromContent, let current else { return }
            cameFromContent = false
            guard previous == nil, let landingTab, current != landingTab else { return }
            // After tvOS has finished its own move, or the request is dropped.
            DispatchQueue.main.async { focus.wrappedValue = landingTab }
        }
        .ignoresSafeArea()
    }
}

/// One row of the rail: an icon slot, and a label that slides in when the
/// rail is open. The focused row lifts onto a light platter.
private struct TVNuvioRailRow<Icon: View>: View {
    let isFocused: Bool
    let isExpanded: Bool
    let label: String
    let labelIsProminent: Bool
    var iconSize: CGFloat = 52
    @ViewBuilder let icon: () -> Icon

    private var slot: CGFloat { iconSize + 12 }

    var body: some View {
        // The row's own frame is only the icon slot. tvOS looks for the next
        // item past the focused frame's edge, so a frame as wide as the open
        // sidebar would make Right skip everything the sidebar covers. The
        // platter and the label are drawn outside that frame.
        icon().frame(width: iconSize, height: iconSize)
            .padding(6)
            .background(alignment: .leading) {
                // Closed, the platter is no wider than the icon, so a ring
                // marks the focused row.
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.white.opacity(isFocused ? 0.14 : 0))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.white.opacity(isFocused && !isExpanded ? 0.9 : 0), lineWidth: 3)
                    )
                    .frame(width: isExpanded ? TVNuvioRail.expandedWidth - 32 : slot)
            }
            .overlay(alignment: .leading) {
                if isExpanded {
                    Text(label)
                        .font(.system(size: iconSize < 52 ? 24 : 28, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(isFocused || labelIsProminent ? 1 : 0.6))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.leading, slot + 10)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }
            }
        .scaleEffect(isFocused ? 1.04 : 1, anchor: .leading)
        .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}

/// Dims a rail row while Select is held, as tvOS buttons do.
private struct TVNuvioRailButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

@available(tvOS 27.0, *)
private struct TVSidebarProfileHeader: View {
    let profile: Profile?
    /// Opens the profile picker.
    let action: () -> Void

    @FocusState private var isFocused: Bool
    @AppStorage(SettingsKey.profileName) private var settingsProfileName = "Nuvio User"

    var body: some View {
        Button(action: action) {
            headerContent
        }
        .buttonStyle(PosterCardButtonStyle())
        .scaleEffect(isFocused ? 1.05 : 1.0, anchor: .leading)
        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: isFocused)
        .focused($isFocused)
        .focusEffectDisabled()
    }

    private var headerContent: some View {
        HStack(spacing: 12) {
            TVSidebarAvatar(profile: profile, isFocused: isFocused)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                if isFocused {
                    Text(L10n.string("profile_change", fallback: "Change Profile"))
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white.opacity(0.72))
                        .lineLimit(1)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }

            Spacer(minLength: 8)

            TVSidebarClock()
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(.white.opacity(0.68))
                .fixedSize(horizontal: true, vertical: false)
                .opacity(isFocused ? 0 : 1)
                .animation(isFocused ? .easeOut(duration: 0.12) : .easeInOut(duration: 0.25), value: isFocused)
                .accessibilityHidden(isFocused)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private var displayName: String {
        ProfileDisplayName.resolve(profile: profile, settingsName: settingsProfileName)
    }
}

private struct TVSidebarAvatar: View {
    let profile: Profile?
    let isFocused: Bool

    var body: some View {
        ProfileAvatarView(
            avatarId: profile?.avatarId ?? ProfileAvatarCatalog.defaultId,
            size: 54,
            isFocused: isFocused,
            showsFocusOutline: false
        )
        .scaleEffect(isFocused ? 1.15 : 1)
        .offset(y: isFocused ? -2 : 0)
        .shadow(color: .black.opacity(isFocused ? 0.42 : 0), radius: isFocused ? 16 : 0, x: 0, y: isFocused ? 8 : 0)
        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: isFocused)
    }
}

enum ProfileDisplayName {
    static func resolve(profile: Profile?, settingsName: String) -> String {
        if let profileName = profile?.name.trimmingCharacters(in: .whitespacesAndNewlines),
           !profileName.isEmpty {
            return profileName
        }
        let trimmed = settingsName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Nuvio User" : trimmed
    }
}

/// Follows Home's focused card for `TVHomeView`. Only this empty view reads it, so a move from
/// card to card redraws it instead of all of Home.
private struct TVHomeFocusedCardObserver: View {
    let focus: FocusState<String?>.Binding
    let onChange: (String?, String?) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: focus.wrappedValue) { oldValue, newValue in
                onChange(oldValue, newValue)
            }
    }
}

enum TVHomePrefetchPlanner {
    static let startupGraceDuration: CFTimeInterval = 1.5
    static let horizontalLookaheadAheadCount = 5
    static let horizontalLookaheadBehindCount = 2
    static let verticalLookaheadLimits = [4, 3]
    static let rowRatingsFocusedRowLimit = 12
    static let rowRatingsNextRowLimit = 8

    static func remainingStartupGraceNanoseconds(
        until deadline: CFTimeInterval,
        now: CFTimeInterval
    ) -> UInt64 {
        guard deadline > now else { return 0 }
        return UInt64((deadline - now) * 1_000_000_000)
    }

    static func shouldWarmRemoteMetadata(for meta: NuvioMeta) -> Bool {
        !meta.id.hasPrefix("jellyfin-")
            && !meta.id.hasPrefix("plex-")
            && !AnimeSource.isAnimeTitleID(meta.id)
    }

    static func adjacentItems(in items: [NuvioMeta], around index: Int) -> [NuvioMeta] {
        var result: [NuvioMeta] = []
        if items.indices.contains(index + 1) {
            result.append(items[index + 1])
        }
        if index > 0, items.indices.contains(index - 1) {
            result.append(items[index - 1])
        }
        return result
    }

    static func rowRatingsPrefetchMetas(
        sections: [TVHomeSection],
        focusedSectionID: String,
        focusedMetaID: String?
    ) -> [NuvioMeta] {
        guard let rowIndex = sections.firstIndex(where: { $0.id == focusedSectionID }) else {
            return []
        }
        var result: [NuvioMeta] = []
        var seenIDs = Set<String>()
        func appendUnique(_ metas: ArraySlice<NuvioMeta>) {
            for meta in metas where seenIDs.insert(meta.id).inserted {
                result.append(meta)
            }
        }

        let focusedSection = sections[rowIndex]
        if !focusedSection.isLoadingPlaceholder, !focusedSection.items.isEmpty {
            let items = focusedSection.items
            if let focusedMetaID, let idx = items.firstIndex(where: { $0.id == focusedMetaID }) {
                let end = min(items.count, idx + rowRatingsFocusedRowLimit)
                appendUnique(items[idx..<end])
                if idx > 0 {
                    appendUnique(items[0..<min(idx, 4)])
                }
            } else {
                appendUnique(items.prefix(rowRatingsFocusedRowLimit))
            }
        }

        if let nextSection = sections[(rowIndex + 1)...].first(where: { !$0.isLoadingPlaceholder && !$0.items.isEmpty }) {
            appendUnique(nextSection.items.prefix(rowRatingsNextRowLimit))
        }
        return result
    }

    static func posterLookaheadRequests(
        sections: [TVHomeSection],
        focusedSectionID: String,
        focusedMetaID: String,
        tileShapesBySectionID: [String: CollectionTileShape],
        homeLayout: String,
        continueWatchingByMetaId: [String: ContinueWatchingItem] = [:],
        customPosterURLPattern: String = "",
        customPosterScreen: CustomPosterScreen = .home,
        customPosterEnabledScreens: String = "all",
        cardSizeScale: CGFloat = 1.0,
        displayScale: CGFloat = 2.0
    ) -> [PosterArtworkCache.PrefetchRequest] {
        guard let rowIndex = sections.firstIndex(where: { $0.id == focusedSectionID }) else {
            return []
        }
        var candidates: [(section: TVHomeSection, meta: NuvioMeta)] = []
        let focusedRow = sections[rowIndex]
        if !focusedRow.isLoadingPlaceholder,
           !focusedRow.items.isEmpty,
           let focusedIndex = focusedRow.items.firstIndex(where: { $0.id == focusedMetaID }) {
            let aheadEnd = min(focusedRow.items.count - 1, focusedIndex + horizontalLookaheadAheadCount)
            if focusedIndex + 1 <= aheadEnd {
                for idx in (focusedIndex + 1)...aheadEnd {
                    candidates.append((focusedRow, focusedRow.items[idx]))
                }
            }
            let behindStart = max(0, focusedIndex - horizontalLookaheadBehindCount)
            if behindStart < focusedIndex {
                for idx in behindStart..<focusedIndex {
                    candidates.append((focusedRow, focusedRow.items[idx]))
                }
            }
        }

        var verticalAdded = 0
        for candidateSection in sections[(rowIndex + 1)...] {
            guard !candidateSection.isLoadingPlaceholder, !candidateSection.items.isEmpty else { continue }
            let limit = verticalLookaheadLimits[verticalAdded]
            for meta in candidateSection.items.prefix(limit) {
                candidates.append((candidateSection, meta))
            }
            verticalAdded += 1
            if verticalAdded >= verticalLookaheadLimits.count { break }
        }

        var seen = Set<PosterArtworkCache.PrefetchRequest>()
        var requests: [PosterArtworkCache.PrefetchRequest] = []
        for (section, meta) in candidates {
            let isContinueRow = section.id == TVHomeSection.continueWatchingId
                || section.id == TVHomeSection.upcomingId
            let continueItem = isContinueRow ? continueWatchingByMetaId[meta.id] : nil
            let tileShape = tileShapesBySectionID[section.id] ?? section.tileShape
            guard let request = PosterCard.preferredArtworkRequest(
                meta: meta,
                tileShape: tileShape,
                homeLayout: homeLayout,
                isContinueOrUpcomingCard: isContinueRow,
                continueEpisodeText: continueItem?.episodeLabel,
                continueEpisodeArtworkURL: continueItem?.episodeThumbnailOverride,
                customPosterURLPattern: customPosterURLPattern,
                customPosterScreen: customPosterScreen,
                customPosterEnabledScreens: customPosterEnabledScreens,
                cardSizeScale: cardSizeScale,
                displayScale: displayScale
            ), seen.insert(request).inserted else {
                continue
            }
            requests.append(request)
        }
        return requests
    }
}

private final class TVHomeFocusWork {
    /// Home's `isProfileFocusPending` as it is now. A row is an equatable view that keeps the
    /// closures it was built with, and they read Home's inputs as they were then: the rows
    /// built while the profile gate was up went on reporting card focus to the gate after it
    /// had lifted, each move writing Home's state and so redrawing Home.
    var isProfileFocusPendingNow = false
    struct VisibleSectionsSignature: Equatable {
        let cwVisible: Bool
        let cwPlaceholder: Bool
        let cwCount: Int
        let cwFirstId: String?
        let upCount: Int
        let upFirstId: String?
        let localCount: Int
        let jellyfinCount: Int
        let plexCount: Int
        let iptvVODCount: Int
        let iptvLiveHomeCount: Int
        let storeRevision: UInt
        let addonCatalogs: Bool
        let hideUnreleased: Bool
        let cwLandscape: Bool
        let landscapePosters: Bool
        let calendarToday: [NuvioMeta]
    }
    struct CachedVisibleSections {
        let signature: VisibleSectionsSignature
        let sections: [TVHomeSection]
    }
    var cachedVisibleSections: CachedVisibleSections?
    /// Every card's focus key, worked out again only when the rows change: Home's body asks for
    /// them on each redraw (to notice a row change), and building a key for each card of every
    /// row cost several milliseconds on every move.
    struct CachedFocusRows {
        let sectionsSignature: VisibleSectionsSignature
        let layout: String
        let gridRows: Int
        let rows: [TVHomeFocusRow]
    }
    var cachedFocusRows: CachedFocusRows?
    var defersOverlayPreparation = false
    /// The hero's Play or info button opened Details or the player, so focus goes back to the
    /// hero when it closes, not to a card.
    var overlayOpenedFromGridHero = false
    /// Bumped when focus leaves the card Home is putting it back on (after Details or the
    /// player), for the Back press that checks whether it stayed. Kept here, out of Home's state:
    /// bumped on every move after a return from Details, it redrew Home two more times a move.
    var focusMovedAwayGeneration = 0
    /// The card the rows last reported focused (nil: off the cards), and a count that tells a
    /// pending "off the cards" whether a card took focus meanwhile.
    var rowFocusedCardID: String?
    var rowFocusBlurGeneration = 0
    var pendingOverlayRestoreCardID: String?
    /// Remains set until the restored card's actual focus callback runs. The
    /// shared FocusState can be updated before that callback, so it cannot be
    /// used as the restore-in-progress marker by itself.
    var restoringOverlayCardID: String?
    var acknowledgedNativeOverlayFocusCardID: String?
    var restoreReleaseTask: Task<Void, Never>?
    var retargetFocusTask: Task<Void, Never>?
    var pendingFocusedMeta: NuvioMeta?
    var pendingFocusedFolder: TVCollectionFolderItem?
    var pendingSectionId: String?
    var focusSettleTask: Task<Void, Never>?
    var heroEnrichmentTask: Task<Void, Never>?
    var enrichedHeroMetadata: [String: NuvioMeta] = [:]
    /// Drives the focused-poster → backdrop expansion (shared with the Collection view).
    let landscapeScheduler = LandscapeFocusScheduler()
    var lastFocusTransitionTime: Double = 0
    var fastScrollSettleTask: Task<Void, Never>?
    /// Deferred fallback for the one direction the outer vertical ScrollView
    /// can consume before the previous lazy row is materialized.
    var upwardFocusTask: Task<Void, Never>?
    /// What follows the end of a tvOS fast scroll of Home (`handleSystemFastScroll`).
    var systemScrollEndTask: Task<Void, Never>?
    /// The rows coming back a step at a time after Back jumped Home to the top; meanwhile the
    /// rows around where focus was stay built (not all taken down in the jump's frame either).
    var rowStageTask: Task<Void, Never>?
    var isStagingRowsAfterJump = false
    var focusedRowIndex: Int = 0
    /// Each row's height as last laid out, for the empty space that stands in for it while it
    /// is not built. A guessed height there moved every row below it when a row was taken down
    /// or built again, and with rows of other shapes (wide cards, a label under each card) Home
    /// jumped in the middle of a run of moves.
    var rowHeights: [String: CGFloat] = [:]
    /// Where each row built so far starts in Home's scroll content, for `moveHome`.
    var rowTops: [String: CGFloat] = [:]
    /// Each Home instance's own vertical scroll view box (keeps Main Home and Collection tabs separate,
    /// and holds `contentOffset.y` during `moveHome` animations).
    let verticalScrollBox = TVScrollViewBox()
    /// Rows built since focus last rested on a row. They stay built until it rests again: in a
    /// fast run of moves the scroll is still on its way and can show a row two or three behind
    /// the focused one, which vanished when the rows around focus moved on without it.
    var rowsBuiltDuringRun: Set<String> = []
    var watchedTitlesGeneration = 0
    var watchedTitlesTask: Task<Void, Never>?
    var localTitlesGeneration = 0
    var localTitlesTask: Task<TVHomeSection?, Never>?
    var jellyfinSectionsGeneration = 0
    var jellyfinSectionsTask: Task<[TVHomeSection], Never>?
    var plexSectionsGeneration = 0
    var plexSectionsTask: Task<[TVHomeSection], Never>?
    var iptvVODSectionsGeneration = 0
    var iptvVODSectionsTask: Task<[TVHomeSection], Never>?
    var localContinueWatchingGeneration = 0
    var localContinueWatchingTask: Task<Void, Never>?
    var originsRefreshGeneration = 0
    var originsRefreshTask: Task<Void, Never>?
    var spoilerEligibilityGeneration = 0
    var spoilerEligibilityTask: Task<Void, Never>?

    var startupGraceDeadline: CFTimeInterval = 0
    var startupGraceTask: Task<Void, Never>?
    var deferredPostGraceSettledWork = false
    var posterPrefetchTask: Task<Void, Never>?
    var rowRatingsPrefetchTask: Task<Void, Never>?
    var rowRatingsBatchNetworkTask: Task<Void, Never>?
    var adjacentPrefetchTask: Task<Void, Never>?
    var adjacentRatingsPrefetchTask: Task<Void, Never>?
    var settledDetailsWarmTask: Task<Void, Never>?
    var lastRatingsPrefetchedSectionID: String?

    var isWithinStartupGrace: Bool {
        TVHomePrefetchPlanner.remainingStartupGraceNanoseconds(
            until: startupGraceDeadline,
            now: CACurrentMediaTime()
        ) > 0
    }

    func cancelPrefetchWork() {
        posterPrefetchTask?.cancel()
        posterPrefetchTask = nil
        rowRatingsPrefetchTask?.cancel()
        rowRatingsPrefetchTask = nil
        rowRatingsBatchNetworkTask?.cancel()
        rowRatingsBatchNetworkTask = nil
        adjacentPrefetchTask?.cancel()
        adjacentPrefetchTask = nil
        adjacentRatingsPrefetchTask?.cancel()
        adjacentRatingsPrefetchTask = nil
        settledDetailsWarmTask?.cancel()
        settledDetailsWarmTask = nil
        lastRatingsPrefetchedSectionID = nil
    }


    func cancelAll() {
        cachedVisibleSections = nil
        restoreReleaseTask?.cancel()
        focusSettleTask?.cancel()
        heroEnrichmentTask?.cancel()
        landscapeScheduler.cancel()
        fastScrollSettleTask?.cancel()
        upwardFocusTask?.cancel()
        rowStageTask?.cancel()
        retargetFocusTask?.cancel()
        retargetFocusTask = nil
        startupGraceTask?.cancel()
        startupGraceTask = nil
        startupGraceDeadline = 0
        deferredPostGraceSettledWork = false
        cancelPrefetchWork()
        watchedTitlesGeneration &+= 1
        watchedTitlesTask?.cancel()
        watchedTitlesTask = nil
        localTitlesGeneration &+= 1
        localTitlesTask?.cancel()
        localTitlesTask = nil
        jellyfinSectionsGeneration &+= 1
        jellyfinSectionsTask?.cancel()
        jellyfinSectionsTask = nil
        plexSectionsGeneration &+= 1
        plexSectionsTask?.cancel()
        plexSectionsTask = nil
        iptvVODSectionsGeneration &+= 1
        iptvVODSectionsTask?.cancel()
        iptvVODSectionsTask = nil
        localContinueWatchingGeneration &+= 1
        localContinueWatchingTask?.cancel()
        localContinueWatchingTask = nil
        originsRefreshGeneration &+= 1
        originsRefreshTask?.cancel()
        originsRefreshTask = nil
        spoilerEligibilityGeneration &+= 1
        spoilerEligibilityTask?.cancel()
        spoilerEligibilityTask = nil
        rowStageTask = nil
        isStagingRowsAfterJump = false
        restoreReleaseTask = nil
        focusSettleTask = nil
        heroEnrichmentTask = nil
        fastScrollSettleTask = nil
        upwardFocusTask = nil
        pendingFocusedMeta = nil
        pendingFocusedFolder = nil
        pendingSectionId = nil
        defersOverlayPreparation = false
        pendingOverlayRestoreCardID = nil
        overlayOpenedFromGridHero = false
        restoringOverlayCardID = nil
        acknowledgedNativeOverlayFocusCardID = nil
        lastFocusTransitionTime = 0
        focusedRowIndex = 0
        cachedFocusRows = nil
        rowsBuiltDuringRun = []
        rowFocusedCardID = nil
        rowFocusBlurGeneration = 0
        verticalScrollBox.releaseHold()
    }
}

/// Keeps each row's horizontal position even when that row is outside the
/// materialized vertical window. This deliberately is not observable: the row
/// owns the live `@State`, and the cache is only read when a row is remounted.
private final class TVHomeRowScrollStore {
    private var indices: [String: Int] = [:]

    func index(for sectionId: String) -> Int {
        indices[sectionId] ?? 0
    }

    func setIndex(_ index: Int, for sectionId: String) {
        indices[sectionId] = index
    }

    func removeAll() {
        indices.removeAll()
    }
}


struct TVReauthBannerView: View {
    let onSignIn: () -> Void
    var onDismiss: (() -> Void)? = nil
    @FocusState private var isButtonFocused: Bool
    @FocusState private var isDismissFocused: Bool

    var body: some View {
        HStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color(red: 1.0, green: 0.72, blue: 0.2).opacity(0.22))
                    .frame(width: 46, height: 46)
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(Color(red: 1.0, green: 0.72, blue: 0.2))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string("reauth_banner_title", fallback: "Account Sync Paused"))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.white)

                Text(L10n.string(
                    "reauth_banner_subtitle",
                    fallback: "Your Nuvio session expired. Sign in to resume syncing your library, add-ons, and watch progress."
                ))
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(.white.opacity(0.75))
                .lineLimit(2)
            }

            Spacer(minLength: 16)

            Button(action: onSignIn) {
                HStack(spacing: 8) {
                    Image(systemName: "qrcode")
                    Text(L10n.string("tvos_account_sign_in", fallback: "Sign In"))
                }
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(isButtonFocused ? .black : .white)
                .padding(.horizontal, 22)
                .frame(height: 48)
                .loginGlassCapsule(highlighted: isButtonFocused, prominent: true)
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($isButtonFocused)
            .focusEffectDisabledIfAvailable()
            .scaleEffect(isButtonFocused ? 1.04 : 1)
            .animation(.easeOut(duration: 0.12), value: isButtonFocused)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(isDismissFocused ? .black : .white.opacity(0.75))
                        .frame(width: 44, height: 44)
                        .loginGlassCapsule(highlighted: isDismissFocused)
                }
                .buttonStyle(PosterCardButtonStyle())
                .focused($isDismissFocused)
                .focusEffectDisabledIfAvailable()
                .scaleEffect(isDismissFocused ? 1.05 : 1)
                .animation(.easeOut(duration: 0.12), value: isDismissFocused)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(red: 1.0, green: 0.72, blue: 0.2).opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color(red: 1.0, green: 0.72, blue: 0.2).opacity(0.32), lineWidth: 1.2)
                )
        )
        .padding(.top, 8)
        .padding(.bottom, 6)
    }
}

#if os(tvOS)
private struct TVTopBarScrollEnabledKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var tvTopBarScrollEnabled: Bool {
        get { self[TVTopBarScrollEnabledKey.self] }
        set { self[TVTopBarScrollEnabledKey.self] = newValue }
    }
}

/// Place inside the primary vertical scroll content of a top-level tab.
struct TVTopBarScrollAnchor: View {
    @Environment(\.tvTopBarScrollEnabled) private var enabled
    var isActive = true
    var body: some View { TVTopBarScrollLink(enabled: enabled && isActive) }
}

#if os(tvOS)
/// A tvOS fast scroll of the configured scroll view, as `TVScrollViewFocusConfigurator` sees it.
enum TVSystemFastScrollEvent {
    /// Focus went to the fast-scrolling index.
    case began
    /// The index scrolled the view: its new vertical offset.
    case offset(CGFloat)
    /// Focus left the index, for an item (`true`) or for nothing (`false`).
    case ended(focusLanded: Bool)
}

struct TVScrollViewFocusConfigurator: UIViewRepresentable {
    var isActive: Bool = true
    var isEnabled: Bool = true
    var scrollBox: TVScrollViewBox? = nil
    var onSystemFastScroll: ((TVSystemFastScrollEvent) -> Void)? = nil
    var onReattachToWindow: (() -> Void)? = nil

    func makeUIView(context: Context) -> ConfiguratorView {
        let view = ConfiguratorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.scrollBox = scrollBox
        view.onSystemFastScroll = onSystemFastScroll
        view.onReattachToWindow = onReattachToWindow
        return view
    }

    func updateUIView(_ uiView: ConfiguratorView, context: Context) {
        uiView.isActive = isActive
        uiView.scrollBox = scrollBox
        uiView.onSystemFastScroll = onSystemFastScroll
        uiView.onReattachToWindow = onReattachToWindow
        uiView.attachScrollViewIfNeeded()
        uiView.configureIfNeeded()
    }

    final class ConfiguratorView: UIView {
        private weak var configuredScrollView: UIScrollView?
        private var scrollEnabledObservation: NSKeyValueObservation?
        private var configurationScheduled = false
        private var hasLeftWindow = false
        private var focusObserver: NSObjectProtocol?
        private var fastScrollOffsetObservation: NSKeyValueObservation?
        private var isSystemFastScrolling = false
        var isActive = true
        weak var scrollBox: TVScrollViewBox?
        var onSystemFastScroll: ((TVSystemFastScrollEvent) -> Void)?
        var onReattachToWindow: (() -> Void)?

        /// tvOS's fast-scrolling index is a UIKit view of the scroll view itself; the content's
        /// focusable items are SwiftUI's, not UIKit views. Focus going to a UIKit view inside
        /// the scroll view is the fast scroll beginning, and focus leaving it, its end.
        private func observeFocusIfNeeded() {
            guard focusObserver == nil, onSystemFastScroll != nil else { return }
            focusObserver = NotificationCenter.default.addObserver(
                forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main
            ) { [weak self] note in
                let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
                let next = context?.nextFocusedItem
                MainActor.assumeIsolated { self?.focusDidUpdate(next: next) }
            }
        }

        private func focusDidUpdate(next: UIFocusItem?) {
            guard let scrollView = configuredScrollView else { return }
            let nextIsIndex = (next as? UIView)?.isDescendant(of: scrollView) == true
            if nextIsIndex, !isSystemFastScrolling {
                isSystemFastScrolling = true
                onSystemFastScroll?(.began)
                fastScrollOffsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
                    MainActor.assumeIsolated { self?.onSystemFastScroll?(.offset(scrollView.contentOffset.y)) }
                }
            } else if !nextIsIndex, isSystemFastScrolling {
                isSystemFastScrolling = false
                fastScrollOffsetObservation?.invalidate()
                fastScrollOffsetObservation = nil
                onSystemFastScroll?(.ended(focusLanded: next != nil))
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                hasLeftWindow = true
                if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
                focusObserver = nil
                fastScrollOffsetObservation?.invalidate()
                fastScrollOffsetObservation = nil
                isSystemFastScrolling = false
            } else {
                attachScrollViewIfNeeded()
                configureIfNeeded()
                if hasLeftWindow {
                    hasLeftWindow = false
                    onReattachToWindow?()
                }
            }
        }

        func attachScrollViewIfNeeded() {
            guard window != nil, let scrollView = findScrollView() else { return }
            if let scrollBox, scrollBox.scrollView !== scrollView {
                scrollBox.scrollView = scrollView
            }
            if isActive {
                TVHomeVerticalScroll.scrollView = scrollView
            }
        }

        func configureIfNeeded() {
            guard !configurationScheduled else { return }
            configurationScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.configurationScheduled = false
                guard self.window != nil, let scrollView = self.findScrollView() else { return }
                self.attachScrollViewIfNeeded()

                if scrollView.contentInsetAdjustmentBehavior != .never {
                    scrollView.contentInsetAdjustmentBehavior = .never
                    self.recordConfigurationWrite()
                }
                if scrollView.bounces {
                    scrollView.bounces = false
                    self.recordConfigurationWrite()
                }
                if scrollView.alwaysBounceVertical {
                    scrollView.alwaysBounceVertical = false
                    self.recordConfigurationWrite()
                }
                if scrollView.alwaysBounceHorizontal {
                    scrollView.alwaysBounceHorizontal = false
                    self.recordConfigurationWrite()
                }
                if scrollView.showsHorizontalScrollIndicator {
                    scrollView.showsHorizontalScrollIndicator = false
                    self.recordConfigurationWrite()
                }
                if scrollView.showsVerticalScrollIndicator {
                    scrollView.showsVerticalScrollIndicator = false
                    self.recordConfigurationWrite()
                }
                if scrollView.isScrollEnabled {
                    scrollView.isScrollEnabled = false
                    self.recordConfigurationWrite()
                }

                self.observeFocusIfNeeded()
                guard self.configuredScrollView !== scrollView else { return }
                self.scrollEnabledObservation?.invalidate()
                self.configuredScrollView = scrollView
                self.scrollEnabledObservation = scrollView.observe(\.isScrollEnabled, options: [.new]) { scrollView, change in
                    guard change.newValue == true else { return }
                    MainActor.assumeIsolated {
                        guard scrollView.isScrollEnabled else { return }
                        scrollView.isScrollEnabled = false
                        #if NUVIO_SIDEBAR_WATCHDOG
                        TVSidebarWatchdog.shared.recordScrollConfigurationWrite(isKVOCorrection: true)
                        #endif
                    }
                }
            }
        }

        private func recordConfigurationWrite() {
            #if NUVIO_SIDEBAR_WATCHDOG
            TVSidebarWatchdog.shared.recordScrollConfigurationWrite()
            #endif
        }

        private func findScrollView() -> UIScrollView? {
            var current: UIView? = superview
            while let c = current {
                if let sv = c as? UIScrollView {
                    return sv
                }
                current = c.superview
            }
            return nil
        }
    }
}
#endif

#if os(tvOS)
private struct TVTopBarSelectionSynchronizer: UIViewRepresentable {
    let expectedTab: TVTab
    let isProfilePending: Bool

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif

/// Experimental: associate Home's vertical rows with the system's top bar.
private struct TVTopBarScrollLink: UIViewRepresentable {
    let enabled: Bool

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif

#if os(tvOS)
/// Adds a remote-Left-only press observer to the marker's containing window.
/// The snapshot is captured when UIKit accepts the press and passed back only
/// if the recognizer completes it.
struct TVRemoteLeftPressMonitor<Snapshot>: UIViewRepresentable {
    let snapshotProvider: () -> Snapshot?
    let onRecognized: (Snapshot) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(snapshotProvider: snapshotProvider, onRecognized: onRecognized)
    }

    func makeUIView(context: Context) -> TVRemoteLeftPressMarkerView {
        let view = TVRemoteLeftPressMarkerView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        let coordinator = context.coordinator
        view.onWindowChange = { [weak coordinator] window in
            coordinator?.attach(to: window)
        }
        coordinator.attach(to: view.window)
        return view
    }

    func updateUIView(_ uiView: TVRemoteLeftPressMarkerView, context: Context) {
        context.coordinator.update(
            snapshotProvider: snapshotProvider,
            onRecognized: onRecognized
        )
        let coordinator = context.coordinator
        uiView.onWindowChange = { [weak coordinator] window in
            coordinator?.attach(to: window)
        }
        coordinator.attach(to: uiView.window)
    }

    static func dismantleUIView(_ uiView: TVRemoteLeftPressMarkerView, coordinator: Coordinator) {
        uiView.onWindowChange = nil
        coordinator.detach()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private var snapshotProvider: () -> Snapshot?
        private var onRecognized: (Snapshot) -> Void
        private weak var attachedWindow: UIWindow?
        private var leftPressRecognizer: UITapGestureRecognizer?
        private var target: TVRemoteLeftPressTarget?
        private var acceptedSnapshot: Snapshot?

        init(
            snapshotProvider: @escaping () -> Snapshot?,
            onRecognized: @escaping (Snapshot) -> Void
        ) {
            self.snapshotProvider = snapshotProvider
            self.onRecognized = onRecognized
        }

        func update(
            snapshotProvider: @escaping () -> Snapshot?,
            onRecognized: @escaping (Snapshot) -> Void
        ) {
            self.snapshotProvider = snapshotProvider
            self.onRecognized = onRecognized
        }

        func attach(to window: UIWindow?) {
            guard attachedWindow !== window || (window != nil && leftPressRecognizer == nil) else { return }
            detach()
            guard let window else { return }

            let target = TVRemoteLeftPressTarget()
            target.onRecognized = { [weak self] recognizer in
                self?.handleRecognizedPress(recognizer)
            }
            let recognizer = UITapGestureRecognizer(
                target: target,
                action: #selector(TVRemoteLeftPressTarget.recognized(_:))
            )
            recognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.leftArrow.rawValue)]
            recognizer.allowedTouchTypes = []
            recognizer.delaysTouchesBegan = true
            recognizer.delaysTouchesEnded = true
            recognizer.cancelsTouchesInView = true
            recognizer.delegate = self
            window.addGestureRecognizer(recognizer)
            self.attachedWindow = window
            self.leftPressRecognizer = recognizer
            self.target = target
        }

        func detach() {
            if let leftPressRecognizer {
                attachedWindow?.removeGestureRecognizer(leftPressRecognizer)
                leftPressRecognizer.delegate = nil
            }
            target?.onRecognized = nil
            target = nil
            leftPressRecognizer = nil
            attachedWindow = nil
            acceptedSnapshot = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
            guard gestureRecognizer === leftPressRecognizer,
                  press.type == .leftArrow,
                  let snapshot = snapshotProvider() else {
                acceptedSnapshot = nil
                return false
            }
            acceptedSnapshot = snapshot
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard gestureRecognizer === leftPressRecognizer,
                  otherGestureRecognizer !== leftPressRecognizer,
                  snapshotProvider() != nil else { return false }
            return true
        }

        private func handleRecognizedPress(_ recognizer: UITapGestureRecognizer) {
            guard recognizer === leftPressRecognizer,
                  let acceptedSnapshot else { return }
            self.acceptedSnapshot = nil
            onRecognized(acceptedSnapshot)
        }
    }
}

final class TVRemoteLeftPressMarkerView: UIView {
    var onWindowChange: ((UIWindow?) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?(window)
    }
}

private final class TVRemoteLeftPressTarget: NSObject {
    var onRecognized: ((UITapGestureRecognizer) -> Void)?

    @objc func recognized(_ recognizer: UITapGestureRecognizer) {
        onRecognized?(recognizer)
    }
}
#endif

enum TVHomeRestoreLeftNeighbor {
    enum RowLayout: Equatable {
        case horizontal
        case grid(columns: Int)
        case horizontalGrid(rows: Int)
    }

    static func predecessor(of currentKey: String, in keys: [String], layout: RowLayout) -> String? {
        guard let currentIndex = keys.firstIndex(of: currentKey), currentIndex > 0 else { return nil }
        switch layout {
        case .grid(let columns):
            guard columns > 0, currentIndex % columns != 0 else { return nil }
        case .horizontalGrid(let rows):
            guard rows > 0, currentIndex >= rows else { return nil }
            return keys[currentIndex - rows]
        case .horizontal:
            break
        }
        return keys[currentIndex - 1]
    }
}

private struct TVHomeRestoreLeftPressSnapshot {
    let sourceCardID: String
    let predecessorCardID: String
    let restoreGeneration: Int
    let fullScreenPresentationID: Int
    let visibleOverlayPresentationID: Int
    let browsePresentationGeneration: Int
    let focusMovedAwayGeneration: Int
}

private enum TVHomeProfileFocusTarget: Equatable {
    case card(key: String, sectionID: String, sectionIndex: Int)
    case gridHero

    var signature: String {
        switch self {
        case .card(let key, let sectionID, let sectionIndex):
            return "card|\(sectionID)|\(sectionIndex)|\(key)"
        case .gridHero:
            return "gridHero"
        }
    }
}

private struct TVHomeSettingsSnapshot: Equatable {
    let profileID: String?
    let amoled: Bool
    let bodyColor: String
    let homeCalendarToday: Bool
    let heroEnabled: Bool
    let fullscreenHeroBackdrop: Bool
    let focusedPosterBackdropEnabled: Bool
    let focusedPosterBackdropDelay: Int
    let fastNavigation: Bool
    let hideUnreleased: Bool
    let continueWatchingVisible: Bool
    let homeAddonCatalogsVisible: Bool
    let revealNextEpisodeSpoilers: Bool
    let continueWatchingSort: String
    let upNextFromFurthestEpisode: Bool
    let showUnairedNextUp: Bool
    let smoothFocus: Bool
    let homeLayout: String
    let useTopNavigation: Bool
    let gridRows: Int
    let gridItemsPerRow: Int
    let heroCatalogsData: Data
    let posterLabels: Bool
    let catalogAddonNames: Bool
    let landscapePosters: Bool
    let continueWatchingLandscape: Bool
    let tmdbEnabled: Bool
    let tmdbLanguage: String
    let tmdbFollowAppLanguage: Bool
    let tmdbUseArtwork: Bool
    let tmdbUseBasicInfo: Bool
    let tmdbApplyToHome: Bool
    let smbLocalRowEnabled: Bool
    let jellyfinLocalRowEnabled: Bool
    let plexLocalRowEnabled: Bool
    let nativeIPTVEnabled: Bool
    let showLiveTVHomeRow: Bool
    let catalogAutoRefreshInterval: String

    static func read(profileID: String?) -> Self {
        let defaults = ProfileSettings.store(for: profileID)
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            defaults.object(forKey: key) as? Bool ?? fallback
        }
        func string(_ key: String, _ fallback: String) -> String {
            defaults.string(forKey: key) ?? fallback
        }
        return Self(
            profileID: profileID,
            amoled: bool(SettingsKey.amoled, false),
            bodyColor: string(SettingsKey.bodyColor, SettingsBackground.charcoal.rawValue),
            homeCalendarToday: bool(SettingsKey.homeCalendarToday, true),
            heroEnabled: bool(SettingsKey.heroEnabled, true),
            fullscreenHeroBackdrop: bool(SettingsKey.fullscreenHeroBackdrop, true),
            focusedPosterBackdropEnabled: bool(SettingsKey.focusedPosterBackdropEnabled, true),
            focusedPosterBackdropDelay: defaults.object(forKey: SettingsKey.focusedPosterBackdropDelay) as? Int ?? 3,
            fastNavigation: bool(SettingsKey.fastNavigation, false),
            hideUnreleased: bool(SettingsKey.hideUnreleased, false),
            continueWatchingVisible: bool(SettingsKey.continueWatchingVisible, true),
            homeAddonCatalogsVisible: bool(SettingsKey.homeAddonCatalogsVisible, true),
            revealNextEpisodeSpoilers: bool(SettingsKey.revealNextEpisodeSpoilers, false),
            continueWatchingSort: string(SettingsKey.continueWatchingSort, "Default"),
            upNextFromFurthestEpisode: bool(SettingsKey.upNextFromFurthestEpisode, true),
            showUnairedNextUp: bool(SettingsKey.showUnairedNextUp, true),
            smoothFocus: bool(SettingsKey.smoothFocus, true),
            homeLayout: string(SettingsKey.homeLayout, "Modern"),
            useTopNavigation: bool(SettingsKey.useTopNavigation, false),
            gridRows: defaults.object(forKey: SettingsKey.gridRows) as? Int ?? TVHomeGridLayout.defaultRows,
            gridItemsPerRow: defaults.object(forKey: SettingsKey.gridItemsPerRow) as? Int ?? TVHomeGridLayout.defaultItemsPerRow,
            heroCatalogsData: defaults.data(forKey: SettingsKey.heroCatalogs) ?? Data(),
            posterLabels: bool(SettingsKey.posterLabels, false),
            catalogAddonNames: bool(SettingsKey.catalogAddonNames, true),
            landscapePosters: bool(SettingsKey.landscapePosters, false),
            continueWatchingLandscape: bool(SettingsKey.continueWatchingLandscape, false),
            tmdbEnabled: bool(SettingsKey.tmdbEnabled, false),
            tmdbLanguage: string(SettingsKey.tmdbLanguage, "en"),
            tmdbFollowAppLanguage: bool(SettingsKey.tmdbFollowAppLanguage, true),
            tmdbUseArtwork: bool(SettingsKey.tmdbUseArtwork, true),
            tmdbUseBasicInfo: bool(SettingsKey.tmdbUseBasicInfo, true),
            tmdbApplyToHome: bool(SettingsKey.tmdbApplyToHome, false),
            smbLocalRowEnabled: bool(SettingsKey.smbLocalRowEnabled, true),
            jellyfinLocalRowEnabled: bool(SettingsKey.jellyfinLocalRowEnabled, true),
            plexLocalRowEnabled: bool(SettingsKey.plexLocalRowEnabled, true),
            nativeIPTVEnabled: bool(SettingsKey.nativeIPTVEnabled, false),
            showLiveTVHomeRow: bool(SettingsKey.showLiveTVHomeRow, true),
            catalogAutoRefreshInterval: string(SettingsKey.catalogAutoRefreshInterval, "30 Minutes")
        )
    }
}

private final class TVHomeSettingsReadThrough {
    private var cached: TVHomeSettingsSnapshot?

    func snapshot(profileID: String?) -> TVHomeSettingsSnapshot {
        if let cached, cached.profileID == profileID { return cached }
        let snapshot = TVHomeSettingsSnapshot.read(profileID: profileID)
        cached = snapshot
        return snapshot
    }
}

private struct TVHomeSettingsObserver: View {
    let profileID: String?
    let onChange: (TVHomeSettingsSnapshot) -> Void
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.homeCalendarToday) private var homeCalendarToday = true
    @AppStorage(SettingsKey.heroEnabled) private var heroEnabled = true
    @AppStorage(SettingsKey.fullscreenHeroBackdrop) private var fullscreenHeroBackdrop = true
    @AppStorage(SettingsKey.focusedPosterBackdropEnabled) private var focusedPosterBackdropEnabled = true
    @AppStorage(SettingsKey.focusedPosterBackdropDelay) private var focusedPosterBackdropDelay = 3
    @AppStorage(SettingsKey.fastNavigation) private var fastNavigation = false
    @AppStorage(SettingsKey.hideUnreleased) private var hideUnreleased = false
    @AppStorage(SettingsKey.continueWatchingVisible) private var continueWatchingVisible = true
    @AppStorage(SettingsKey.homeAddonCatalogsVisible) private var homeAddonCatalogsVisible = true
    @AppStorage(SettingsKey.revealNextEpisodeSpoilers) private var revealNextEpisodeSpoilers = false
    @AppStorage(SettingsKey.continueWatchingSort) private var continueWatchingSort = "Default"
    @AppStorage(SettingsKey.upNextFromFurthestEpisode) private var upNextFromFurthestEpisode = true
    @AppStorage(SettingsKey.showUnairedNextUp) private var showUnairedNextUp = true
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = "Modern"
    @AppStorage(SettingsKey.useTopNavigation) private var useTopNavigation = false
    @AppStorage(SettingsKey.gridRows) private var gridRows = TVHomeGridLayout.defaultRows
    @AppStorage(SettingsKey.gridItemsPerRow) private var gridItemsPerRow = TVHomeGridLayout.defaultItemsPerRow
    @AppStorage(SettingsKey.heroCatalogs) private var heroCatalogsData = Data()
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.catalogAddonNames) private var catalogAddonNames = true
    @AppStorage(SettingsKey.landscapePosters) private var landscapePosters = false
    @AppStorage(SettingsKey.continueWatchingLandscape) private var continueWatchingLandscape = false
    @AppStorage(SettingsKey.tmdbEnabled) private var tmdbEnabled = false
    @AppStorage(SettingsKey.tmdbLanguage) private var tmdbLanguage = "en"
    @AppStorage(SettingsKey.tmdbFollowAppLanguage) private var tmdbFollowAppLanguage = true
    @AppStorage(SettingsKey.tmdbUseArtwork) private var tmdbUseArtwork = true
    @AppStorage(SettingsKey.tmdbUseBasicInfo) private var tmdbUseBasicInfo = true
    @AppStorage(SettingsKey.tmdbApplyToHome) private var tmdbApplyToHome = false
    @AppStorage(SettingsKey.smbLocalRowEnabled) private var smbLocalRowEnabled = true
    @AppStorage(SettingsKey.jellyfinLocalRowEnabled) private var jellyfinLocalRowEnabled = true
    @AppStorage(SettingsKey.plexLocalRowEnabled) private var plexLocalRowEnabled = true
    @AppStorage(SettingsKey.nativeIPTVEnabled) private var nativeIPTVEnabled = false
    @AppStorage(SettingsKey.showLiveTVHomeRow) private var showLiveTVHomeRow = true
    @AppStorage(SettingsKey.catalogAutoRefreshInterval) private var catalogAutoRefreshInterval = "30 Minutes"

    private var snapshot: TVHomeSettingsSnapshot {
        TVHomeSettingsSnapshot(
            profileID: profileID,
            amoled: amoled,
            bodyColor: bodyColor,
            homeCalendarToday: homeCalendarToday,
            heroEnabled: heroEnabled,
            fullscreenHeroBackdrop: fullscreenHeroBackdrop,
            focusedPosterBackdropEnabled: focusedPosterBackdropEnabled,
            focusedPosterBackdropDelay: focusedPosterBackdropDelay,
            fastNavigation: fastNavigation,
            hideUnreleased: hideUnreleased,
            continueWatchingVisible: continueWatchingVisible,
            homeAddonCatalogsVisible: homeAddonCatalogsVisible,
            revealNextEpisodeSpoilers: revealNextEpisodeSpoilers,
            continueWatchingSort: continueWatchingSort,
            upNextFromFurthestEpisode: upNextFromFurthestEpisode,
            showUnairedNextUp: showUnairedNextUp,
            smoothFocus: smoothFocus,
            homeLayout: homeLayout,
            useTopNavigation: useTopNavigation,
            gridRows: gridRows,
            gridItemsPerRow: gridItemsPerRow,
            heroCatalogsData: heroCatalogsData,
            posterLabels: posterLabels,
            catalogAddonNames: catalogAddonNames,
            landscapePosters: landscapePosters,
            continueWatchingLandscape: continueWatchingLandscape,
            tmdbEnabled: tmdbEnabled,
            tmdbLanguage: tmdbLanguage,
            tmdbFollowAppLanguage: tmdbFollowAppLanguage,
            tmdbUseArtwork: tmdbUseArtwork,
            tmdbUseBasicInfo: tmdbUseBasicInfo,
            tmdbApplyToHome: tmdbApplyToHome,
            smbLocalRowEnabled: smbLocalRowEnabled,
            jellyfinLocalRowEnabled: jellyfinLocalRowEnabled,
            plexLocalRowEnabled: plexLocalRowEnabled,
            nativeIPTVEnabled: nativeIPTVEnabled,
            showLiveTVHomeRow: showLiveTVHomeRow,
            catalogAutoRefreshInterval: catalogAutoRefreshInterval
        )
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: snapshot, initial: true) { _, value in onChange(value) }
    }
}

struct TVHomeView: View {
    /// How long a Home with missing catalogs waits before a return to Home loads it again.
    private static let partialHomeRetryInterval: TimeInterval = 60

    @ObservedObject var store: TVHomeStore
    let repository: CatalogRepository
    let isActive: Bool
    let isFullScreenOverlayPresented: Bool
    let isDetailsOrPlayerOverlayPresented: Bool
    let isVisibleCardMenuPresented: Bool
    var isExternalRetryFocusActive: Bool = false
    var isReturningFromSettings: Bool = false
    let detailsDidDisappearGeneration: UInt
    /// True while a freshly picked profile is being prepared. Keeps Home's own
    /// focus handoff coordinated with the root profile cover.
    var isProfileFocusPending: Bool = false
    var profileGateGeneration: UInt = 0
    var onProfileGateReadinessChange: (TVHomeContentIdentity, UInt, TVProfileGateReadiness) -> Void = { _, _, _ in }
    let contentIdentity: TVHomeContentIdentity
    let collectionsRevision: UInt
    var sessionNeedsReauthentication: Bool = false
    let onNavigateToDetails: (String, String) -> Void
    let onPlayTitle: (String, String) -> Void
    let onOpenCollectionFolder: (TVCollectionFolderItem, String) -> Void
    let onResumePlayback: (ContinueWatchingItem) -> Void
    var collectionHome: CollectionHomeModel? = nil
    var onNavigateToContinueWatchingDetails: ((String, String) -> Void)? = nil
    var onPlayContinueWatchingManually: ((ContinueWatchingItem) -> Void)? = nil
    var onStartContinueWatchingFromBeginning: ((ContinueWatchingItem) -> Void)? = nil
    var onRemoveFromContinueWatching: ((ContinueWatchingItem) -> Void)? = nil
    var onLongPressCard: ((NuvioMeta) -> Void)? = nil
    /// When set (collection folder overlay), a Menu/Back press dismisses the
    /// whole overlay instead of walking Home's internal back chain (return to
    /// row beginning / top). Nil for the main Home and the collection home tab,
    /// which keep Home's multi-step back behavior.
    var onCollectionExitCommand: (() -> Void)? = nil
    /// Terminal back for a collection tab: when Home's internal back chain is
    /// exhausted (`.exitToSidebar`), return to the Home tab instead of letting
    /// the press bubble to the app's exit guard. Nil for the main Home tab,
    /// which keeps the exit behavior.
    var onReturnToHome: (() -> Void)? = nil
    /// Raised instead of `onLongPressCard` for cards in the Continue Watching
    /// row, which carry resume actions the generic title menu has no use for.
    var onLongPressContinueWatching: ((ContinueWatchingItem) -> Void)? = nil
    /// Asks the account for fresh data when Nuvio Sync owns Continue Watching.
    /// That row is read from the local ledger, so nothing else here would ever
    /// notice a title deleted on another device.
    var onRequestAccountRefresh: (Bool) -> Void = { _ in }
    var onRequestReauth: () -> Void = {}
    /// Opens a card of the Today row on its episode.
    var onOpenCalendarEntry: ((CalendarEntry) -> Void)? = nil
    /// Opens or plays a channel tapped from the pinned Live TV Home row.
    var onOpenLiveTVHomeChannel: ((String) -> Void)? = nil

    @State private var observedHomeSettings: TVHomeSettingsSnapshot?
    @State private var homeSettingsReadThrough = TVHomeSettingsReadThrough()
    @AppStorage(SettingsKey.ambientMode) private var ambientModeEnabled = false
    @State private var ambientSlides: [AmbientModeOverlay.Slide] = []
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.cardAppearance) private var cardAppearance

    private var settingsProfileID: String? {
        let id = contentIdentity.profileId
        return id.isEmpty || id == "none" ? nil : id
    }

    private var homeSettings: TVHomeSettingsSnapshot {
        if let observedHomeSettings, observedHomeSettings.profileID == settingsProfileID {
            return observedHomeSettings
        }
        return homeSettingsReadThrough.snapshot(profileID: settingsProfileID)
    }

    private var amoled: Bool { homeSettings.amoled }
    private var bodyColor: String { homeSettings.bodyColor }
    private var homeCalendarToday: Bool { homeSettings.homeCalendarToday }
    private var heroEnabled: Bool { homeSettings.heroEnabled }
    private var fullscreenHeroBackdrop: Bool { homeSettings.fullscreenHeroBackdrop }
    private var focusedPosterBackdropEnabled: Bool { homeSettings.focusedPosterBackdropEnabled }
    private var focusedPosterBackdropDelay: Int { homeSettings.focusedPosterBackdropDelay }
    private var fastNavigation: Bool { homeSettings.fastNavigation }
    private var hideUnreleased: Bool { homeSettings.hideUnreleased }
    private var continueWatchingVisible: Bool { homeSettings.continueWatchingVisible }
    private var homeAddonCatalogsVisible: Bool { homeSettings.homeAddonCatalogsVisible }
    private var revealNextEpisodeSpoilers: Bool { homeSettings.revealNextEpisodeSpoilers }
    private var continueWatchingSort: String { homeSettings.continueWatchingSort }
    private var upNextFromFurthestEpisode: Bool { homeSettings.upNextFromFurthestEpisode }
    private var showUnairedNextUp: Bool { homeSettings.showUnairedNextUp }
    private var smoothFocus: Bool { homeSettings.smoothFocus }
    private var homeLayout: String { homeSettings.homeLayout }
    private var useTopNavigation: Bool { homeSettings.useTopNavigation }
    private var gridRows: Int { homeSettings.gridRows }
    private var gridItemsPerRow: Int { homeSettings.gridItemsPerRow }
    private var heroCatalogsData: Data { homeSettings.heroCatalogsData }
    private var posterLabels: Bool { homeSettings.posterLabels }
    private var catalogAddonNames: Bool { homeSettings.catalogAddonNames }
    private var landscapePosters: Bool { homeSettings.landscapePosters }
    private var continueWatchingLandscape: Bool { homeSettings.continueWatchingLandscape }
    private var tmdbEnabled: Bool { homeSettings.tmdbEnabled }
    private var tmdbLanguage: String { homeSettings.tmdbLanguage }
    private var tmdbFollowAppLanguage: Bool { homeSettings.tmdbFollowAppLanguage }
    private var tmdbUseArtwork: Bool { homeSettings.tmdbUseArtwork }
    private var tmdbUseBasicInfo: Bool { homeSettings.tmdbUseBasicInfo }
    private var tmdbApplyToHome: Bool { homeSettings.tmdbApplyToHome }
    private var smbLocalRowEnabled: Bool { homeSettings.smbLocalRowEnabled }
    private var jellyfinLocalRowEnabled: Bool { homeSettings.jellyfinLocalRowEnabled }
    private var plexLocalRowEnabled: Bool { homeSettings.plexLocalRowEnabled }
    private var nativeIPTVEnabled: Bool { homeSettings.nativeIPTVEnabled }
    private var showLiveTVHomeRow: Bool { homeSettings.showLiveTVHomeRow }
    private var catalogAutoRefreshInterval: String { homeSettings.catalogAutoRefreshInterval }

    private func receiveHomeSettings(_ snapshot: TVHomeSettingsSnapshot) {
        guard snapshot.profileID == settingsProfileID, observedHomeSettings != snapshot else { return }
        observedHomeSettings = snapshot
    }

    @State private var isBannerDismissed = false

    @State private var localTitlesSection: TVHomeSection?
    @State private var jellyfinSections: [TVHomeSection] = []
    @State private var plexSections: [TVHomeSection] = []
    @State private var iptvVODSections: [TVHomeSection] = []
    @State private var iptvLiveHomeSection: TVHomeSection? = nil
    @State private var isLoading = true
    @State private var profileGateFailedLoadIdentity: TVHomeContentIdentity?
    @State private var focusedMeta: NuvioMeta?
    /// Collection folder currently focused on Home. When set, the hero shows
    /// emoji + folder title instead of title poster meta/description.
    @State private var focusedCollectionFolder: TVCollectionFolderItem?
    /// Row the settled focus lives in; the hero only shows Continue Watching
    /// context (episode line, time left) for cards focused in that row.
    @State private var focusedSectionId: String?
    /// Today card whose hero metadata enrichment is in flight without a dedicated
    /// landscape backdrop yet; holds the previous backdrop instead of flashing a
    /// zoomed portrait poster until enrichment resolves.
    @State private var heroBackdropEnrichmentPendingMetaID: String?
    @State private var landscapeFocusedId: String?
    @State private var lastAccountRefreshRequestedAt: Date?
    @State private var focusWork = TVHomeFocusWork()
    @State private var rowScrollStore = TVHomeRowScrollStore()
    @State private var homeReloadTask: Task<Void, Never>?
    @State private var scheduledManualCatalogRefreshGeneration: UInt?
    @State private var scheduledSettingsReturnRefresh = false
    /// Add-on/catalog settings the last completed load actually read.
    @State private var lastLoadedInputSignature: String?
    @State private var handledManualRefreshGeneration: UInt = 0
    @State private var rawContinueWatchingItems: [ContinueWatchingItem] = []
    /// False until the selected remote progress source has answered once. Until
    /// then, with nothing to show, the row holds its place with loading cards.
    @State private var didRemoteContinueWatchingAnswer = false
    @State private var appliedContinueWatchingSort: String?
    @State private var continueWatching: [ContinueWatchingItem] = []
    @State private var upcomingItems: [ContinueWatchingItem] = []
    @State private var calendarToday = CalendarHomeToday()
    /// Derived once when Continue Watching changes. Recomputing these from the
    /// entire history inside `body` made every focus update scale with the
    /// number of loaded progress items.
    @State private var continueWatchingMetas: [NuvioMeta] = []
    @State private var upcomingMetas: [NuvioMeta] = []
    @State private var continueWatchingByMetaId: [String: ContinueWatchingItem] = [:]
    @State private var revealableNextEpisodeMetaIDs: Set<String> = []
    @State private var completedLedgerEpisodeKeysByContentID: [String: Set<String>] = [:]
    @State private var hasCachedCompletedLedgerEvidence = false
    @State private var continueWatchingOrigins: [String: CollectionOriginPresentation] = [:]
    @State private var continueWatchingIndexByMetaId: [String: Int] = [:]
    @State private var continueWatchingIDs: [String] = []
    @State private var displayedProgressSource: TraktWatchProgressSource?
    @State private var continueWatchingRefreshGeneration = 0
    @State private var continueWatchingRefreshTask: Task<Void, Never>?
    @State private var traktWatchedHistorySyncTask: Task<Void, Never>?
    @State private var pendingContinueWatchingRefreshAfterOverlay = false
    @State private var lastContinueWatchingRefreshedAt: Date = .distantPast
    @State private var pendingContinueWatchingDebounceTask: Task<Void, Never>?
    @State private var simklLoadingDebugInfo: String?
    @State private var simklLoadingTimeoutTask: Task<Void, Never>?
    @State private var simklLoadingStartedAt: Date?
    @State private var isLoadingMoreContinueWatching = false
    @State private var watchedTitleKeys: Set<String> = []
    @State private var errorMessage: String?
    @State private var didRequestInitialCardFocus = false
    @State private var didPrepareInitialFocusViewport = false
    @State private var preparedFocusLayout: String?
    @State private var pendingInitialFocusCardKey: String?
    /// Card to actively re-focus once the Details/Player overlay dismisses.
    /// Captured when the tab view gets disabled (overlay up), consumed when it
    /// is re-enabled. See `restoreOverlayFocus`.
    @State private var overlayRestoreCardID: String?
    /// Increments for every overlay presentation. Delayed focus callbacks from
    /// an older Details/Player return must never clear the next return's focus
    /// lock when the user opens the same card twice in quick succession.
    @State private var overlayRestoreGeneration = 0
    /// Visible overlays and full-screen overlays can overlap during dismissal.
    /// Track their restore attempts independently so one lifecycle cannot
    /// consume the other's dismissal signal.
    @State private var visibleOverlayPresentationID = 0
    @State private var visibleRestoreStartedForPresentationID: Int?
    @State private var fullScreenOverlayPresentationID = 0
    @State private var fullScreenRestoreStartedForPresentationID: Int?
    @State private var fullScreenRestoreIsDetailsOrPlayer = false
    @State private var detailsPlayerRestoreTargetCardID: String?
    @State private var detailsPlayerRestoreExpectedFocusCardID: String?
    @State private var detailsPlayerRestoreNativeFocusReachedTarget = false
    @State private var detailsPlayerRestoreNativeFocusLostTarget = false
    @State private var detailsPlayerRestoreGeneration: Int?
    @State private var detailsPlayerRestorePresentationID: Int?
    @Environment(\.isEnabled) private var isEnabled
    @State private var focusedRowIndex: Int = 0
    /// The row focus rested on last. Rows up to three away from it stay built, so a move up or
    /// down finds the rows it shows already there and the next one is built once the move has
    /// finished, not while it animates.
    @State private var settledRowIndex: Int = 0
    /// How far around the focused row Home builds its rows. Each time Home is built (another
    /// tab's return builds it anew), it starts with the focused row and the one below it, and
    /// widens to the usual window a step at a time: all of them at once, 5-7 rows and up to 146
    /// cards, held the switch back to Home up for 290-430 ms, and the four rows around focus
    /// (56 cards) still for 256-280 ms.
    @State private var rowBuildReach = 0
    /// The row at the top of the screen while tvOS fast-scrolls Home (see
    /// `handleSystemFastScroll`), built with the rows around it. Nil otherwise.
    @State private var systemScrollRowIndex: Int?
    @State private var browsingSection: TVHomeSection?
    @State private var browsePresentationGeneration = 0
    @State private var gridHeroIndex = 0
    @State private var didRequestInitialGridHeroFocus = false
    /// The Grid hero owns its own focus state, so `focusedCardID` goes nil while
    /// it is focused. Home still holds focus then, and arming the focus restore
    /// there would let `defaultFocus` reclaim focus the moment Menu tries to
    /// hand it to the sidebar.
    @State private var isGridHeroFocused = false
    @State private var nativeProfileFocusedCardKey: String?
    @State private var didNativeFocusGridHero = false
    /// Becomes true once any Home card or hero receives native focus (or Home
    /// yields to another tab/overlay), preventing startup sidebar handoff from
    /// ever fighting manual sidebar access later.
    @State private var hasReceivedNativeHomeFocusSinceLaunch = false
    @State private var gridHeroFocusRequestGeneration = 0
    /// Suppress the one focus/layout animation caused by returning to Home from
    /// another tab. Normal left/right focus animations remain enabled.
    @State private var suppressReturnFocusAnimations = false
    @State private var returnFocusAnimationGeneration = 0
    /// Fast-scroll tracking (matching Android DpadFastScrollModifier):
    /// suppresses intermediate card focus oscillations during continuous remote holding or rapid swiping.
    @State private var isFastScrolling = false
    @State private var handledMainHomePublicationRevision: UInt = 0
    @State private var scrollToTopGeneration = 0
    @State private var targetScrollToTopSectionId: String?
    @State private var viewportRestoreGeneration = 0

    private var activeFocusRestrictionCardID: String? {
        overlayRestoreCardID
    }

    /// The restore lock as one row sees it: the card focus is being put back on, when it is in
    /// this row. A row without it is locked out as a whole, from outside (`homeSectionRow`):
    /// handed the lock, every one of its cards changed, and returning to Home (from Details,
    /// Settings…) rebuilt every card of every row on screen each time the lock or the pause
    /// of focus animations switched, up to 146 cards and a 350 ms stall.
    private func rowFocusRestriction(_ sectionID: String) -> String? {
        guard let key = activeFocusRestrictionCardID, key.hasPrefix("\(sectionID)\u{1}") else { return nil }
        return key
    }

    /// The card Home puts focus on first, for the row it is in (nil for the others). Handed to
    /// every row, it rebuilt every card on screen each time it was set and cleared (on every
    /// return to Home's tab), though only that row uses it.
    private func rowInitialFocusCardKey(_ sectionID: String) -> String? {
        guard let key = initialFocusCardKey, key.hasPrefix("\(sectionID)\u{1}") else { return nil }
        return key
    }

    private func isRowLockedOut(_ sectionID: String) -> Bool {
        activeFocusRestrictionCardID != nil && rowFocusRestriction(sectionID) == nil
    }

    /// The pause of focus animations while focus comes back, for the row it comes back to
    /// (every row when Home can't tell which). The others can't take focus meanwhile.
    private func rowSuppressesReturnFocusAnimations(_ sectionID: String) -> Bool {
        guard suppressReturnFocusAnimations else { return false }
        guard let key = activeFocusRestrictionCardID ?? currentFocusedCardID ?? store.lastFocusedCardID else { return true }
        return key.hasPrefix("\(sectionID)\u{1}")
    }

    private var tmdbHomeSettingsKey: String {
        "\(tmdbEnabled)|\(tmdbLanguage)|\(tmdbFollowAppLanguage)|\(TmdbDetailsService.preferredLanguage)|\(tmdbUseArtwork)|\(tmdbUseBasicInfo)|\(tmdbApplyToHome)"
    }
    @FocusState private var isLoadingFocusActive: Bool
    @FocusState private var focusedCardID: String?
    /// Home asking a row to put focus on one of its cards.
    @State private var rowFocusRequest = TVHomeRowFocusRequest()

    /// Each row holds its cards' focus and Home only hears of it, so a move from card to card
    /// redraws that row, not all of Home: a change of `focusedCardID` redrew Home on every move,
    /// though its body doesn't read it. Grid View keeps Home's.
    private var usesRowFocus: Bool {
        homeLayout != "Grid View"
    }

    /// The card holding focus: what the rows reported, or (Grid View) Home's focus state.
    private var currentFocusedCardID: String? {
        usesRowFocus ? focusWork.rowFocusedCardID : focusedCardID
    }

    /// What the rows' cards bind their focus to: none, the rows' own, or (Grid View) Home's
    /// focus state.
    private var cardFocusBinding: FocusState<String?>.Binding? {
        usesRowFocus ? nil : $focusedCardID
    }

    /// Puts focus on `key` (nil: off the cards): by asking the row it is in, or (Grid View)
    /// through Home's focus state.
    private func setFocusedCardID(_ key: String?) {
        guard usesRowFocus else {
            focusedCardID = key
            return
        }
        guard let key, focusWork.rowFocusedCardID != key else { return }
        rowFocusRequest = TVHomeRowFocusRequest(cardKey: key, generation: rowFocusRequest.generation &+ 1)
    }

    /// Forces a fresh native focus request for `key` even when SwiftUI's focus
    /// state already holds `key` (for example, while the tvOS sidebar still
    /// owns UIKit focus on initial launch).
    private func forceSetFocusedCardID(_ key: String) {
        if usesRowFocus {
            rowFocusRequest = TVHomeRowFocusRequest(
                cardKey: key,
                generation: rowFocusRequest.generation &+ 1
            )
        } else if focusedCardID == key {
            focusedCardID = nil
            DispatchQueue.main.async {
                if focusedCardID == nil {
                    focusedCardID = key
                }
            }
        } else {
            focusedCardID = key
        }
    }

    /// A card's focus callback, where Home's focus state already says so (with the rows' focus,
    /// nothing to do: `noteRowCardFocus` has it).
    private func noteCardFocusEcho(_ key: String) {
        hasReceivedNativeHomeFocusSinceLaunch = true
        guard !usesRowFocus else { return }
        focusedCardID = key
    }

    /// A row's card took focus. Does what a change of Home's focus state did.
    private func noteRowCardFocus(_ key: String) {
        hasReceivedNativeHomeFocusSinceLaunch = true
        guard usesRowFocus else { return }
        focusWork.rowFocusBlurGeneration &+= 1
        let old = focusWork.rowFocusedCardID
        guard old != key else { return }
        focusWork.rowFocusedCardID = key
        if rowFocusRequest.cardKey == key {
            rowFocusRequest.cardKey = nil
        }
        handleFocusedCardIDChange(oldValue: old, newValue: key)
    }

    /// A row's card lost focus. Focus is off the cards only if no card took it by the
    /// next turn of the run loop (the two callbacks come in either order).
    private func noteRowCardBlur(_ key: String) {
        guard usesRowFocus, focusWork.rowFocusedCardID == key else { return }
        focusWork.rowFocusBlurGeneration &+= 1
        let generation = focusWork.rowFocusBlurGeneration
        DispatchQueue.main.async {
            guard focusWork.rowFocusBlurGeneration == generation, focusWork.rowFocusedCardID == key else { return }
            focusWork.rowFocusedCardID = nil
            handleFocusedCardIDChange(oldValue: key, newValue: nil)
        }
    }

    // Split out of `body` so the Swift 26.6 type-checker doesn't have to solve the
    // ZStack content plus all ~24 lifecycle modifiers as one expression (it times
    // out: "unable to type-check in reasonable time"). Behavior is identical: same
    // views, same modifiers, same order, just a `some View` boundary in the middle.
    @ViewBuilder private var homeBodyFirstHalf: some View {
        ZStack(alignment: .topLeading) {
            // Keep TVHomeView mounted in TabView across tab switches so that
            // tab transitions are instantaneous (0ms) and focus/scroll state is preserved.
            // 1 & 2. Crossfading Backdrop + readability gradient scrims
            HomeHeroBackdropView(
                url: showsLoading
                    ? collectionLoadingBackdropURL
                    : (homeLayout == "Grid View" ? nil : homeBackdropURL),
                alignment: focusedCollectionFolder != nil ? .topTrailing : .center,
                fullscreenHeroBackdrop: fullscreenHeroBackdrop,
                homeLayout: homeLayout,
                amoled: amoled,
                bodyColor: bodyColor
            )
            .equatable()

            // 3. Scrollable catalog rows overlay, with pinned Hero at the top
            VStack(alignment: .leading, spacing: 0) {
                if showsLoading {
                    TVLoadingView()
                        .overlay {
                            Color.clear
                                .frame(width: 1, height: 1)
                                .focusable(true)
                                .focused($isLoadingFocusActive)
                        }
                        // Match Settings: make the content a focus section with
                        // an explicit default target during the initial focus
                        // pass. The async write below remains a fallback.
                        .focusSection()
                        .defaultFocusIfAvailable($isLoadingFocusActive, enabled: !useTopNavigation, priority: .userInitiated)
                        .onAppear {
                            if !useTopNavigation {
                                requestLoadingFocus()
                            }
                        }
                } else if let errorMessage, profileGateStartupFocusTarget == nil {
                    TVErrorView(message: errorMessage) {
                        homeReloadTask?.cancel()
                        homeReloadTask = Task { @MainActor in
                            await loadWithAutomaticRetry(for: contentIdentity)
                        }
                    }
                } else {
                    // Header Hero Meta block (static, outside the rows). Folder
                    // focus swaps poster meta for emoji + folder title (browse-style).
                    if heroEnabled && homeLayout != "Grid View" {
                        if let folder = focusedCollectionFolder {
                            TVCollectionFolderHeroView(folder: folder)
                                .equatable()
                        } else if let heroMeta = visibleFocusedMeta ?? visibleHero {
                            TVHeroView(
                                meta: heroMeta,
                                continueItem: heroContinueItem(for: heroMeta),
                                continueIsNextEpisodeSpoilerRevealable:
                                    (focusedSectionId == TVHomeSection.continueWatchingId
                                        || focusedSectionId == TVHomeSection.upcomingId)
                                    && revealableNextEpisodeMetaIDs.contains(heroMeta.id)
                            ) {
                                navigateToDetailsFromHome(id: heroMeta.id, type: heroMeta.type)
                            }
                            .equatable()
                        } else if let collectionFolder = collectionHome?.destination.folder {
                            TVCollectionFolderHeroView(folder: collectionFolder)
                                .equatable()
                        }
                    }
                    
                    // Android uses a LazyColumn of LazyRows: only viewport rows
                    // and cards own render work. Keep the vertical Home strip
                    // lazy as well; rows retain their horizontal position in
                    // `rowScrollStore` while focused-row shells preserve focus.
                    GeometryReader { proxy in
                        let sections = visibleSections
                        let horizontalEdgeInset = max(
                            0,
                            (UIScreen.main.bounds.width - proxy.size.width) / 2
                        )
                        if homeLayout == "Grid View" {
                            // Grid Home has no row strip to hold open, so a
                            // skeleton there would just be an empty heading.
                            // This proxy is laid out inside the horizontal safe
                            // area, so hand the grid the inset it has to cancel
                            // out for a hero that reaches the screen edges.
                            homeGrid(
                                sections: sections.filter { !$0.isLoadingPlaceholder },
                                heroBleed: horizontalEdgeInset
                            )
                        } else {
                            let sharedLoadingRowID: String? = {
                                guard isActive, !isFullScreenOverlayPresented, browsingSection == nil, scenePhase == .active else { return nil }
                                var closest: (index: Int, id: String)?
                                for (index, section) in sections.enumerated()
                                where section.isLoadingPlaceholder && isHomeRowMaterialized(at: index, id: section.id) {
                                    if section.id == focusedSectionId { return section.id }
                                    if let closestRow = closest {
                                        guard abs(index - focusedRowIndex) < abs(closestRow.index - focusedRowIndex) else { continue }
                                        closest = (index, section.id)
                                    } else {
                                        closest = (index, section.id)
                                    }
                                }
                                guard let closest, abs(closest.index - focusedRowIndex) <= 2 else { return nil }
                                return closest.id
                            }()
                            // Keep row shells mounted for native tvOS Up/Down focus.
                            // The focused row ±2 window limits real card/artwork work.
                            ScrollViewReader { verticalScrollProxy in
                                ScrollView(.vertical, showsIndicators: false) {
                                    VStack(alignment: .leading, spacing: TVHomeLayout.sectionSpacing) {
                                        if sessionNeedsReauthentication && !isBannerDismissed {
                                            TVReauthBannerView(
                                                onSignIn: onRequestReauth,
                                                onDismiss: {
                                                    withAnimation(.easeInOut(duration: 0.2)) {
                                                        isBannerDismissed = true
                                                    }
                                                }
                                            )
                                            .padding(.horizontal, horizontalEdgeInset)
                                        }

                                        ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                                            // A row this run built stays until focus rests (see
                                            // `rowsBuiltDuringRun`); the eight-row bound keeps a long run
                                            // from holding every row it passed.
                                            let isNearFocusedRow = isHomeRowMaterialized(at: index, id: section.id)
                                            if isNearFocusedRow {
                                                let _ = focusWork.rowsBuiltDuringRun.insert(section.id)
                                                homeSectionRow(
                                                    index: index,
                                                    section: section,
                                                    horizontalEdgeInset: horizontalEdgeInset,
                                                    verticalScrollProxy: verticalScrollProxy,
                                                    showsSharedLoadingSpinner: sharedLoadingRowID == section.id
                                                )
                                                .onGeometryChange(for: CGRect.self) { proxy in
                                                    proxy.frame(in: .named(TVHomeVerticalScroll.space))
                                                } action: { frame in
                                                    if frame.height > 0 {
                                                        focusWork.rowHeights[section.id] = frame.height
                                                    }
                                                    focusWork.rowTops[section.id] = frame.minY
                                                }
                                            } else {
                                                Color.clear
                                                    .frame(
                                                        height: focusWork.rowHeights[section.id]
                                                            ?? estimatedHeight(for: section),
                                                        alignment: .topLeading
                                                    )
                                                    .id(section.id)
                                                    .accessibilityHidden(true)
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, TVHomeLayout.rowsTopPadding)
                                    .padding(.bottom, 80)
                                    // The scroll content's own space (this is its first view), where
                                    // each row's top is read for `moveHome`.
                                    .coordinateSpace(.named(TVHomeVerticalScroll.space))
                                    .task(id: focusedRowIndex) {
                                        let row = focusedRowIndex
                                        // Past the vertical scroll's spring (0.28 s).
                                        try? await Task.sleep(nanoseconds: 380_000_000)
                                        guard !Task.isCancelled, row == focusedRowIndex else { return }
                                        // Focus rests: the rows the run kept go with the redraw below
                                        // (or the next one, when focus came back to the row it left).
                                        focusWork.rowsBuiltDuringRun.removeAll()
                                        guard isActive, !isFullScreenOverlayPresented else { return }
                                        var transaction = Transaction(animation: nil)
                                        transaction.disablesAnimations = true
                                        withTransaction(transaction) {
                                            if settledRowIndex != row {
                                                settledRowIndex = row
                                            }
                                            // Sync SwiftUI's ScrollViewProxy with the settled row so
                                            // HostingScrollView does not revert to an older offset after
                                            // moveHome on tab or overlay transitions.
                                            if let focusedSectionId,
                                               row > 0 || !(sessionNeedsReauthentication && !isBannerDismissed) {
                                                focusWork.verticalScrollBox.releaseHold()
                                                verticalScrollProxy.scrollTo(focusedSectionId, anchor: .top)
                                            }
                                        }
                                    }
                                    .onChange(of: rowBuildReach) { _, reach in
                                        guard reach > 0,
                                              isActive,
                                              !isFullScreenOverlayPresented,
                                              focusedRowIndex > 0,
                                              !focusWork.verticalScrollBox.isHolding,
                                              let focusedSectionId else { return }
                                        scrollViewportImmediately(
                                            proxy: verticalScrollProxy,
                                            sectionID: focusedSectionId,
                                            anchor: .top
                                        )
                                    }
                                    #if os(tvOS)
                                    // Place the configurator inside the scroll content so its
                                    // ancestor is the UIScrollView that owns the row offset.
                                    .background(
                                        TVScrollViewFocusConfigurator(
                                            isActive: isActive,
                                            isEnabled: isEnabled,
                                            scrollBox: focusWork.verticalScrollBox,
                                            onSystemFastScroll: { handleSystemFastScroll($0) },
                                            onReattachToWindow: {
                                                DispatchQueue.main.async {
                                                    guard isActive,
                                                          !isFullScreenOverlayPresented,
                                                          focusedRowIndex > 0 || store.lastFocusedCardID != nil else { return }
                                                    didPrepareInitialFocusViewport = false
                                                    viewportRestoreGeneration &+= 1
                                                }
                                            }
                                        )
                                    )
                                    .background(TVTopBarScrollLink(enabled: useTopNavigation && isActive))
                                    #endif
                                    .onAppear {
                                        prepareInitialFocusViewport(
                                            for: sections,
                                            using: verticalScrollProxy
                                        )
                                    }
                                    .onChange(of: initialFocusContentSignature) { _, _ in
                                        prepareInitialFocusViewport(
                                            for: sections,
                                            using: verticalScrollProxy
                                        )
                                    }
                                    .onChange(of: viewportRestoreGeneration) { _, _ in
                                        guard isActive else { return }
                                        prepareInitialFocusViewport(
                                            for: sections,
                                            using: verticalScrollProxy
                                        )
                                    }
                                    .task(id: profileGateFocusRequestSignature) {
                                        await maintainProfileGateFocus(
                                            for: sections,
                                            using: verticalScrollProxy
                                        )
                                    }
                                    .onChange(of: scrollToTopGeneration) { _, _ in
                                        let animation = (isFastScrolling || fastNavigation)
                                            ? TVHomeLayout.fastVerticalScrollAnimation
                                            : TVHomeLayout.verticalScrollAnimation
                                        let targetId = targetScrollToTopSectionId ?? firstFocusableSectionId
                                        if let targetId, moveHome(to: targetId, fast: isFastScrolling || fastNavigation) {
                                            return
                                        }
                                        focusWork.verticalScrollBox.releaseHold()
                                        withAnimation(animation) {
                                            if let targetId {
                                                verticalScrollProxy.scrollTo(targetId, anchor: .top)
                                            }
                                        }
                                    }
                                    .onChange(of: overlayRestoreGeneration) { _, generation in
                                        guard let target = overlayRestoreCardID,
                                              isActive,
                                              !isFullScreenOverlayPresented,
                                              let sectionID = visibleSections
                                                .filter({ target.hasPrefix("\($0.id)\u{1}") })
                                                .max(by: { $0.id.count < $1.id.count })?.id
                                        else { return }
                                        scrollViewportImmediately(
                                            proxy: verticalScrollProxy,
                                            sectionID: sectionID,
                                            anchor: .top
                                        )
                                        DispatchQueue.main.async {
                                            guard overlayRestoreGeneration == generation,
                                                  isActive,
                                                  !isFullScreenOverlayPresented,
                                                  visibleSections.contains(where: { $0.id == sectionID })
                                            else { return }
                                            scrollViewportImmediately(
                                                proxy: verticalScrollProxy,
                                                sectionID: sectionID,
                                                anchor: .top
                                            )
                                        }
                                    }

                                    // The final row otherwise hits the
                                    // ScrollView's bottom limit before it can
                                    // reach the same fixed position as the
                                    // preceding rows. Keep a full viewport of
                                    // non-focusable runway, plus the 24pt
                                    // design inset, after the last catalog.
                                    Color.clear
                                        .frame(height: proxy.size.height + TVHomeLayout.finalRowScrollRunway)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .focusSection()
                    .defaultFocusIfAvailable($focusedCardID, initialDefaultFocusCardID)
                }
            }
            // Ignore the bottom safe-area inset too, so the scrolling rows window
            // runs to the screen's bottom edge instead of stopping short and
            // leaving a black bar below the lowest visible row.
            .ignoresSafeArea(.container, edges: [.top, .bottom])

            if let report = simklLoadingDebugInfo, !report.isEmpty {
                SimklHomeLoadingDebugReport(report: report)
                    .frame(maxWidth: 920)
                    .padding(.horizontal, 48)
                    .padding(.top, 48)
                    .zIndex(20)
                    .allowsHitTesting(false)
            }
        }
        .task(id: "\(contentIdentity.profileId):\(contentIdentity.catalogRevision):\(tmdbHomeSettingsKey):\(homeLayout == "Grid View"): \(collectionHome == nil || isActive)") {
            guard collectionHome == nil || isActive else { return }
            if collectionHome == nil {
                isLoading = store.mainCatalogIsLoading
                errorMessage = store.mainCatalogErrorMessage
                handleMainHomePublication()
            }
            focusWork.heroEnrichmentTask?.cancel()
            focusWork.enrichedHeroMetadata.removeAll()
            let identity = contentIdentity
            if collectionHome == nil, store.manualCatalogRefreshGeneration > store.handledManualCatalogRefreshGeneration {
                if store.manualCatalogRefreshProfileID == settingsProfileID {
                    guard isActive else { isLoading = false; return }
                    if schedulePendingManualCatalogRefresh() {
                        await homeReloadTask?.value
                    }
                    return
                }
                store.markManualCatalogRefreshHandled(store.manualCatalogRefreshGeneration)
            }
            let currentInputSignature = repository.homeCatalogInputSignature
            let currentLoadKey = TVHomeMainCatalogLoadKey(
                identity: identity,
                catalogInputSignature: currentInputSignature,
                tmdbSettingsKey: tmdbHomeSettingsKey,
                isGridLayout: homeLayout == "Grid View"
            )
            if collectionHome == nil, store.isLoaded(for: identity) {
                lastLoadedInputSignature = store.loadedCatalogInputSignature
            }
            if collectionHome == nil, isReturningFromSettings, isActive, !isFullScreenOverlayPresented {
                if store.isLoaded(for: currentLoadKey) {
                    lastLoadedInputSignature = currentInputSignature
                    isLoading = false
                    return
                }
            }
            let isLoaded = collectionHome == nil ? store.isLoaded(for: currentLoadKey) : store.isLoaded(for: contentIdentity)
            let inputsChanged = currentInputSignature != lastLoadedInputSignature
            await loadWithAutomaticRetry(for: identity, forceReload: !isLoaded || inputsChanged)
            guard !Task.isCancelled, identity == contentIdentity else { return }
            if !isLoaded, collectionHome == nil {
                // Add-on metadata providers are configured by the time Home has
                // loaded, so this is the pass that recovers titles an earlier sync
                // could not resolve. Mirrors the phone's
                // `retryMetadataResolutionWhenAddonMetaProvidersReady`.
                ContinueWatchingBuilder.scheduleRebuild(reason: "home loaded")
                await ContinueWatchingStore.refreshMissingEpisodeDetails()
            }
        }
        .task(id: "\(contentIdentity.profileId):\(collectionsRevision)") {
            await refreshCollectionSections(for: contentIdentity)
        }
        .task(id: "\(contentIdentity.profileId):smbLocalTitles:\(smbLocalRowEnabled)") {
            await loadLocalTitlesSection()
        }
        .onReceive(NotificationCenter.default.publisher(for: SMBLibraryIndex.changedNotification).receive(on: RunLoop.main)) { _ in
            guard isActive && !isFullScreenOverlayPresented else { return }
            Task { await loadLocalTitlesSection() }
        }
        .task(id: "\(contentIdentity.profileId):jellyfinTitles:\(jellyfinLocalRowEnabled)") {
            await loadJellyfinSection()
        }
        .onReceive(NotificationCenter.default.publisher(for: JellyfinLibraryIndex.changedNotification).receive(on: RunLoop.main)) { _ in
            guard isActive && !isFullScreenOverlayPresented else { return }
            Task { await loadJellyfinSection() }
        }
        .task(id: "\(contentIdentity.profileId):plexTitles:\(plexLocalRowEnabled)") {
            await loadPlexSections()
        }
        .onReceive(NotificationCenter.default.publisher(for: PlexLibraryIndex.changedNotification).receive(on: RunLoop.main)) { _ in
            guard isActive && !isFullScreenOverlayPresented else { return }
            Task { await loadPlexSections() }
        }
        .onReceive(NotificationCenter.default.publisher(for: PlexCollectionStore.changedNotification).receive(on: RunLoop.main)) { _ in
            guard collectionHome == nil else { return }
            store.refreshPlexCollectionSections()
        }
        .onReceive(NotificationCenter.default.publisher(for: PlexServerStore.changedNotification).receive(on: RunLoop.main)) { _ in
            guard collectionHome == nil else { return }
            store.refreshPlexCollectionSections()
        }
        .task(id: "\(contentIdentity.profileId):\(nativeIPTVEnabled):\(showLiveTVHomeRow):iptvVOD") {
            await loadIPTVVODSections(triggerSync: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: IPTVVODLibraryIndex.changedNotification).receive(on: RunLoop.main)) { _ in
            guard isActive && !isFullScreenOverlayPresented else { return }
            Task { await loadIPTVVODSections(triggerSync: false) }
        }
        .task(id: "\(contentIdentity.profileId):\(nativeIPTVEnabled):\(showLiveTVHomeRow):iptvLiveHome") {
            loadIPTVLiveHomeSection()
        }
        .onReceive(NotificationCenter.default.publisher(for: IPTVHomeLiveSnapshotStore.changedNotification).receive(on: RunLoop.main)) { _ in
            guard isActive && !isFullScreenOverlayPresented else { return }
            loadIPTVLiveHomeSection()
        }
        .onReceive(NotificationCenter.default.publisher(for: PlexLibraryIndex.watchStateChangedNotification).receive(on: RunLoop.main)) { _ in
            // Progress on Plex (here or in another Plex app) moves, adds, or
            // retires Continue Watching cards.
            guard collectionHome == nil, isActive, !isFullScreenOverlayPresented else { return }
            setContinueWatching(rawContinueWatchingItems)
            writeDisplayedContinueWatchingToTopShelf()
        }
        .modifier(CalendarTodayHomeFeed(
            enabled: homeCalendarToday && collectionHome == nil,
            homeReady: store.hasLoaded,
            isActive: isActive && !isFullScreenOverlayPresented,
            row: $calendarToday
        ))
        .onAppear {
#if NUVIO_SIDEBAR_WATCHDOG
            let operation = TVHomeDebugTrace.beginHomeOperation("home.lifecycle.appear")
            defer { TVHomeDebugTrace.endHomeOperation(operation) }
#endif
            TVHomeDebugTrace.startWatchdogIfNeeded()
            if collectionHome == nil, store.isLoaded(for: contentIdentity) {
                lastLoadedInputSignature = store.loadedCatalogInputSignature
            }
            reportProfileGateReadiness()
            // A TabView may recreate Home instead of keeping it mounted. Arm
            // before its saved focus is restored so the first layout pass is
            // already non-animated.
            if isActive {
                if !useTopNavigation {
                    if let lastFocused = store.lastFocusedCardID {
                        armReturnFocusAnimationSuppression()
                        pendingInitialFocusCardKey = lastFocused
                        didRequestInitialCardFocus = false
                        didPrepareInitialFocusViewport = false
                        restoreFocusState(for: lastFocused)
                        if currentFocusedCardID != lastFocused {
                            setFocusedCardID(lastFocused)
                        }
                    } else if currentFocusedCardID == nil, let defaultFocus = initialDefaultFocusCardID {
                        setFocusedCardID(defaultFocus)
                    }
                }
            }
            // Classic was never a distinct layout; collapse legacy values to Modern.
            if homeLayout == "Classic" {
                ProfileSettings.store(for: settingsProfileID).set("Modern", forKey: SettingsKey.homeLayout)
            }
            armStartupGracePeriodIfNeeded()
            refreshContinueWatching()
            refreshWatchedTitles()
            scheduleContinueWatchingRefresh()
            scheduleTraktWatchedHistorySync()
            if collectionHome == nil {
                store.refreshPlexCollectionSections()
                if isActive {
                    PlexSessionManager.shared.syncDueCollections()
                }
            }
        }
        // Home stays mounted behind Details/Player, so `onAppear` no longer
        // fires on return. Refresh the Continue Watching row whenever the store
        // changes (progress saved during playback, item finished/removed).
        .onReceive(NotificationCenter.default.publisher(for: ContinueWatchingStore.changedNotification)
            .debounce(for: .milliseconds(30), scheduler: RunLoop.main)) { _ in
            guard collectionHome == nil else { return }
            guard isActive else { return }
            if isFullScreenOverlayPresented {
                pendingContinueWatchingRefreshAfterOverlay = true
                return
            }
            refreshContinueWatching()
        }
        // A removal has to leave the row immediately, including under Trakt/Simkl
        // where the displayed list belongs to the provider and only changes on
        // the next fetch.
        .onReceive(NotificationCenter.default.publisher(for: ContinueWatchingDismissStore.changedNotification).receive(on: RunLoop.main)) { _ in
            guard collectionHome == nil else { return }
            guard isActive && !isFullScreenOverlayPresented else { return }
            let all = continueWatching + upcomingItems
            let remaining = all.filter { !ContinueWatchingDismissStore.isDismissed($0) }
            if remaining.count != all.count {
                setContinueWatching(remaining)
                // A dismissed Plex card leaves no stored change behind to
                // rewrite the shelf.
                writeDisplayedContinueWatchingToTopShelf()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: CollectionPlaybackOriginStore.changedNotification)
            .merge(with: NotificationCenter.default.publisher(for: CollectionsStore.changedNotification))
            .receive(on: RunLoop.main)) { _ in
            guard collectionHome == nil else { return }
            scheduleContinueWatchingOriginsRefresh(rawContinueWatchingItems)
        }
        .onReceive(NotificationCenter.default.publisher(for: TraktAuthStore.changedNotification)
            .merge(with: NotificationCenter.default.publisher(for: SimklAuthStore.changedNotification))
            .merge(with: NotificationCenter.default.publisher(for: MdbListAuthStore.changedNotification))
            .merge(with: NotificationCenter.default.publisher(for: WeTrakrAuthStore.changedNotification))
            .receive(on: RunLoop.main)) { _ in
            // A saved row belongs to the account that was signed in.
            RemoteContinueWatchingRowCache.removeAll()
        }
        .onReceive(NotificationCenter.default.publisher(for: TraktAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
            guard isActive && !isFullScreenOverlayPresented else { return }
            scheduleContinueWatchingRefresh()
            scheduleTraktWatchedHistorySync()
        }
        .onReceive(NotificationCenter.default.publisher(for: TraktSettingsStore.continueWatchingChangedNotification).receive(on: RunLoop.main)) { _ in
            guard collectionHome == nil else { return }
            guard isActive else { return }
            if isFullScreenOverlayPresented {
                pendingContinueWatchingRefreshAfterOverlay = true
                return
            }
            scheduleContinueWatchingRefresh()
            scheduleTraktWatchedHistorySync()
        }
        // TabView can keep Home mounted while Settings is selected, so returning
        // to Home does not reliably produce another onAppear.
        .onChange(of: isActive) { oldActive, active in
#if NUVIO_SIDEBAR_WATCHDOG
            let operation = TVHomeDebugTrace.beginHomeOperation(active ? "home.lifecycle.activate" : "home.lifecycle.deactivate")
            defer { TVHomeDebugTrace.endHomeOperation(operation) }
#endif
            TVHomeDebugTrace.log(
                "home.isActive changed from \(oldActive) to \(active) "
                    + "(focusedCardID=\(currentFocusedCardID ?? "nil"), "
                    + "storeLastFocused=\(store.lastFocusedCardID ?? "nil"), "
                    + "pendingInitial=\(pendingInitialFocusCardKey ?? "nil"), "
                    + "suppressAnimations=\(suppressReturnFocusAnimations))"
            )
            if active {
                // A tab switch can toggle the environment's `isEnabled`.
                // That is not a visible overlay dismissal, so neutralize any
                // pending visible-overlay restore and discard any focus lock
                // or deferred overlay prep captured across the tab switch.
                visibleRestoreStartedForPresentationID = visibleOverlayPresentationID
                if !isFullScreenOverlayPresented {
                    focusWork.defersOverlayPreparation = false
                    focusWork.pendingOverlayRestoreCardID = nil
                    focusWork.overlayOpenedFromGridHero = false
                }
                if overlayRestoreCardID != nil {
                    overlayRestoreGeneration &+= 1
                    overlayRestoreCardID = nil
                    focusWork.acknowledgedNativeOverlayFocusCardID = nil
                }
                // Usually armed while leaving Home. Re-arm here as a fallback
                // for TabView implementations that recreate the selected tab.
                if !suppressReturnFocusAnimations {
                    armReturnFocusAnimationSuppression()
                }
                didPrepareInitialFocusViewport = false
                if !useTopNavigation {
                    if let lastFocused = store.lastFocusedCardID {
                        pendingInitialFocusCardKey = lastFocused
                        didRequestInitialCardFocus = false
                        restoreFocusState(for: lastFocused)
                        if currentFocusedCardID != lastFocused {
                            setFocusedCardID(lastFocused)
                        }
                    }
                }
                viewportRestoreGeneration &+= 1
                // Only drop suppression immediately when no restore is pending
                // (focus is already correct). While a restore target is pending
                // — e.g. returning from a browsing collection tab — keep motion
                // suppressed until the restored card/scroll settle, so the
                // return is instantaneous instead of animating into place. The
                // 0.35s fallback below releases it if the restore misfires.
                if currentFocusedCardID != nil, pendingInitialFocusCardKey == nil {
                    releaseReturnFocusAnimationSuppression()
                }
                // Ensure animation suppression and pending focus target are guaranteed to release
                // within 0.35s even if focus restoration takes an unexpected path or lands on a different card.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    guard self.isActive else { return }
                    if let pending = self.pendingInitialFocusCardKey {
                        TVHomeDebugTrace.log("home.isActive fallback timer clearing pendingInitialFocusCardKey=\(pending)")
                        self.pendingInitialFocusCardKey = nil
                    }
                    if self.suppressReturnFocusAnimations {
                        TVHomeDebugTrace.log("home.isActive fallback timer releasing animation suppression")
                        self.releaseReturnFocusAnimationSuppression()
                    }
                }
                if usesRemoteProgress {
                    scheduleContinueWatchingRefresh()
                } else {
                    refreshContinueWatching()
                }
                if collectionHome == nil {
                    store.refreshPlexCollectionSections()
                    PlexSessionManager.shared.syncDueCollections()
                }
                #if DEBUG
                logRowWindow("home became active")
                #endif
            } else {
                collectionHome?.cancel()
                // Details and Player leave Home selected; a real tab change
                // must never carry their one-card restoration lock or pending
                // visible-overlay state back Home.
                visibleRestoreStartedForPresentationID = visibleOverlayPresentationID
                focusWork.defersOverlayPreparation = false
                focusWork.pendingOverlayRestoreCardID = nil
                focusWork.overlayOpenedFromGridHero = false
                overlayRestoreGeneration &+= 1
                overlayRestoreCardID = nil
                focusWork.acknowledgedNativeOverlayFocusCardID = nil
                clearDetailsPlayerReturnRestore()
                fullScreenRestoreIsDetailsOrPlayer = false
                // Screen-scoped work cancellation.
                continueWatchingRefreshTask?.cancel()
                continueWatchingRefreshTask = nil
                pendingContinueWatchingDebounceTask?.cancel()
                pendingContinueWatchingDebounceTask = nil
                continueWatchingRefreshGeneration &+= 1
                if !continueWatching.isEmpty {
                    didRemoteContinueWatchingAnswer = true
                }
            }
        }
    }

    @ViewBuilder private var homeBodySecondHalf: some View {
        homeBodyFirstHalf
        #if os(tvOS)
        .background {
            TVRemoteLeftPressMonitor<TVHomeRestoreLeftPressSnapshot>(
                snapshotProvider: { overlayRestoreLeftPressSnapshot() },
                onRecognized: handleOverlayRestoreLeftPress
            )
        }
        #endif
        .onChange(of: continueWatchingSort) { _, _ in
            if !rawContinueWatchingItems.isEmpty {
                setContinueWatching(rawContinueWatchingItems)
            }
            if usesRemoteProgress {
                scheduleContinueWatchingRefresh()
            } else {
                refreshContinueWatching()
            }
        }
        .onChange(of: homeAddonCatalogsVisible) { _, isOn in
            // The hero may still hold a title from a catalog row that just left Home.
            if !isOn, collectionHome == nil { focusedMeta = nil }
        }
        .onChange(of: hideUnreleased) { _, _ in
            if usesRemoteProgress {
                scheduleContinueWatchingRefresh()
            } else {
                refreshContinueWatching()
            }
        }
        .onChange(of: showUnairedNextUp) { _, _ in
            guard collectionHome == nil else { return }
            // Local Next Up cards are derived from the episode guide, so the
            // preference must rebuild that row rather than merely re-sort the
            // already materialized cards. Remote rows need a fresh fetch because
            // previously hidden upcoming cards are no longer in view state.
            if usesRemoteProgress {
                if !showUnairedNextUp, !rawContinueWatchingItems.isEmpty {
                    let filtered = rawContinueWatchingItems.filter(shouldDisplayContinueWatchingItem)
                    setContinueWatching(filtered)
                }
                scheduleContinueWatchingRefresh()
            } else {
                ContinueWatchingBuilder.scheduleRebuild(reason: "unaired preference changed", delayMs: 0)
            }
        }
        .onChange(of: upNextFromFurthestEpisode) { _, _ in
            guard collectionHome == nil else { return }
            if usesRemoteProgress {
                scheduleContinueWatchingRefresh()
            } else {
                ContinueWatchingBuilder.scheduleRebuild(reason: "up next episode preference changed", delayMs: 0)
            }
        }
        .onChange(of: revealNextEpisodeSpoilers) { _, _ in
            scheduleNextEpisodeSpoilerEligibilityRefresh(
                for: Array(continueWatchingByMetaId.values),
                force: true
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: WatchedStore.changedNotification).receive(on: RunLoop.main)) { _ in
            if collectionHome != nil {
                refreshWatchedTitles()
                return
            }
            scheduleNextEpisodeSpoilerEligibilityRefresh(
                for: Array(continueWatchingByMetaId.values),
                force: true
            )
            guard isActive else { return }
            if isFullScreenOverlayPresented {
                pendingContinueWatchingRefreshAfterOverlay = true
                return
            }
            refreshWatchedTitles()
            // A watched mark can be the only history left for a completed
            // series. Rebuild the local row so a newly aired episode can seed a
            // fresh "Airs Today" card even after the old row was retired.
            if collectionHome == nil, !usesRemoteProgress {
                ContinueWatchingBuilder.scheduleRebuild(reason: "watched state changed")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AniListAccount.changedNotification).receive(on: RunLoop.main)) { _ in
            guard collectionHome == nil else { return }
            scheduleNextEpisodeSpoilerEligibilityRefresh(
                for: Array(continueWatchingByMetaId.values),
                force: true
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: WatchProgressLedger.changedNotification).receive(on: RunLoop.main)) { _ in
            guard collectionHome == nil else { return }
            scheduleNextEpisodeSpoilerEligibilityRefresh(
                for: Array(continueWatchingByMetaId.values),
                refreshCompletedLedgerEvidence: true
            )
        }
        // Settings → Home Catalogs reorder applies to the mounted Home live.
        .onReceive(NotificationCenter.default.publisher(for: TVHomeCatalogOrder.changedNotification).receive(on: RunLoop.main)) { _ in
            if collectionHome != nil {
                guard isActive, !isFullScreenOverlayPresented else { return }
                homeReloadTask?.cancel()
                let identity = contentIdentity
                homeReloadTask = Task { @MainActor in await load(for: identity, forceReload: true) }
                return
            }
            guard isActive && !isFullScreenOverlayPresented else { return }
            store.refreshPlexCollectionSections()
            let reordered = homeOrderedSections(store.sections)
            if reordered.map(\.id) != store.sections.map(\.id) {
                store.sections = reordered
            }
            if repository.homeCatalogInputSignature != lastLoadedInputSignature {
                homeReloadTask?.cancel()
                let identity = contentIdentity
                homeReloadTask = Task { @MainActor in
                    await load(for: identity, forceReload: true)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: SimklAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
            guard isActive && !isFullScreenOverlayPresented else { return }
            scheduleContinueWatchingRefresh()
            if repository.homeCatalogInputSignature != lastLoadedInputSignature {
                homeReloadTask?.cancel()
                let identity = contentIdentity
                homeReloadTask = Task { @MainActor in
                    await load(for: identity, forceReload: true)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: MdbListAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
            guard isActive && !isFullScreenOverlayPresented else { return }
            scheduleContinueWatchingRefresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: TraktSettingsStore.libraryChangedNotification).receive(on: RunLoop.main)) { _ in
            guard isActive && !isFullScreenOverlayPresented else { return }
            if SimklSettingsStore.isPlanToWatchHomeCatalogsEnabled {
                homeReloadTask?.cancel()
                let identity = contentIdentity
                homeReloadTask = Task { @MainActor in
                    await load(for: identity, forceReload: true)
                }
            }
        }
        // Individual revision changes can arrive while the initial physical-
        // device load is still in flight. Once account sync confirms that all
        // Home inputs have landed, queue one replacement load from that final
        // add-on and catalog-settings snapshot.
        .onReceive(NotificationCenter.default.publisher(for: NuvioSyncManager.homeContentSyncedNotification).receive(on: RunLoop.main)) { _ in
            TVHomeDebugTrace.log("home.received homeContentSyncedNotification isActive=\(isActive) overlayPresented=\(isFullScreenOverlayPresented)")
            guard isActive && !isFullScreenOverlayPresented else { return }
            homeReloadTask?.cancel()
            let identity = contentIdentity
            homeReloadTask = Task { @MainActor in
                await reloadHomeAfterSyncedInputs(for: identity)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppCacheManager.didClearCacheNotification).receive(on: RunLoop.main)) { _ in
            store.reset()
            lastLoadedInputSignature = ""
            homeReloadTask?.cancel()
            guard isActive && !isFullScreenOverlayPresented else { return }
            let identity = contentIdentity
            homeReloadTask = Task { @MainActor in
                await load(for: identity, forceReload: true)
            }
        }
        .onDisappear {
            focusWork.cancelAll()
            store.suspendMainHomePublicationForFastScrolling = false
            isFastScrolling = false
            collectionHome?.cancel()
            // The profile-focus retry is owned by a `.task(id:)` and cancels
            // automatically when this Home view leaves the hierarchy.
            homeReloadTask?.cancel()
            continueWatchingRefreshTask?.cancel()
            continueWatchingRefreshTask = nil
            traktWatchedHistorySyncTask?.cancel()
            traktWatchedHistorySyncTask = nil
            finishSimklHomeLoadingDiagnostic()
            continueWatchingRefreshGeneration &+= 1
            didRemoteContinueWatchingAnswer = true
        }
    }

    @ViewBuilder private var bodyWithModifiersFirstHalf: some View {
        homeBodySecondHalf
        .onChange(of: isLoading) { _, loading in
            TVHomeDebugTrace.log("home.onChange(isLoading) loading=\(loading) showsLoading=\(showsLoading)")
            if loading && showsLoading && !useTopNavigation {
                requestLoadingFocus()
            } else if !loading || !showsLoading {
                isLoadingFocusActive = false
            }
        }
        .onChange(of: store.mainCatalogIsLoading) { _, loading in
            guard collectionHome == nil else { return }
            isLoading = loading
        }
        .onChange(of: store.mainCatalogErrorMessage) { _, message in
            guard collectionHome == nil else { return }
            errorMessage = message
        }
        .onChange(of: store.mainHomePublicationRevision, initial: true) { _, _ in
            handleMainHomePublication()
        }
        .onChange(of: profileGateReadiness) { _, _ in
            reportProfileGateReadiness()
        }
        .onChange(of: isProfileFocusPending, initial: true) { _, pending in
            focusWork.isProfileFocusPendingNow = pending
        }
        .onChange(of: isProfileFocusPending) { _, switching in
            nativeProfileFocusedCardKey = nil
            didNativeFocusGridHero = false
            if switching { reportProfileGateReadiness() }
        }
        .onChange(of: profileGateGeneration) { _, _ in
            nativeProfileFocusedCardKey = nil
            didNativeFocusGridHero = false
            hasReceivedNativeHomeFocusSinceLaunch = false
            reportProfileGateReadiness()
        }
        .onChange(of: contentIdentity) { oldIdentity, newIdentity in
            if observedHomeSettings?.profileID != settingsProfileID { observedHomeSettings = nil }
            nativeProfileFocusedCardKey = nil
            didNativeFocusGridHero = false
            if oldIdentity.profileId != newIdentity.profileId {
                hasReceivedNativeHomeFocusSinceLaunch = false
            }
            reportProfileGateReadiness()
        }
        .onChange(of: isFullScreenOverlayPresented) { oldVal, isPresented in
            if isPresented {
                hasReceivedNativeHomeFocusSinceLaunch = true
            }
            if oldVal && !isPresented && isActive {
                handleMainHomePublication()
                if !schedulePendingManualCatalogRefresh() { checkAndTriggerAutoRefresh() }
                if pendingContinueWatchingRefreshAfterOverlay {
                    pendingContinueWatchingRefreshAfterOverlay = false
                    if usesRemoteProgress {
                        scheduleContinueWatchingRefresh()
                        scheduleTraktWatchedHistorySync()
                    } else {
                        ContinueWatchingBuilder.scheduleRebuild(reason: "full-screen overlay dismissed")
                        refreshContinueWatching()
                        refreshWatchedTitles()
                    }
                }
            }
        }
        .onChange(of: isActive) { oldVal, active in
            if !active {
                hasReceivedNativeHomeFocusSinceLaunch = true
            }
            if !oldVal && active && !isFullScreenOverlayPresented {
                handleMainHomePublication()
                if !schedulePendingManualCatalogRefresh() {
                    if isReturningFromSettings { refreshSettingsReturnCatalogIfNeeded() }
                    else { checkAndTriggerAutoRefresh() }
                }
            }
            if active, collectionHome == nil { AIHomeCatalogStore.shared.refreshIfNeeded() }
        }
        .onChange(of: store.manualCatalogRefreshGeneration) { _, _ in
            _ = schedulePendingManualCatalogRefresh()
        }
        .onReceive(AIHomeCatalogStore.shared.$revision.dropFirst()) { _ in
            applyAIHomeSections()
        }
        .task {
            if isActive, collectionHome == nil { AIHomeCatalogStore.shared.refreshIfNeeded() }
        }
        .task(id: "\(ambientModeEnabled):\(store.sectionsRevision)") {
            guard ambientModeEnabled else {
                if !ambientSlides.isEmpty {
                    ambientSlides = []
                }
                return
            }
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let items = Array(store.sections.lazy.flatMap(\.items).prefix(200))
#if NUVIO_SIDEBAR_WATCHDOG
            let slides = TVHomeDebugTrace.measureHomeOperation("home.ambient.slides") {
                AmbientModeOverlay.slides(
                    from: items,
                    backdropURL: { Self.preferredBackdropURL(for: $0) }
                )
            }
#else
            let slides = AmbientModeOverlay.slides(
                from: items,
                backdropURL: { Self.preferredBackdropURL(for: $0) }
            )
#endif
            ambientSlides = slides
        }
        .onChange(of: scenePhase) { _, phase in
            handleScenePhaseChange(phase)
        }
    }

    @ViewBuilder private var bodyWithModifiers: some View {
        bodyWithModifiersFirstHalf
        .onChange(of: focusedPosterBackdropEnabled) { _, enabled in
            guard !enabled else { return }
            focusWork.landscapeScheduler.cancel()
            landscapeFocusedId = nil
        }
        // Followed by an empty view of its own: read here, the focused card made all of Home
        // redraw on every move from card to card.
        .background(
            TVHomeFocusedCardObserver(focus: $focusedCardID) { oldValue, newValue in
                handleFocusedCardIDChange(oldValue: oldValue, newValue: newValue)
            }
        )
        .task {
            // The rows past the screen come once Home is up, a step at a time (see
            // `rowBuildReach`).
            guard rowBuildReach < 3 else { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
            for reach in 1...3 {
                guard !Task.isCancelled else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { rowBuildReach = reach }
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
        // Visible menus still toggle Home's disabled environment. Full-screen
        // overlays do not: their opacity-zero Home tree is already unfocusable,
        // and handling the overlay transition directly avoids invalidating all
        // resident shelves on Details entry.
        .onChange(of: isEnabled) { _, enabled in
            handleIsEnabledChange(enabled)
        }
        .onChange(of: isFullScreenOverlayPresented) { _, presented in
            handleFullScreenOverlayPresentedChange(presented)
        }
        .onChange(of: isDetailsOrPlayerOverlayPresented) { _, presented in
            handleDetailsOrPlayerOverlayPresentedChange(presented)
        }
        .onChange(of: detailsDidDisappearGeneration) { _, generation in
            handleDetailsDidDisappear(generation: generation)
        }
        .onChange(of: focusRows) { _, _ in
            scheduleRetargetMissingFocusIfNeeded()
        }
        .onChange(of: browsingSection?.id) { _, _ in
            browsePresentationGeneration &+= 1
        }
    }

    var body: some View {
#if NUVIO_SIDEBAR_WATCHDOG
        let _ = TVHomeDebugTrace.recordHomeBodyEvaluation()
        let _ = TVHomeDebugTrace.sampleViewChanges("Home") { Self._printChanges() }
#endif
        let _ = TVHomeDebugTrace.breadcrumb("home.body.render active=\(isActive) row=\(focusedRowIndex)")
        bodyWithModifiers
            .overlay { ambientModeOverlay }
            .background(UserActivityMonitorInstaller().frame(width: 0, height: 0))
            .fullScreenCover(item: $browsingSection) { section in
                browseSectionView(section: section)
                    .cs3BusyGate()
            }
            .onExitCommand(perform: canHandleExitCommand ? handleBackCommand : nil)
            .background(
                TVHomeSettingsObserver(profileID: settingsProfileID, onChange: receiveHomeSettings)
                    .defaultAppStorage(ProfileSettings.store(for: settingsProfileID))
                    .id(settingsProfileID ?? "none")
            )
    }

    /// Settings > Layout > Ambient Mode: backdrops from the rows on Home after a
    /// minute without remote input, only while Home is on screen with nothing over it.
    @ViewBuilder
    private var ambientModeOverlay: some View {
        if ambientModeEnabled {
            AmbientModeOverlay(
                isEligible: isActive && !isFullScreenOverlayPresented && browsingSection == nil && !showsLoading,
                slides: ambientSlides
            )
        }
    }

    @ViewBuilder
    private func browseSectionView(section: TVHomeSection) -> some View {
        TVHomeCatalogBrowseView(
            section: section,
            repository: repository,
            watchedTitleKeys: watchedTitleKeys,
            collectionSource: collectionHome?.source(for: section.id),
            collectionProfileID: collectionHome?.destination.id.profileID,
            onDismiss: { browsingSection = nil },
            onSelect: { meta in
                browsingSection = nil
                DispatchQueue.main.async {
                    navigateToDetailsFromHome(id: meta.id, type: meta.type)
                }
            },
            onLongPress: onLongPressCard
        )
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        guard phase == .active else { return }
        checkAndTriggerAutoRefresh()
        if isActive, collectionHome == nil { AIHomeCatalogStore.shared.refreshIfNeeded() }
        if isActive && !isFullScreenOverlayPresented {
            if usesRemoteProgress {
                scheduleContinueWatchingRefresh()
                scheduleTraktWatchedHistorySync()
            } else {
                refreshContinueWatching()
            }
        }
    }

    private func handleDetailsDidDisappear(generation: UInt) {
        guard !isFullScreenOverlayPresented, isActive else { return }
        if pendingContinueWatchingRefreshAfterOverlay {
            pendingContinueWatchingRefreshAfterOverlay = false
            if usesRemoteProgress {
                scheduleContinueWatchingRefresh()
                scheduleTraktWatchedHistorySync()
            } else {
                refreshContinueWatching()
                refreshWatchedTitles()
            }
        }
        // Opened from the hero: if this unmount comes first, the overlay's dismissal gives focus
        // back to the hero; if it comes after, the dismissal has marked the return as handled,
        // so a restore started below stops as a duplicate.
        guard case .card(let rawTarget) = TVHomeOverlayReturn.target(
            openedFromGridHero: focusWork.overlayOpenedFromGridHero,
            overlayRestoreCardID: overlayRestoreCardID,
            pendingCardID: focusWork.pendingOverlayRestoreCardID,
            lastFocusedCardID: store.lastFocusedCardID
        ), let target = validRestoreTarget(rawTarget) else { return }
        TVHomeDebugTrace.log(
            "home.details.disappeared generation=\(generation) restoring target=\(target)"
        )
        // Re-acquire the one-card lock if the overlay state change has not
        // already started this presentation's restoration. A delayed
        // unmount after native focus settles must not re-lock Home.
        beginOverlayFocusRestore(
            to: target,
            isFullScreen: true,
            suppressAnimations: true,
            source: "details.unmount"
        )
    }

    private func handleFocusedCardIDChange(oldValue: String?, newValue: String?) {
        if let newValue,
           let expected = detailsPlayerRestoreExpectedFocusCardID,
           newValue != expected {
            focusWork.focusMovedAwayGeneration &+= 1
        }
        TVHomeDebugTrace.measure("home.focusedCardID.onChange") {
            TVHomeDebugTrace.log(
                "home.focusedCardID changed from \(oldValue ?? "nil") to \(newValue ?? "nil") "
                    + "pendingInitial=\(pendingInitialFocusCardKey ?? "nil") "
                    + "suppressAnimations=\(suppressReturnFocusAnimations) "
                    + "lastFocused=\(store.lastFocusedCardID ?? "nil") "
                    + "didPrepareViewport=\(didPrepareInitialFocusViewport)"
            )
            if newValue == nil {
                nativeProfileFocusedCardKey = nil
            }
            if let newValue {
                switch TVHomeInitialFocusResolution.decideFocusChange(
                    newValue: newValue,
                    pendingInitialFocusCardKey: pendingInitialFocusCardKey,
                    didPrepareInitialFocusViewport: didPrepareInitialFocusViewport,
                    lastFocusedCardID: store.lastFocusedCardID,
                    rows: focusRows,
                    preferredIndexForRow: { rowScrollStore.index(for: $0) }
                ) {
                case .accept(let clearingPending):
                    if clearingPending {
                        if let pending = pendingInitialFocusCardKey {
                            if pending == newValue {
                                TVHomeDebugTrace.log("home.focusedCardID matched pendingInitialFocusCardKey=\(pending)")
                            } else {
                                TVHomeDebugTrace.log("home.focusedCardID advanced vanished placeholder \(pending) -> \(newValue)")
                            }
                        }
                        self.pendingInitialFocusCardKey = nil
                        self.suppressReturnFocusAnimations = false
                    }
                case .deferPending(let saved):
                    pendingInitialFocusCardKey = saved
                    return
                case .ignorePending:
                    TVHomeDebugTrace.log(
                        "home.focusedCardID ignoring transient focus on \(newValue) while waiting for \(pendingInitialFocusCardKey ?? "nil")"
                    )
                    return
                }
                store.lastFocusedCardID = newValue
                if isActive {
                    releaseReturnFocusAnimationSuppression()
                }
                if isEnabled, let target = overlayRestoreCardID, newValue == target {
                    completeOverlayFocusRestore(for: target)
                }
            }
        }
    }

    private func handleIsEnabledChange(_ enabled: Bool) {
        TVHomeDebugTrace.log(
            "home.overlay.isEnabled changed to \(enabled) active=\(isActive) defersPrep=\(focusWork.defersOverlayPreparation)"
        )
        guard !isFullScreenOverlayPresented else { return }
        handleHomeOverlayStateChange(isPresented: !enabled, isFullScreen: false)
    }

    private func handleFullScreenOverlayPresentedChange(_ presented: Bool) {
        TVHomeDebugTrace.log(
            "home.overlay.fullScreen changed to \(presented) active=\(isActive) defersPrep=\(focusWork.defersOverlayPreparation)"
        )
        if presented {
            focusWork.cancelPrefetchWork()
        }
        handleHomeOverlayStateChange(isPresented: presented, isFullScreen: true)
    }

    private func handleDetailsOrPlayerOverlayPresentedChange(_ presented: Bool) {
        guard presented, isFullScreenOverlayPresented else { return }
        fullScreenRestoreIsDetailsOrPlayer = true
        clearDetailsPlayerReturnRestore()
    }

    /// - Parameter heroBleed: Horizontal safe-area inset this grid sits inside.
    ///   The scroll view gives it back so the hero backdrop runs to the physical
    ///   screen edges; every row below re-applies it so the posters keep the
    ///   gutter the rest of Home uses.
    @ViewBuilder
    private func homeGrid(sections: [TVHomeSection], heroBleed: CGFloat) -> some View {
        let heroItems = heroEnabled ? gridHeroItems : []
        ScrollViewReader { verticalScrollProxy in
            ScrollView(.vertical) {
                // The hero stays outside the lazy stack, so it always exists: after Down
                // scrolled the first row to the top, a lazily dropped hero left Up with
                // nothing to move to until Back scrolled it into view again.
                VStack(alignment: .leading, spacing: TVHomeGridLayout.sectionSpacing) {
                    if sessionNeedsReauthentication && !isBannerDismissed {
                        TVReauthBannerView(
                            onSignIn: onRequestReauth,
                            onDismiss: {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    isBannerDismissed = true
                                }
                            }
                        )
                        .padding(.horizontal, heroBleed)
                    }

                    if heroEnabled && !heroItems.isEmpty {
                        TVGridHeroSlideshowView(
                            items: heroItems,
                            isPlaybackAllowed: isActive
                                && isEnabled
                                && !isFullScreenOverlayPresented
                                && browsingSection == nil
                                && !isProfileFocusPending,
                            repository: repository,
                            profileID: contentIdentity.profileId,
                            catalogRevision: contentIdentity.catalogRevision,
                            selectedIndex: $gridHeroIndex,
                            focusRequestGeneration: gridHeroFocusRequestGeneration,
                            shouldRequestInitialFocus: store.lastFocusedCardID == nil
                                && !didRequestInitialCardFocus
                                && !didRequestInitialGridHeroFocus,
                            onInitialFocusRequested: {
                                didRequestInitialGridHeroFocus = true
                                didRequestInitialCardFocus = true
                            },
                            onPlay: { selectedMeta in
                                playTitleFromHome(id: selectedMeta.id, type: selectedMeta.type, fromGridHero: true)
                            },
                            backdropBleed: heroBleed,
                            onFocusChange: { isFocused in
                                isGridHeroFocused = isFocused
                                if isFocused {
                                    hasReceivedNativeHomeFocusSinceLaunch = true
                                    focusedCardID = nil
                                    focusedSectionId = nil
                                    let animation = (isFastScrolling || fastNavigation)
                                        ? TVHomeLayout.fastVerticalScrollAnimation
                                        : TVHomeLayout.verticalScrollAnimation
                                    withAnimation(animation) {
                                        verticalScrollProxy.scrollTo("home-grid-hero-top", anchor: .top)
                                    }
                                }
                                let wasHeroFocused = didNativeFocusGridHero
                                didNativeFocusGridHero = isProfileFocusPending && isFocused
                                if isProfileFocusPending && didNativeFocusGridHero != wasHeroFocused {
                                    TVHomeDebugTrace.log("home.profileGate.nativeGridHeroFocus isFocused=\(didNativeFocusGridHero)")
                                    reportProfileGateReadiness()
                                }
                            }
                        ) { selectedMeta in
                            navigateToDetailsFromHome(id: selectedMeta.id, type: selectedMeta.type, fromGridHero: true)
                        }
                        .id("home-grid-hero-top")
                    }

                LazyVStack(alignment: .leading, spacing: TVHomeGridLayout.sectionSpacing) {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        if !section.collectionFolders.isEmpty {
                            TVCollectionFolderRow(
                                id: section.id,
                                title: section.title,
                                showsSectionTitle: true,
                                horizontalEdgeInset: heroBleed,
                                cardSizeRaw: cardAppearance.cardSize,
                                folders: section.collectionFolders,
                                initialScrollIndex: rowScrollStore.index(for: section.id),
                                onScrollIndexChange: { rowScrollStore.setIndex($0, for: section.id) },
                                initialFocusCardKey: initialFocusCardKey,
                                externalFocus: $focusedCardID,
                                restrictFocusToCardKey: activeFocusRestrictionCardID,
                                retainFocusAppearanceForCardKey: activeFocusRestrictionCardID,
                                suppressFocusAnimations: suppressReturnFocusAnimations,
                                onInitialFocusRequested: { didRequestInitialCardFocus = true },
                                onFocus: { folder in
                                    recordFocusTransition()
                                    let cardKey = TVHomeCardIdentity.folderKey(rowID: section.id, folder: folder)
                                    acknowledgeNativeProfileCardFocus(cardKey)
                                    acknowledgeNativeOverlayFocusRestore(for: cardKey)
                                    focusedRowIndex = index
                                    focusedSectionId = section.id
                                    focusedCardID = cardKey
                                    settleFolderFocus(folder, in: section.id)
                                },
                                onBlur: { folder in
                                    clearNativeProfileCardFocus(
                                        TVHomeCardIdentity.folderKey(rowID: section.id, folder: folder)
                                    )
                                },
                                onSelect: { folder in
                                    openCollectionFolderFromHome(
                                        folder: folder,
                                        sectionTitle: section.title,
                                        restoreCardID: TVHomeCardIdentity.folderKey(rowID: section.id, folder: folder)
                                    )
                                }
                            )
                            .id(section.id)
                        } else if section.id == TVHomeSection.continueWatchingId || section.id == TVHomeSection.upcomingId
                                    || section.id == TVHomeSection.calendarTodayId {
                            let isCalendarToday = section.id == TVHomeSection.calendarTodayId
                            TVCatalogRow(
                                id: section.id,
                                customPosterScreen: isCalendarToday ? .home : .continueWatching,
                                title: section.title,
                                addonName: section.addonName,
                                showAddonName: catalogAddonNames,
                                showsSectionTitle: true,
                                horizontalEdgeInset: heroBleed,
                                cardSizeRaw: cardAppearance.cardSize,
                                items: section.items,
                                progressByItemId: isCalendarToday ? [:] : continueWatchingByMetaId,
                                revealableNextEpisodeMetaIDs: isCalendarToday ? [] : revealableNextEpisodeMetaIDs,
                                calendarLabelsByItemId: isCalendarToday ? calendarToday.labels : [:],
                                collectionOriginsByItemId: collectionHome == nil && section.id == TVHomeSection.continueWatchingId
                                    ? continueWatchingOrigins : [:],
                                watchedTitleKeys: watchedTitleKeys,
                                initialScrollIndex: rowScrollStore.index(for: section.id),
                                onScrollIndexChange: { rowScrollStore.setIndex($0, for: section.id) },
                                initialFocusCardKey: initialFocusCardKey,
                                landscapeFocusedId: nil,
                                explicitTileShape: effectiveTileShape(for: section),
                                externalFocus: $focusedCardID,
                                restrictFocusToCardKey: activeFocusRestrictionCardID,
                                retainFocusAppearanceForCardKey: activeFocusRestrictionCardID,
                                suppressFocusAnimations: suppressReturnFocusAnimations,
                                onInitialFocusRequested: { didRequestInitialCardFocus = true },
                                onFocus: { meta in
                                    recordFocusTransition()
                                    let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: meta)
                                    acknowledgeNativeProfileCardFocus(cardKey)
                                    acknowledgeNativeOverlayFocusRestore(for: cardKey)
                                    focusedRowIndex = index
                                    focusedSectionId = section.id
                                    focusedCardID = cardKey
                                    settleCatalogFocus(on: meta, in: section.id)
                                    let previewLimit = TVHomeGridLayout.previewItemCount(
                                        rows: gridRows,
                                        itemsPerRow: gridItemsPerRow
                                    )
                                    if section.items.count < previewLimit {
                                        loadMoreSectionIfNeeded(sectionId: section.id, currentItem: meta)
                                    }
                                },
                                onBlur: { meta in
                                    clearNativeProfileCardFocus(TVHomeCardIdentity.key(rowID: section.id, item: meta))
                                },
                                onApproachEnd: { _ in },
                                onSelect: { meta in
                                    let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: meta)
                                    if isCalendarToday {
                                        openCalendarTodayCard(meta, restoreCardID: cardKey)
                                    } else if let item = continueWatchingByMetaId[meta.id] {
                                        if ContinueWatchingSelectAction.current().opensDetails(for: item) {
                                            navigateToDetailsFromHome(
                                                id: meta.id,
                                                type: meta.type,
                                                restoreCardID: cardKey,
                                                preserveCollectionOrigin: !ContinueWatchingSortPolicy.isUpcomingItem(item)
                                            )
                                        } else {
                                            prepareForOverlayPresentation(restoreCardID: cardKey)
                                            onResumePlayback(item)
                                        }
                                    } else {
                                        navigateToDetailsFromHome(
                                            id: meta.id,
                                            type: meta.type,
                                            restoreCardID: cardKey
                                        )
                                    }
                                },
                                onLongPress: longPressHandler(for: section.id),
                                onOpenDetails: { meta in
                                    let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: meta)
                                    navigateToDetailsFromHome(
                                        id: meta.id,
                                        type: meta.type,
                                        restoreCardID: cardKey,
                                        preserveCollectionOrigin: section.id == TVHomeSection.continueWatchingId
                                    )
                                },
                                onPlayContinueWatchingManually: { item in
                                    let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: item.meta)
                                    prepareForOverlayPresentation(restoreCardID: cardKey)
                                    onPlayContinueWatchingManually?(item)
                                },
                                onStartContinueWatchingFromBeginning: { item in
                                    let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: item.meta)
                                    prepareForOverlayPresentation(restoreCardID: cardKey)
                                    onStartContinueWatchingFromBeginning?(item)
                                },
                                onRemoveFromContinueWatching: onRemoveFromContinueWatching,
                                onRefreshCatalog: { refreshHomeSection(sectionId: section.id) }
                            )
                            .id(section.id)
                        } else {
                            TVHomeCatalogGridSection(
                                section: section,
                                customPosterScreen: collectionHome == nil ? .home : .collections,
                                watchedTitleKeys: watchedTitleKeys,
                                initialFocusCardKey: initialFocusCardKey,
                                externalFocus: $focusedCardID,
                                restrictFocusToCardKey: activeFocusRestrictionCardID,
                                showAddonName: catalogAddonNames,
                                onInitialFocusRequested: { didRequestInitialCardFocus = true },
                                onFocus: { meta in
                                    let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: meta)
                                    acknowledgeNativeProfileCardFocus(cardKey)
                                    acknowledgeNativeOverlayFocusRestore(for: cardKey)
                                    focusedRowIndex = index
                                    focusedSectionId = section.id
                                    focusedCardID = cardKey
                                    settleCatalogFocus(on: meta, in: section.id)
                                    let previewLimit = TVHomeGridLayout.previewItemCount(
                                        rows: gridRows,
                                        itemsPerRow: gridItemsPerRow
                                    )
                                    if TVHomeGridLayout.showsAllItems(itemsPerRow: gridItemsPerRow)
                                        || section.items.count < previewLimit {
                                        loadMoreSectionIfNeeded(sectionId: section.id, currentItem: meta)
                                    }
                                },
                                onBlur: { meta in
                                    clearNativeProfileCardFocus(TVHomeCardIdentity.key(rowID: section.id, item: meta))
                                },
                                onSelect: { meta in
                                    navigateToDetailsFromHome(
                                        id: meta.id,
                                        type: meta.type,
                                        restoreCardID: TVHomeCardIdentity.key(rowID: section.id, item: meta)
                                    )
                                },
                                onLongPress: onLongPressCard,
                                onRefreshCatalog: { refreshHomeSection(sectionId: section.id) },
                                onSeeAllFocus: {
                                    let cardKey = "\(section.id)\u{1}\(TVHomeGridLayout.seeAllID)"
                                    acknowledgeNativeProfileCardFocus(cardKey)
                                    focusedRowIndex = index
                                    focusedSectionId = section.id
                                    focusedCardID = cardKey
                                },
                                onSeeAll: { browsingSection = section }
                            )
                            .padding(.bottom, TVHomeLayout.stripVerticalPadding)
                            .id(section.id)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                }
                // The poster grids have a narrower intrinsic width than the screen.
                // Without this, LazyVStack proposes that width to the hero too,
                // leaving an empty strip along the trailing edge.
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(
                    .top,
                    heroEnabled && !heroItems.isEmpty ? 0 : TVHomeLayout.rowsTopPadding
                )
                .padding(.bottom, 80)
                .background(TVTopBarScrollLink(enabled: useTopNavigation && isActive))
                .onAppear {
                    prepareInitialFocusViewport(
                        for: sections,
                        using: verticalScrollProxy
                    )
                }
                .onChange(of: initialFocusContentSignature) { _, _ in
                    prepareInitialFocusViewport(
                        for: sections,
                        using: verticalScrollProxy
                    )
                }
                .onChange(of: viewportRestoreGeneration) { _, _ in
                    guard isActive else { return }
                    prepareInitialFocusViewport(
                        for: sections,
                        using: verticalScrollProxy
                    )
                }
                .onChange(of: overlayRestoreGeneration) { _, generation in
                    guard let target = overlayRestoreCardID,
                          isActive,
                          !isFullScreenOverlayPresented,
                          let location = focusLocation(for: target, in: visibleSections)
                    else { return }
                    let placement = verticalScrollAnchor(
                        for: visibleSections[location.sectionIndex],
                        cardIndex: location.cardIndex
                    )
                    guard location.sectionIndex > 0 || placement.gridRowIndex > 0 else { return }
                    scrollViewportImmediately(
                        proxy: verticalScrollProxy,
                        sectionID: location.sectionID,
                        anchor: placement.anchor
                    )
                    DispatchQueue.main.async {
                        guard overlayRestoreGeneration == generation,
                              isActive,
                              !isFullScreenOverlayPresented,
                              visibleSections.contains(where: { $0.id == location.sectionID })
                        else { return }
                        scrollViewportImmediately(
                            proxy: verticalScrollProxy,
                            sectionID: location.sectionID,
                            anchor: placement.anchor
                        )
                    }
                }
                .onChange(of: browsingSection?.id) { oldID, newID in
                    guard oldID != nil, newID == nil,
                          isActive,
                          !isFullScreenOverlayPresented,
                          let target = currentFocusedCardID ?? store.lastFocusedCardID,
                          let location = focusLocation(for: target, in: visibleSections)
                    else { return }
                    let placement = verticalScrollAnchor(
                        for: visibleSections[location.sectionIndex],
                        cardIndex: location.cardIndex
                    )
                    guard location.sectionIndex > 0 || placement.gridRowIndex > 0 else { return }
                    DispatchQueue.main.async {
                        guard isActive, !isFullScreenOverlayPresented, browsingSection == nil else { return }
                        scrollViewportImmediately(
                            proxy: verticalScrollProxy,
                            sectionID: location.sectionID,
                            anchor: placement.anchor
                        )
                    }
                }
                .onChange(of: isGridHeroFocused) { wasFocused, isFocused in
                    if isFocused {
                        guard pendingInitialFocusCardKey == nil, overlayRestoreCardID == nil else { return }
                        let animation = (isFastScrolling || fastNavigation)
                            ? TVHomeLayout.fastVerticalScrollAnimation
                            : TVHomeLayout.verticalScrollAnimation
                        withAnimation(animation) {
                            verticalScrollProxy.scrollTo("home-grid-hero-top", anchor: .top)
                        }
                    } else if wasFocused {
                        // The first row already shows under the hero, so the focus engine
                        // sees nothing to scroll when Down moves into it. The page stayed on
                        // the hero, and the next section below was not laid out yet, so Down
                        // found nothing until focus went back up. Bring the row to the top.
                        //
                        // Only when a card in that row really has focus. Leaving the hero for
                        // the top bar, or the hero briefly taking focus while Home comes back
                        // from another tab, must not scroll: focusedSectionId can still name
                        // the row focused before, and the page jumped down to it.
                        DispatchQueue.main.async {
                            guard !isGridHeroFocused,
                                  let sectionID = focusedSectionId,
                                  let cardID = focusedCardID,
                                  cardID.hasPrefix("\(sectionID)\u{1}") else { return }
                            let animation = (isFastScrolling || fastNavigation)
                                ? TVHomeLayout.fastVerticalScrollAnimation
                                : TVHomeLayout.verticalScrollAnimation
                            withAnimation(animation) {
                                verticalScrollProxy.scrollTo(sectionID, anchor: .top)
                            }
                        }
                    }
                }
                .task(id: profileGateFocusRequestSignature) {
                    await maintainProfileGateFocus(
                        for: sections,
                        using: verticalScrollProxy
                    )
                }
                .onChange(of: scrollToTopGeneration) { _, _ in
                    let animation = (isFastScrolling || fastNavigation)
                        ? TVHomeLayout.fastVerticalScrollAnimation
                        : TVHomeLayout.verticalScrollAnimation
                    withAnimation(animation) {
                        if heroEnabled && !heroItems.isEmpty && isGridHeroFocused {
                            verticalScrollProxy.scrollTo("home-grid-hero-top", anchor: .top)
                        } else if let targetId = targetScrollToTopSectionId ?? firstFocusableSectionId {
                            verticalScrollProxy.scrollTo(targetId, anchor: .top)
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            // Lets the hero's backdrop paint past this scroll view's bounds. Only
            // clipping is relaxed — widening the scroll view itself would push its
            // leading edge under the collapsed sidebar, and the focus engine reads
            // that geometry when deciding where a left press should land.
            .scrollClipDisabledIfAvailable()
        }
    }

    private var focusRows: [TVHomeFocusRow] {
        let sections = visibleSections
        let sectionsSignature = focusWork.cachedVisibleSections?.signature
        if let sectionsSignature,
           let cached = focusWork.cachedFocusRows,
           cached.sectionsSignature == sectionsSignature,
           cached.layout == homeLayout,
           cached.gridRows == gridRows {
            return cached.rows
        }
        let rows = sections.map { section in
            let keys: [String]
            if section.isLoadingPlaceholder {
                keys = (0..<12).map {
                    TVHomeCardIdentity.placeholderKey(rowID: section.id, index: $0)
                }
            } else if !section.collectionFolders.isEmpty {
                keys = section.collectionFolders.map {
                    TVHomeCardIdentity.folderKey(rowID: section.id, folder: $0)
                }
            } else if homeLayout == "Grid View",
                      section.id != TVHomeSection.continueWatchingId,
                      section.id != TVHomeSection.upcomingId,
                      section.id != TVHomeSection.calendarTodayId {
                if TVHomeGridLayout.showsAllItems(itemsPerRow: gridItemsPerRow) {
                    keys = section.items.map { TVHomeCardIdentity.key(rowID: section.id, item: $0) }
                } else {
                    keys = section.items.prefix(TVHomeGridLayout.previewItemCount(
                        rows: gridRows,
                        itemsPerRow: gridItemsPerRow
                    )).map {
                        TVHomeCardIdentity.key(rowID: section.id, item: $0)
                    } + ["\(section.id)\u{1}\(TVHomeGridLayout.seeAllID)"]
                }
            } else {
                keys = section.items.map { TVHomeCardIdentity.key(rowID: section.id, item: $0) }
            }
            return TVHomeFocusRow(id: section.id, keys: keys)
        }
        if let sectionsSignature {
            focusWork.cachedFocusRows = TVHomeFocusWork.CachedFocusRows(
                sectionsSignature: sectionsSignature,
                layout: homeLayout,
                gridRows: gridRows,
                rows: rows
            )
        }
        return rows
    }

    private func resolvedVanishedPlaceholderTarget(from key: String) -> String? {
        TVHomeInitialFocusResolution.resolvedVanishedPlaceholderTarget(
            from: key,
            rows: focusRows,
            preferredIndexForRow: { rowScrollStore.index(for: $0) }
        )
    }

    @discardableResult
    private func clearPendingInitialFocusIfAlreadyFocused(_ key: String? = nil) -> Bool {
        let target = key ?? pendingInitialFocusCardKey
        guard let target,
              pendingInitialFocusCardKey == target,
              currentFocusedCardID == target else {
            return false
        }
        pendingInitialFocusCardKey = nil
        if isActive {
            releaseReturnFocusAnimationSuppression()
        }
        return true
    }

    private func sectionIsLoadingPlaceholder(forCardKey key: String, in sections: [TVHomeSection]) -> Bool {
        sections.filter { key.hasPrefix("\($0.id)\u{1}") }
            .max { $0.id.count < $1.id.count }?
            .isLoadingPlaceholder == true
    }

    private func validRestoreTarget(_ saved: String) -> String? {
        let rows = focusRows
        let row = rows.filter { saved.hasPrefix("\($0.id)\u{1}") }
            .max { $0.id.count < $1.id.count }
        return TVHomeFocusRestoration.target(
            saved: saved, rows: rows,
            preferredIndex: row.map { rowScrollStore.index(for: $0.id) } ?? 0
        )
    }

    private func previousHorizontalCardID(before source: String) -> String? {
        guard let row = focusRows
                .filter({ $0.keys.contains(source) })
                .max(by: { $0.id.count < $1.id.count }),
              let section = visibleSections.first(where: { $0.id == row.id }),
              !section.isLoadingPlaceholder else { return nil }

        let isGridCatalog = homeLayout == "Grid View"
            && section.collectionFolders.isEmpty
            && section.id != TVHomeSection.continueWatchingId
            && section.id != TVHomeSection.upcomingId
            && section.id != TVHomeSection.calendarTodayId
        let layout: TVHomeRestoreLeftNeighbor.RowLayout
        if isGridCatalog && TVHomeGridLayout.showsAllItems(itemsPerRow: gridItemsPerRow) {
            layout = .horizontalGrid(rows: TVHomeGridLayout.clampedRows(gridRows))
        } else if isGridCatalog {
            layout = .grid(columns: TVHomeGridLayout.clampedItemsPerRow(gridItemsPerRow))
        } else {
            layout = .horizontal
        }
        return TVHomeRestoreLeftNeighbor.predecessor(of: source, in: row.keys, layout: layout)
    }

    private func overlayRestoreLeftPressSnapshot() -> TVHomeRestoreLeftPressSnapshot? {
        guard isActive,
              isEnabled,
              !isFullScreenOverlayPresented,
              !isVisibleCardMenuPresented,
              !isExternalRetryFocusActive,
              browsingSection == nil,
              fullScreenRestoreIsDetailsOrPlayer,
              let source = detailsPlayerRestoreTargetCardID,
              !detailsPlayerRestoreNativeFocusLostTarget,
              let restoreGeneration = detailsPlayerRestoreGeneration,
              let presentationID = detailsPlayerRestorePresentationID,
              source == overlayRestoreCardID,
              detailsPlayerRestoreExpectedFocusCardID == source,
              currentFocusedCardID == nil || currentFocusedCardID == source,
              restoreGeneration == overlayRestoreGeneration,
              presentationID == fullScreenOverlayPresentationID,
              let predecessor = previousHorizontalCardID(before: source)
        else { return nil }

        return TVHomeRestoreLeftPressSnapshot(
            sourceCardID: source,
            predecessorCardID: predecessor,
            restoreGeneration: restoreGeneration,
            fullScreenPresentationID: presentationID,
            visibleOverlayPresentationID: visibleOverlayPresentationID,
            browsePresentationGeneration: browsePresentationGeneration,
            focusMovedAwayGeneration: focusWork.focusMovedAwayGeneration
        )
    }

    private func handleOverlayRestoreLeftPress(_ snapshot: TVHomeRestoreLeftPressSnapshot) {
        let focusStayedOnRestoreSource = focusWork.focusMovedAwayGeneration == snapshot.focusMovedAwayGeneration
            && (currentFocusedCardID == nil || currentFocusedCardID == snapshot.sourceCardID)
        let restoreStillPending = detailsPlayerRestoreTargetCardID == snapshot.sourceCardID
            && detailsPlayerRestoreExpectedFocusCardID == snapshot.sourceCardID
            && detailsPlayerRestoreGeneration == snapshot.restoreGeneration
            && detailsPlayerRestorePresentationID == snapshot.fullScreenPresentationID
            && overlayRestoreCardID == snapshot.sourceCardID
        let restoreJustCompleted = detailsPlayerRestoreTargetCardID == nil
            && detailsPlayerRestoreExpectedFocusCardID == snapshot.sourceCardID
            && detailsPlayerRestoreGeneration == nil
            && overlayRestoreCardID == nil
            && focusStayedOnRestoreSource

        guard isActive,
              isEnabled,
              !isFullScreenOverlayPresented,
              !isVisibleCardMenuPresented,
              !isExternalRetryFocusActive,
              browsingSection == nil,
              !detailsPlayerRestoreNativeFocusLostTarget,
              fullScreenRestoreStartedForPresentationID == snapshot.fullScreenPresentationID,
              visibleOverlayPresentationID == snapshot.visibleOverlayPresentationID,
              browsePresentationGeneration == snapshot.browsePresentationGeneration,
              restoreStillPending || restoreJustCompleted,
              overlayRestoreGeneration == snapshot.restoreGeneration,
              fullScreenOverlayPresentationID == snapshot.fullScreenPresentationID,
              focusStayedOnRestoreSource,
              previousHorizontalCardID(before: snapshot.sourceCardID) == snapshot.predecessorCardID
        else {
            TVHomeDebugTrace.log("home.restoreLeftPress rejected source=\(snapshot.sourceCardID)")
            return
        }

        // The window recognizer owns this one remote press while Home has no
        // native focus. Move the existing restore target so the native card
        // callback still performs row-index synchronization before unlocking.
        overlayRestoreGeneration &+= 1
        let generation = overlayRestoreGeneration
        overlayRestoreCardID = snapshot.predecessorCardID
        focusWork.restoringOverlayCardID = nil
        focusWork.acknowledgedNativeOverlayFocusCardID = nil
        detailsPlayerRestoreTargetCardID = snapshot.predecessorCardID
        detailsPlayerRestoreExpectedFocusCardID = snapshot.predecessorCardID
        detailsPlayerRestoreNativeFocusReachedTarget = false
        detailsPlayerRestoreNativeFocusLostTarget = false
        detailsPlayerRestoreGeneration = generation
        detailsPlayerRestorePresentationID = snapshot.fullScreenPresentationID
        TVHomeDebugTrace.log(
            "home.restoreLeftPress retarget source=\(snapshot.sourceCardID) "
                + "destination=\(snapshot.predecessorCardID) gen=\(generation)"
        )
        restoreOverlayFocus(to: snapshot.predecessorCardID, generation: generation)
    }

    /// Coalesces missing-focus retargeting onto the next main runloop turn so
    /// SwiftUI never sees state mutations multiple times inside one frame's
    /// `onChange(of: focusRows)` pass.
    private func scheduleRetargetMissingFocusIfNeeded() {
        guard store.hasLoaded || !store.sections.isEmpty else { return }
        let pending = focusWork.pendingOverlayRestoreCardID
        guard let saved = pending ?? overlayRestoreCardID ?? store.lastFocusedCardID else { return }
        let target = validRestoreTarget(saved)
        guard target != saved else { return }

        focusWork.retargetFocusTask?.cancel()
        focusWork.retargetFocusTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            focusWork.retargetFocusTask = nil
            retargetMissingFocusIfNeeded()
        }
    }

    /// Refresh saved destinations while an overlay owns focus, but request
    /// focus only after Home becomes active and the overlay has disappeared.
    private func retargetMissingFocusIfNeeded() {
        guard store.hasLoaded || !store.sections.isEmpty else { return }
        let pending = focusWork.pendingOverlayRestoreCardID
        guard let saved = pending ?? overlayRestoreCardID ?? store.lastFocusedCardID else { return }
        let target = validRestoreTarget(saved)
        guard target != saved else { return }

        store.lastFocusedCardID = target
        if pending != nil { focusWork.pendingOverlayRestoreCardID = target }
        if pendingInitialFocusCardKey != nil {
            pendingInitialFocusCardKey = target
            if clearPendingInitialFocusIfAlreadyFocused(target),
               pending == nil,
               overlayRestoreCardID == nil,
               let target {
                restoreFocusState(for: target)
            }
        }
        guard isActive, isEnabled, !isFullScreenOverlayPresented,
              !focusWork.defersOverlayPreparation else { return }
        overlayRestoreGeneration &+= 1
        let wasRestoring = overlayRestoreCardID != nil
        let wasDetailsPlayerRestore = detailsPlayerRestoreTargetCardID != nil
        overlayRestoreCardID = nil
        focusWork.restoringOverlayCardID = nil
        focusWork.acknowledgedNativeOverlayFocusCardID = nil
        guard let target else {
            clearDetailsPlayerReturnRestore()
            setFocusedCardID(nil)
            return
        }
        if wasRestoring {
            overlayRestoreCardID = target
            if wasDetailsPlayerRestore {
                detailsPlayerRestoreTargetCardID = target
                detailsPlayerRestoreExpectedFocusCardID = target
                detailsPlayerRestoreNativeFocusReachedTarget = false
                detailsPlayerRestoreNativeFocusLostTarget = false
                detailsPlayerRestoreGeneration = overlayRestoreGeneration
                detailsPlayerRestorePresentationID = fullScreenOverlayPresentationID
            }
            restoreOverlayFocus(to: target, generation: overlayRestoreGeneration, isFullScreen: wasDetailsPlayerRestore)
        } else {
            setFocusedCardID(target)
        }
    }

    /// Handles focus capture for both visible menus and full-screen overlays.
    /// Full-screen presentation intentionally does not toggle Home's disabled
    /// environment, so this transition hook replaces the old Details-specific
    /// `isEnabled` callback without rebuilding every resident shelf.
    private func handleHomeOverlayStateChange(isPresented: Bool, isFullScreen: Bool) {
        // TabView may disable an unselected Home tab. Only overlay transitions
        // while Home remains selected should arm or run visible-overlay focus
        // restoration; leaving Home for another tab must never prime a restore.
        guard isActive else {
            if isPresented && isFullScreen {
                fullScreenOverlayPresentationID &+= 1
                fullScreenRestoreStartedForPresentationID = nil
                clearDetailsPlayerReturnRestore()
                fullScreenRestoreIsDetailsOrPlayer = isDetailsOrPlayerOverlayPresented
            } else if !isFullScreen {
                visibleRestoreStartedForPresentationID = visibleOverlayPresentationID
            }
            overlayRestoreGeneration &+= 1
            overlayRestoreCardID = nil
            focusWork.acknowledgedNativeOverlayFocusCardID = nil
            focusWork.defersOverlayPreparation = false
            focusWork.pendingOverlayRestoreCardID = nil
            focusWork.overlayOpenedFromGridHero = false
            if !isFullScreen {
                clearDetailsPlayerReturnRestore()
                fullScreenRestoreIsDetailsOrPlayer = false
            }
            return
        }

        if isPresented {
            if isFullScreen {
                fullScreenOverlayPresentationID &+= 1
                fullScreenRestoreStartedForPresentationID = nil
                clearDetailsPlayerReturnRestore()
                fullScreenRestoreIsDetailsOrPlayer = isDetailsOrPlayerOverlayPresented
            } else {
                visibleOverlayPresentationID &+= 1
                visibleRestoreStartedForPresentationID = nil
            }
        }

        if isPresented {
            // Direct Home → Details navigation already captured the target in
            // reference storage. Avoid publishing the one-card lock now; doing
            // so would rebuild every resident shelf before Details can draw.
            if focusWork.defersOverlayPreparation {
                TVHomeDebugTrace.log("home.overlay.presentation deferring preparation")
                focusWork.landscapeScheduler.cancel()
                focusWork.focusSettleTask?.cancel()
                return
            }

            // For visible menus and non-Home overlay entry, capture the target
            // before focus is removed so the return path cannot jump to the
            // first card.
            armReturnFocusAnimationSuppression()
            overlayRestoreGeneration &+= 1
            let target = currentFocusedCardID ?? store.lastFocusedCardID
            TVHomeDebugTrace.log("home.overlay.presentation setting target=\(target ?? "nil")")
            overlayRestoreCardID = target
        } else if focusWork.defersOverlayPreparation {
            // A locked restore may already be running for this return (the
            // Details onDisappear signal can arrive first); prefer the card it
            // resolved over a possibly stale pending target.
            let returnTarget = TVHomeOverlayReturn.target(
                openedFromGridHero: focusWork.overlayOpenedFromGridHero,
                overlayRestoreCardID: overlayRestoreCardID,
                pendingCardID: focusWork.pendingOverlayRestoreCardID,
                lastFocusedCardID: store.lastFocusedCardID
            )
            focusWork.defersOverlayPreparation = false
            focusWork.pendingOverlayRestoreCardID = nil
            focusWork.overlayOpenedFromGridHero = false
            let hasGridHero = homeLayout == "Grid View" && heroEnabled && !gridHeroItems.isEmpty
            let target: String?
            switch returnTarget {
            case .gridHero where hasGridHero:
                // The hero's Play or info button opened it: focus goes back to the hero's Play
                // button, on the same slide, and the page back to the top. Marking the return as
                // handled makes a late Details unmount a duplicate, as after a card's return.
                if isFullScreen {
                    fullScreenRestoreStartedForPresentationID = fullScreenOverlayPresentationID
                } else {
                    visibleRestoreStartedForPresentationID = visibleOverlayPresentationID
                }
                fullScreenRestoreIsDetailsOrPlayer = false
                overlayRestoreGeneration &+= 1
                overlayRestoreCardID = nil
                focusWork.restoringOverlayCardID = nil
                focusWork.acknowledgedNativeOverlayFocusCardID = nil
                clearDetailsPlayerReturnRestore()
                TVHomeDebugTrace.log("home.overlay.dismissal opened from the hero, focus back to the hero")
                focusGridHeroSlideshow(keepsSlide: true)
                return
            case .card(let cardID):
                target = validRestoreTarget(cardID)
            case .gridHero, .none:
                // Nothing saved, or the hero went away while Details or the player was open.
                target = nil
            }
            guard let target else {
                overlayRestoreGeneration &+= 1
                overlayRestoreCardID = nil
                focusWork.restoringOverlayCardID = nil
                focusWork.acknowledgedNativeOverlayFocusCardID = nil
                clearDetailsPlayerReturnRestore()
                TVHomeDebugTrace.log("home.overlay.dismissal defersPrep with nil target")
                return
            }

            // Build the restriction only on return. Details may still be
            // finishing its opacity transition, so use the short retry window
            // instead of relying on a single onDisappear callback ordering.
            beginOverlayFocusRestore(
                to: target,
                isFullScreen: isFullScreen,
                suppressAnimations: true,
                source: "overlay.dismissal"
            )
        } else {
            if !isFullScreen,
               !TVHomeOverlayFocusRestore.shouldRestoreVisibleOverlayDismissal(
                   visiblePresentationID: visibleOverlayPresentationID,
                   restoredPresentationID: visibleRestoreStartedForPresentationID,
                   hasCapturedRestoreCard: overlayRestoreCardID != nil
               ) {
                return
            }
            if let saved = overlayRestoreCardID ?? store.lastFocusedCardID {
                guard let target = validRestoreTarget(saved) else {
                    overlayRestoreCardID = nil
                    focusWork.restoringOverlayCardID = nil
                    focusWork.acknowledgedNativeOverlayFocusCardID = nil
                    clearDetailsPlayerReturnRestore()
                    return
                }
                beginOverlayFocusRestore(
                    to: target,
                    isFullScreen: isFullScreen,
                    suppressAnimations: false,
                    source: "overlay.dismissal.fallback"
                )
            }
        }
    }

    /// Starts at most one locked restore for a presentation, whether the
    /// dismissal arrives through the state transition or the outgoing view's
    /// unmount callback.
    private func beginOverlayFocusRestore(
        to target: String,
        isFullScreen: Bool,
        suppressAnimations: Bool,
        source: String
    ) {
        let presentationID = isFullScreen
            ? fullScreenOverlayPresentationID
            : visibleOverlayPresentationID
        let restoreAlreadyStarted = isFullScreen
            ? fullScreenRestoreStartedForPresentationID == presentationID
            : visibleRestoreStartedForPresentationID == presentationID
        guard !restoreAlreadyStarted else {
            TVHomeDebugTrace.log(
                "home.overlay.dismissal duplicate source=\(source) presentation=\(presentationID)"
            )
            return
        }

        if isFullScreen {
            fullScreenRestoreStartedForPresentationID = presentationID
        } else {
            visibleRestoreStartedForPresentationID = presentationID
        }
        restoreFocusState(for: target)
        if suppressAnimations {
            armReturnFocusAnimationSuppression()
        }
        overlayRestoreGeneration &+= 1
        overlayRestoreCardID = target
        if isFullScreen && fullScreenRestoreIsDetailsOrPlayer {
            detailsPlayerRestoreTargetCardID = target
            detailsPlayerRestoreExpectedFocusCardID = target
            detailsPlayerRestoreNativeFocusReachedTarget = false
            detailsPlayerRestoreNativeFocusLostTarget = false
            detailsPlayerRestoreGeneration = overlayRestoreGeneration
            detailsPlayerRestorePresentationID = fullScreenOverlayPresentationID
        } else {
            clearDetailsPlayerReturnRestore()
            fullScreenRestoreIsDetailsOrPlayer = false
        }
        TVHomeDebugTrace.log(
            "home.overlay.dismissal restoring source=\(source) target=\(target) "
                + "presentation=\(presentationID) gen=\(overlayRestoreGeneration)"
        )
        restoreOverlayFocus(to: target, generation: overlayRestoreGeneration, isFullScreen: isFullScreen)
    }

    private func clearDetailsPlayerReturnRestore(clearExpectedFocus: Bool = true) {
        detailsPlayerRestoreTargetCardID = nil
        if clearExpectedFocus {
            detailsPlayerRestoreExpectedFocusCardID = nil
            detailsPlayerRestoreNativeFocusReachedTarget = false
            detailsPlayerRestoreNativeFocusLostTarget = false
        }
        detailsPlayerRestoreGeneration = nil
        detailsPlayerRestorePresentationID = nil
    }

    private func restoreFocusState(for rawTarget: String) {
        guard let target = validRestoreTarget(rawTarget) ?? (rawTarget.isEmpty ? nil : rawTarget) else { return }
#if NUVIO_SIDEBAR_WATCHDOG
        let operation = TVHomeDebugTrace.beginHomeOperation("home.focus.restore")
        defer { TVHomeDebugTrace.endHomeOperation(operation) }
#endif
        for (sectionIndex, section) in visibleSections.enumerated() {
            let prefix = "\(section.id)\u{1}"
            guard target.hasPrefix(prefix) else { continue }

            focusedRowIndex = sectionIndex
            focusedSectionId = section.id

            if !section.collectionFolders.isEmpty {
                if let folderIndex = section.collectionFolders.firstIndex(where: {
                    TVHomeCardIdentity.folderKey(rowID: section.id, folder: $0) == target
                }) {
                    let folder = section.collectionFolders[folderIndex]
                    focusedCollectionFolder = folder
                    focusedMeta = nil
                    heroBackdropEnrichmentPendingMetaID = nil
                    focusWork.pendingFocusedFolder = folder
                    focusWork.pendingFocusedMeta = nil
                    rowScrollStore.setIndex(folderIndex, for: section.id)
                    return
                }
            } else if !section.items.isEmpty {
                if let itemIndex = section.items.firstIndex(where: {
                    TVHomeCardIdentity.key(rowID: section.id, item: $0) == target
                }) {
                    let item = section.items[itemIndex]
                    let prepared = collectionHome?.preparedHero(for: item) ?? item
                    let settledMeta = cachedEnrichedHeroMeta(for: prepared)
                    focusedMeta = settledMeta
                    focusedCollectionFolder = nil
                    focusWork.pendingFocusedMeta = settledMeta
                    focusWork.pendingFocusedFolder = nil
                    rowScrollStore.setIndex(itemIndex, for: section.id)
                    if settledMeta.needsHeroMetadataEnrichment {
                        heroBackdropEnrichmentPendingMetaID = Self.shouldDeferPosterBackdropFallback(
                            for: settledMeta,
                            in: section.id
                        ) ? settledMeta.id : nil
                        enrichSettledCatalogMeta(settledMeta, in: section.id)
                    } else {
                        heroBackdropEnrichmentPendingMetaID = nil
                    }
                    scheduleLandscapeFocus(cardKey: target)
                    return
                }
            }
        }
    }

    private func restoreOverlayFocus(
        to target: String,
        generation: Int,
        isFullScreen: Bool = true
    ) {
        TVHomeDebugTrace.log("home.restoreOverlayFocus begin target=\(target) gen=\(generation) isFullScreen=\(isFullScreen)")
        restoreFocusState(for: target)
        focusWork.restoringOverlayCardID = target
        focusWork.acknowledgedNativeOverlayFocusCardID = nil

        setFocusedCardID(target)

        // For non-fullscreen transitions (e.g. sidebar closing), if focus already rests on target,
        // release the lock immediately so adjacent rows are not locked out from vertical navigation.
        if !isFullScreen && currentFocusedCardID == target {
            DispatchQueue.main.async {
                guard overlayRestoreGeneration == generation, overlayRestoreCardID == target else { return }
                overlayRestoreCardID = nil
                focusWork.restoringOverlayCardID = nil
                focusWork.acknowledgedNativeOverlayFocusCardID = nil
            }
            return
        }

        let retryDelays = isFullScreen ? [0.06, 0.18, 0.35] : [0.04, 0.08]
        for delay in retryDelays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if overlayRestoreGeneration == generation, overlayRestoreCardID == target {
                    TVHomeDebugTrace.log("home.restoreOverlayFocus fire target=\(target) delay=\(delay)")
                    setFocusedCardID(target)
                }
            }
        }

        // Safety fallback if the lifecycle callback is lost.
        let safetyTimeout: Double = isFullScreen ? 0.45 : 0.12
        DispatchQueue.main.asyncAfter(deadline: .now() + safetyTimeout) {
            if overlayRestoreGeneration == generation,
               overlayRestoreCardID == target {
                TVHomeDebugTrace.log("home.restoreOverlayFocus safety cleanup target=\(target)")
                if currentFocusedCardID != target {
                    var transaction = Transaction()
                    transaction.animation = nil
                    withTransaction(transaction) {
                        setFocusedCardID(target)
                    }
                }
                overlayRestoreCardID = nil
                focusWork.restoringOverlayCardID = nil
                focusWork.acknowledgedNativeOverlayFocusCardID = nil
                if detailsPlayerRestoreGeneration == generation,
                   detailsPlayerRestoreTargetCardID == target {
                    clearDetailsPlayerReturnRestore(clearExpectedFocus: false)
                    fullScreenRestoreIsDetailsOrPlayer = false
                }
            }
        }
    }

    /// Records confirmation from a real card focus callback. Catalog rows
    /// synchronize their horizontal index before calling this closure, so a
    /// matching acknowledgement can safely release the one-card lock.
    private func acknowledgeNativeOverlayFocusRestore(for cardKey: String) {
        if let expected = detailsPlayerRestoreExpectedFocusCardID {
            if cardKey == expected {
                detailsPlayerRestoreNativeFocusReachedTarget = true
            } else {
                focusWork.focusMovedAwayGeneration &+= 1
                if detailsPlayerRestoreNativeFocusReachedTarget {
                    detailsPlayerRestoreNativeFocusLostTarget = true
                }
            }
        }
        guard focusWork.restoringOverlayCardID == cardKey,
              overlayRestoreCardID == cardKey else { return }
        focusWork.acknowledgedNativeOverlayFocusCardID = cardKey
        // A programmatic FocusState request may already contain the target,
        // in which case assigning it again will not emit another onChange.
        if currentFocusedCardID == cardKey {
            completeOverlayFocusRestore(for: cardKey)
        }
    }

    /// Release the one-card focus lock as soon as the intended card's real
    /// focus callback confirms restoration. Defer the unlock by one run-loop
    /// turn so the current focus transaction finishes with only that card
    /// eligible; unlocking inside the callback let tvOS jump to the first row
    /// in the six-row focus window (two rows above).
    private func completeOverlayFocusRestore(for cardKey: String) {
        // Only the card this restore is waiting for may complete it. A
        // neighbouring card can report native focus while the return
        // transition is still settling; accepting it used to commit that
        // neighbour as the restored focus and cancel the retries that would
        // have re-asserted the real target.
        guard TVHomeOverlayFocusRestore.canComplete(
            cardKey,
            restoringCardID: focusWork.restoringOverlayCardID,
            lockedCardID: overlayRestoreCardID,
            acknowledgedNativeCardID: focusWork.acknowledgedNativeOverlayFocusCardID
        ) else { return }
        focusWork.restoringOverlayCardID = nil
        let generation = overlayRestoreGeneration
        TVHomeDebugTrace.log("home.completeOverlayFocusRestore start cardKey=\(cardKey) gen=\(generation)")
        DispatchQueue.main.async {
            guard overlayRestoreGeneration == generation else { return }

            TVHomeDebugTrace.log("home.completeOverlayFocusRestore done cardKey=\(cardKey)")
            var transaction = Transaction()
            transaction.animation = nil
            withTransaction(transaction) {
                overlayRestoreCardID = nil
                setFocusedCardID(cardKey)
                focusWork.acknowledgedNativeOverlayFocusCardID = nil
                if detailsPlayerRestoreGeneration == generation,
                   detailsPlayerRestoreTargetCardID == cardKey {
                    clearDetailsPlayerReturnRestore(clearExpectedFocus: false)
                    fullScreenRestoreIsDetailsOrPlayer = false
                }
            }
        }
    }

    /// The loading spinner should only replace the catalog on a genuine first
    /// load. When returning from a card the sections are already cached in the
    /// store, so we render them straight away instead of flashing the spinner.
    /// While a collection folder is still loading its rows, use the folder's own
    /// hero backdrop (if any) behind the spinner instead of a blank screen.
    private var collectionLoadingBackdropURL: String? {
        guard let raw = collectionHome?.destination.folder.heroBackdropUrl?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw
    }

    private var showsLoading: Bool {
        // Account progress is available before the add-on catalog requests
        // finish. Do not cover a ready Continue Watching row with the global
        // spinner while BetterPosters (or another large add-on) is loading.
        // Grid View filters out loading placeholders, so keep the spinner up
        // until at least one real row arrives there.
        let hasOnlyLoadingPlaceholders = homeLayout == "Grid View"
            && store.sections.allSatisfy(\.isLoadingPlaceholder)
        return isLoading
            && (store.sections.isEmpty || hasOnlyLoadingPlaceholders)
            && continueWatching.isEmpty
            && profileGateStartupFocusTarget == nil
    }

    private var initialDefaultFocusCardID: String? {
        if useTopNavigation {
            return nil
        }
        if let raw = store.lastFocusedCardID ?? focusWork.pendingOverlayRestoreCardID,
           let valid = validRestoreTarget(raw) {
            return valid
        }
        return store.lastFocusedCardID ?? focusWork.pendingOverlayRestoreCardID ?? profileGateStartupFocusTargetCardKey
    }

    private var profileGateStartupFocusTargetCardKey: String? {
        if case .card(let key, _, _) = profileGateStartupFocusTarget {
            return key
        }
        return nil
    }

    private var profileGateStartupFocusTarget: TVHomeProfileFocusTarget? {
        if homeLayout == "Grid View", heroEnabled, !gridHeroItems.isEmpty {
            return .gridHero
        }
        for (index, section) in visibleSections.enumerated() {
            // Continue Watching takes first focus even while it loads from a
            // remote source: its loading cards hold focus until the titles
            // arrive, instead of the row below taking it.
            if section.id == TVHomeSection.continueWatchingId, section.isLoadingPlaceholder {
                return .card(
                    key: TVHomeCardIdentity.placeholderKey(rowID: section.id, index: 0),
                    sectionID: section.id,
                    sectionIndex: index
                )
            }
            guard section.hasContent, !section.isLoadingPlaceholder else { continue }
            if let folder = section.collectionFolders.first {
                return .card(
                    key: TVHomeCardIdentity.folderKey(rowID: section.id, folder: folder),
                    sectionID: section.id,
                    sectionIndex: index
                )
            }
            if let item = section.items.first {
                return .card(
                    key: TVHomeCardIdentity.key(rowID: section.id, item: item),
                    sectionID: section.id,
                    sectionIndex: index
                )
            }
        }
        return nil
    }

    private var isStartupSidebarFocusHandoffPending: Bool {
        !useTopNavigation
            && isActive
            && !isFullScreenOverlayPresented
            && (isProfileFocusPending || !hasReceivedNativeHomeFocusSinceLaunch)
    }

    private var profileGateReadiness: TVProfileGateReadiness {
        guard isProfileFocusPending else {
            return .waiting(hasFocusableContent: false, targetSignature: nil)
        }
        if isFullScreenOverlayPresented { return .overlay }
        let target = profileGateStartupFocusTarget
        if let target {
            if !useTopNavigation && !hasNativeProfileFocus(for: target) {
                return .waiting(
                    hasFocusableContent: true,
                    targetSignature: target.signature
                )
            }
            return .ready(
                targetSignature: target.signature,
                storeLoaded: store.isLoaded(for: contentIdentity)
            )
        }
        let loadSettled = store.isLoaded(for: contentIdentity)
            || profileGateFailedLoadIdentity == contentIdentity
        guard loadSettled else {
            return .waiting(
                hasFocusableContent: false,
                targetSignature: nil
            )
        }
        return .empty
    }

    private var profileGateFocusRequestSignature: String {
        "\(isStartupSidebarFocusHandoffPending)|\(isProfileFocusPending)|\(isActive)|\(profileGateGeneration)|\(contentIdentity.profileId)|"
            + "\(contentIdentity.catalogRevision)|\(store.isLoaded(for: contentIdentity))|"
            + "\(profileGateFailedLoadIdentity == contentIdentity)|\(isLoading)|"
            + "\(profileGateStartupFocusTarget?.signature ?? "none")|\(isFullScreenOverlayPresented)"
    }

    private func reportProfileGateReadiness() {
        guard isProfileFocusPending, focusWork.isProfileFocusPendingNow else { return }
        TVHomeDebugTrace.log("home.reportProfileGateReadiness identity=\(contentIdentity.profileId):\(contentIdentity.catalogRevision) gen=\(profileGateGeneration) readiness=\(profileGateReadiness)")
        onProfileGateReadinessChange(contentIdentity, profileGateGeneration, profileGateReadiness)
    }

    private func acknowledgeNativeProfileCardFocus(_ cardKey: String) {
        hasReceivedNativeHomeFocusSinceLaunch = true
        guard isProfileFocusPending, focusWork.isProfileFocusPendingNow else { return }
        didNativeFocusGridHero = false
        nativeProfileFocusedCardKey = cardKey
        TVHomeDebugTrace.log("home.profileGate.nativeCardFocus key=\(cardKey) target=\(profileGateStartupFocusTarget?.signature ?? "none")")
        reportProfileGateReadiness()
    }

    private func clearNativeProfileCardFocus(_ cardKey: String) {
        if detailsPlayerRestoreExpectedFocusCardID == cardKey,
           detailsPlayerRestoreNativeFocusReachedTarget,
           !detailsPlayerRestoreNativeFocusLostTarget {
            detailsPlayerRestoreNativeFocusLostTarget = true
            focusWork.focusMovedAwayGeneration &+= 1
        }
        guard focusWork.isProfileFocusPendingNow, nativeProfileFocusedCardKey == cardKey else { return }
        nativeProfileFocusedCardKey = nil
        TVHomeDebugTrace.log("home.profileGate.nativeCardBlur key=\(cardKey)")
        reportProfileGateReadiness()
    }

    private func hasNativeProfileFocus(for target: TVHomeProfileFocusTarget) -> Bool {
        switch target {
        case .card(let key, _, _):
            return nativeProfileFocusedCardKey == key
        case .gridHero:
            return didNativeFocusGridHero || isGridHeroFocused
        }
    }

    private func maintainProfileGateFocus(
        for sections: [TVHomeSection],
        using proxy: ScrollViewProxy
    ) async {
        guard isStartupSidebarFocusHandoffPending,
              let target = profileGateStartupFocusTarget else {
            TVHomeDebugTrace.log(
                "home.maintainProfileGateFocus skip handoffPending=\(isStartupSidebarFocusHandoffPending) "
                    + "isProfileFocusPending=\(isProfileFocusPending) "
                    + "isActive=\(isActive) overlayPresented=\(isFullScreenOverlayPresented) "
                    + "target=\(profileGateStartupFocusTarget?.signature ?? "nil")"
            )
            return
        }
        let identity = contentIdentity
        let gateGeneration = profileGateGeneration
        TVHomeDebugTrace.log("home.maintainProfileGateFocus start identity=\(identity.profileId):\(identity.catalogRevision) gen=\(gateGeneration) target=\(target.signature)")
        await Task.yield()
        var attempt = 0
        var postGateAttempts = 0
        while !Task.isCancelled {
            guard !Task.isCancelled,
                  isStartupSidebarFocusHandoffPending,
                  contentIdentity == identity,
                  profileGateGeneration == gateGeneration,
                  profileGateStartupFocusTarget == target else {
                TVHomeDebugTrace.log("home.maintainProfileGateFocus loop end attempt=\(attempt) handoff=\(isStartupSidebarFocusHandoffPending) active=\(isActive) targetMatch=\(profileGateStartupFocusTarget == target)")
                return
            }
            if hasNativeProfileFocus(for: target) || (!isProfileFocusPending && hasReceivedNativeHomeFocusSinceLaunch) {
                TVHomeDebugTrace.log("home.maintainProfileGateFocus target acknowledged attempt=\(attempt) target=\(target.signature)")
                if !isProfileFocusPending { return }
                try? await Task.sleep(nanoseconds: 600_000_000)
                continue
            }
            if !isProfileFocusPending {
                guard postGateAttempts < 12 else { return }
                postGateAttempts += 1
            }

            switch target {
            case .gridHero:
                TVHomeDebugTrace.log("home.maintainProfileGateFocus setting gridHero focus attempt=\(attempt)")
                var transaction = Transaction()
                transaction.animation = nil
                withTransaction(transaction) {
                    proxy.scrollTo("home-grid-hero-top", anchor: .top)
                }
                gridHeroFocusRequestGeneration &+= 1
            case .card(let key, let sectionID, let sectionIndex):
                guard sections.contains(where: { $0.id == sectionID }) else {
                    TVHomeDebugTrace.log("home.maintainProfileGateFocus sectionID=\(sectionID) not in sections attempt=\(attempt)")
                    return
                }
                TVHomeDebugTrace.log("home.maintainProfileGateFocus setting focus to cardKey=\(key) sectionID=\(sectionID) row=\(sectionIndex) attempt=\(attempt)")
                // Drop any progressive first-focus lock; this final target must
                // be free to acknowledge through its real row callback.
                pendingInitialFocusCardKey = nil
                focusedRowIndex = sectionIndex
                focusedSectionId = sectionID
                rowScrollStore.setIndex(0, for: sectionID)
                var transaction = Transaction()
                transaction.animation = nil
                withTransaction(transaction) {
                    proxy.scrollTo(sectionID, anchor: .top)
                    forceSetFocusedCardID(key)
                }
            }

            let retryDelay: UInt64 = attempt < 8 ? 150_000_000 : 600_000_000
            attempt += 1
            try? await Task.sleep(nanoseconds: retryDelay)
        }
    }

    // MARK: - Back Navigation (Two-Step Exit Command)

    private var currentBackAction: TVHomeBackAction {
        let hasHero = (homeLayout == "Grid View" && heroEnabled && !gridHeroItems.isEmpty)

        let currentSection: TVHomeSection? = {
            if let focusedCardID = currentFocusedCardID,
               let matched = visibleSections.first(where: { focusedCardID.hasPrefix("\($0.id)\u{1}") }) {
                return matched
            }
            if let focusedSectionId {
                return visibleSections.first(where: { $0.id == focusedSectionId })
            }
            return nil
        }()

        let currentRowFirstCardKey: String? = {
            guard let currentSection else { return nil }
            if let folder = currentSection.collectionFolders.first {
                return TVHomeCardIdentity.folderKey(rowID: currentSection.id, folder: folder)
            }
            if let item = currentSection.items.first {
                return TVHomeCardIdentity.key(rowID: currentSection.id, item: item)
            }
            return nil
        }()

        let currentRowScrollIndex: Int = {
            guard let currentSection else { return 0 }
            return rowScrollStore.index(for: currentSection.id)
        }()

        let continueWatchingSection = visibleSections.first(where: {
            $0.id == TVHomeSection.continueWatchingId && $0.hasContent && !$0.isLoadingPlaceholder
        })
        let topSection = continueWatchingSection ?? visibleSections.first(where: {
            $0.hasContent && !$0.isLoadingPlaceholder
        })

        let topTargetCardKey: String? = {
            guard let topSection else { return nil }
            let savedIndex = rowScrollStore.index(for: topSection.id)
            if !topSection.collectionFolders.isEmpty {
                let clamped = min(max(savedIndex, 0), topSection.collectionFolders.count - 1)
                return TVHomeCardIdentity.folderKey(rowID: topSection.id, folder: topSection.collectionFolders[clamped])
            }
            if !topSection.items.isEmpty {
                let clamped = min(max(savedIndex, 0), topSection.items.count - 1)
                return TVHomeCardIdentity.key(rowID: topSection.id, item: topSection.items[clamped])
            }
            return nil
        }()

        return TVHomeBackNavigation.determineAction(
            focusedCardID: currentFocusedCardID,
            currentSectionID: currentSection?.id,
            currentRowFirstCardKey: currentRowFirstCardKey,
            currentRowScrollIndex: currentRowScrollIndex,
            isGridHeroFocused: isGridHeroFocused,
            hasGridHero: hasHero,
            continueWatchingOrTopSectionID: topSection?.id,
            continueWatchingOrTopTargetCardKey: topTargetCardKey
        )
    }

    /// Two-step Back toggle:
    /// 1. First press returns to the beginning (index 0) of the current catalog row without affecting vertical scroll.
    /// 2. Second press moves to Continue Watching (or top row) preserving its horizontal scroll position.
    /// 3. Once at the beginning of Continue Watching / Top (or on Grid Hero), Back is not consumed, allowing
    ///    the enclosing TabView to reveal the sidebar.
    private var canHandleExitCommand: Bool {
        guard isActive,
              isEnabled,
              !isFullScreenOverlayPresented,
              overlayRestoreCardID == nil,
              focusWork.restoringOverlayCardID == nil,
              browsingSection == nil
        else { return false }

        // Collection surfaces (overlay dismiss, transient pop, sidebar tab) must
        // consume Back even while still loading, so it returns to Home / pops
        // instead of bubbling to the sidebar and the app's exit guard.
        if onCollectionExitCommand != nil { return true }
        if onReturnToHome != nil { return true }
        guard !showsLoading else { return false }
        return currentBackAction != .exitToSidebar
    }

    private func handleBackCommand() {
        if let onCollectionExitCommand {
            TVHomeDebugTrace.log("home.handleBackCommand collectionExit")
            onCollectionExitCommand()
            return
        }
        let action = currentBackAction
        TVHomeDebugTrace.log("home.handleBackCommand action=\(action)")
        switch action {
        case .returnToRowBeginning(let sectionID, let cardKey):
            returnFocusToRowBeginning(sectionID: sectionID, cardKey: cardKey)
        case .moveToContinueWatchingOrTop(let sectionID, let cardKey):
            moveFocusToContinueWatchingOrTop(sectionID: sectionID, cardKey: cardKey)
        case .focusGridHero:
            focusGridHeroSlideshow()
        case .exitToSidebar:
            onReturnToHome?()
        }
    }

    private func scrollHomeToTop() {
        handleBackCommand()
    }

    /// tvOS fast-scrolls a long scroll view once a direction is held: it moves focus to its
    /// index at the scroll view's edge and scrolls the view itself, then gives focus to an item
    /// where it stopped. Home's scroll view reaches past the screen, so the index is off screen,
    /// and Home builds only the rows around the focused one: holding Up from the bottom left
    /// focus on the index while Home scrolled to the top past rows that were never built, and
    /// when it stopped there was no card on screen to take focus. Home showed only the hero and
    /// answered nothing. Now the rows around the one on screen are built as it scrolls, and if
    /// the scroll still ends with nothing focused, focus goes to that row's card.
    private func handleSystemFastScroll(_ event: TVSystemFastScrollEvent) {
        switch event {
        case .began:
            TVHomeDebugTrace.log("home.systemFastScroll began row=\(focusedRowIndex)")
            focusWork.upwardFocusTask?.cancel()
            focusWork.systemScrollEndTask?.cancel()
        case .offset(let y):
            guard let row = homeRowIndex(atOffset: y), row != systemScrollRowIndex else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { systemScrollRowIndex = row }
        case .ended(let focusLanded):
            let row = systemScrollRowIndex
            TVHomeDebugTrace.log("home.systemFastScroll ended landed=\(focusLanded) row=\(row.map(String.init) ?? "nil")")
            focusWork.systemScrollEndTask?.cancel()
            focusWork.systemScrollEndTask = Task { @MainActor in
                // A card that took focus records its row first; the rows stay built till then.
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                // Only when it ended on nothing and nothing has taken focus since (not the
                // sidebar either).
                if !focusLanded, currentFocusedCardID == nil,
                   isActive, !isFullScreenOverlayPresented,
                   let row, let target = focusTarget(nearRow: row) {
                    TVHomeDebugTrace.log("home.systemFastScroll refocus section=\(target.sectionID) card=\(target.cardKey)")
                    moveFocusToContinueWatchingOrTop(sectionID: target.sectionID, cardKey: target.cardKey)
                }
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { systemScrollRowIndex = nil }
            }
        }
    }

    /// The row whose top is at or just above offset `y` of Home's scroll view.
    private func homeRowIndex(atOffset y: CGFloat) -> Int? {
        let sections = visibleSections
        guard !sections.isEmpty else { return nil }
        let inset = (focusWork.verticalScrollBox.scrollView ?? TVHomeVerticalScroll.scrollView)?
            .adjustedContentInset.top ?? 0
        var row = 0
        for (index, section) in sections.enumerated() {
            guard let top = targetTop(for: section.id) else { continue }
            if top - inset <= y + 1 { row = index } else { break }
        }
        return row
    }

    /// The card focus goes back to in the row nearest `row` that has cards: the one its row
    /// was left on.
    private func focusTarget(nearRow row: Int) -> (sectionID: String, cardKey: String)? {
        let sections = visibleSections
        guard !sections.isEmpty else { return nil }
        let start = min(max(row, 0), sections.count - 1)
        let order = [start] + (1..<sections.count).flatMap { [start - $0, start + $0] }
        for index in order where sections.indices.contains(index) {
            let section = sections[index]
            guard !section.isLoadingPlaceholder else { continue }
            let saved = rowScrollStore.index(for: section.id)
            if !section.collectionFolders.isEmpty {
                let folder = section.collectionFolders[min(max(saved, 0), section.collectionFolders.count - 1)]
                return (section.id, TVHomeCardIdentity.folderKey(rowID: section.id, folder: folder))
            }
            if !section.items.isEmpty {
                let item = section.items[min(max(saved, 0), section.items.count - 1)]
                return (section.id, TVHomeCardIdentity.key(rowID: section.id, item: item))
            }
        }
        return nil
    }

    private func targetTop(for sectionID: String) -> CGFloat? {
        if let knownTop = focusWork.rowTops[sectionID] {
            return knownTop
        }
        let sections = visibleSections
        guard let targetIdx = sections.firstIndex(where: { $0.id == sectionID }) else { return nil }
        var currentTop: CGFloat = TVHomeLayout.rowsTopPadding
        if sessionNeedsReauthentication && !isBannerDismissed {
            currentTop += 90 + TVHomeLayout.sectionSpacing
        }
        for i in 0..<targetIdx {
            let sec = sections[i]
            let height = focusWork.rowHeights[sec.id] ?? estimatedHeight(for: sec)
            currentTop += height + TVHomeLayout.sectionSpacing
        }
        focusWork.rowTops[sectionID] = currentTop
        return currentTop
    }

    /// Puts row `sectionID` at the top of Home, where scrollTo(_:anchor: .top) would, with a Core
    /// Animation move of Home's UIKit scroll view (as the rows move). Home's SwiftUI scroll
    /// animation was worked out on the main thread frame by frame, and stalled with the work of
    /// the move (the hero, the rows being built). False until the row's place is known (then
    /// SwiftUI scrolls, as before).
    private func moveHome(to sectionID: String, fast: Bool, animated: Bool = true) -> Bool {
        guard let scrollView = focusWork.verticalScrollBox.scrollView ?? TVHomeVerticalScroll.scrollView,
              scrollView.window != nil,
              let top = targetTop(for: sectionID)
        else { return false }
        let target = TVScrollMove.clamped(
            CGPoint(x: scrollView.contentOffset.x, y: top - scrollView.adjustedContentInset.top),
            in: scrollView
        )
        focusWork.verticalScrollBox.hold(
            target.y,
            axis: .vertical,
            for: animated ? (fast ? 0.35 : 0.45) : 0.25
        )
        TVScrollMove.move(
            scrollView,
            to: target,
            animated: animated,
            duration: fast ? 0.18 : 0.3
        )
        return true
    }

    private func returnFocusToRowBeginning(sectionID: String, cardKey: String) {
        TVHomeDebugTrace.log("home.returnFocusToRowBeginning section=\(sectionID) cardKey=\(cardKey)")
        focusWork.upwardFocusTask?.cancel()
        focusWork.landscapeScheduler.cancel()
        landscapeFocusedId = nil
        pendingInitialFocusCardKey = nil

        armReturnFocusAnimationSuppression()
        store.lastFocusedCardID = cardKey
        rowScrollStore.setIndex(0, for: sectionID)

        overlayRestoreGeneration &+= 1
        overlayRestoreCardID = cardKey
        restoreOverlayFocus(to: cardKey, generation: overlayRestoreGeneration)

        guard let section = visibleSections.first(where: { $0.id == sectionID }) else { return }
        if let folder = section.collectionFolders.first {
            settleFolderFocus(folder, in: sectionID)
        } else if let meta = section.items.first {
            settleCatalogFocus(on: meta, in: sectionID)
            scheduleLandscapeFocus(cardKey: cardKey)
        }
    }

    private func moveFocusToContinueWatchingOrTop(sectionID: String, cardKey: String) {
        TVHomeDebugTrace.log("home.moveFocusToContinueWatchingOrTop section=\(sectionID) cardKey=\(cardKey)")
        focusWork.upwardFocusTask?.cancel()
        focusWork.landscapeScheduler.cancel()
        landscapeFocusedId = nil
        pendingInitialFocusCardKey = nil

        armReturnFocusAnimationSuppression()
        targetScrollToTopSectionId = sectionID
        scrollToTopGeneration &+= 1

        let previousRowIndex = focusedRowIndex
        if let rowIndex = visibleSections.firstIndex(where: { $0.id == sectionID }) {
            focusedRowIndex = rowIndex
        } else {
            focusedRowIndex = 0
        }
        stageRowBuildsAfterJump(from: previousRowIndex, to: focusedRowIndex)
        settledRowIndex = focusedRowIndex
        focusedSectionId = sectionID

        store.lastFocusedCardID = cardKey
        overlayRestoreGeneration &+= 1
        overlayRestoreCardID = cardKey
        restoreOverlayFocus(to: cardKey, generation: overlayRestoreGeneration)

        // Preserve horizontal scroll: do NOT reset rowScrollStore index to 0
        guard let section = visibleSections.first(where: { $0.id == sectionID }) else { return }
        let savedIndex = rowScrollStore.index(for: sectionID)
        if !section.collectionFolders.isEmpty {
            let folderIndex = min(max(savedIndex, 0), section.collectionFolders.count - 1)
            let folder = section.collectionFolders[folderIndex]
            settleFolderFocus(folder, in: sectionID)
        } else if !section.items.isEmpty {
            let itemIndex = min(max(savedIndex, 0), section.items.count - 1)
            let item = section.items[itemIndex]
            settleCatalogFocus(on: item, in: sectionID)
            scheduleLandscapeFocus(cardKey: cardKey)
        }
    }

    /// Back from a row far down jumps Home to the top, where none of the rows near it is built.
    /// Built at once (the focused row and up to three more), they held the main thread for 350 ms;
    /// now the focused row comes first and a row more every 120 ms, as when Home comes up.
    private func stageRowBuildsAfterJump(from oldIndex: Int, to newIndex: Int) {
        guard abs(oldIndex - newIndex) > 3 else { return }
        focusWork.rowStageTask?.cancel()
        focusWork.isStagingRowsAfterJump = true
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { rowBuildReach = -1 }
        focusWork.rowStageTask = Task { @MainActor in
            for reach in 0...3 {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { rowBuildReach = reach }
            }
            focusWork.isStagingRowsAfterJump = false
        }
    }

    /// `keepsSlide`: back from Details or the player the hero opened, it stays on that slide.
    private func focusGridHeroSlideshow(keepsSlide: Bool = false) {
        TVHomeDebugTrace.log("home.focusGridHeroSlideshow keepsSlide=\(keepsSlide)")
        focusWork.upwardFocusTask?.cancel()
        focusWork.landscapeScheduler.cancel()
        landscapeFocusedId = nil
        pendingInitialFocusCardKey = nil

        targetScrollToTopSectionId = nil
        let previousRowIndex = focusedRowIndex
        stageRowBuildsAfterJump(from: previousRowIndex, to: 0)
        settledRowIndex = 0
        focusedRowIndex = 0
        focusedSectionId = nil
        setFocusedCardID(nil)
        store.lastFocusedCardID = nil
        if !keepsSlide { gridHeroIndex = 0 }
        isGridHeroFocused = true
        gridHeroFocusRequestGeneration &+= 1
        scrollToTopGeneration &+= 1
    }

    private var firstFocusableSectionId: String? {
        visibleSections.first { $0.hasContent && !$0.isLoadingPlaceholder }?.id
    }

    /// Composite key of the card that should grab focus when the rows appear.
    /// On a fresh load that's the first card; when returning from details it's
    /// the card the user left on (persisted in the store), so focus lands back
    /// exactly where it was — the same behaviour as coming out of the menu.
    private var initialFocusCardKey: String? {
        guard !didRequestInitialCardFocus else { return nil }
        if let pendingInitialFocusCardKey {
            return pendingInitialFocusCardKey
        }
        if let saved = store.lastFocusedCardID {
            return saved
        }
        // Continue Watching is still loading from a remote source. It is the
        // row that takes first focus, so wait for it rather than settle on the
        // row below and leave the user there when it arrives.
        if visibleSections.contains(where: {
            $0.id == TVHomeSection.continueWatchingId && $0.isLoadingPlaceholder
        }) {
            return nil
        }
        // In a collection, wait for the first row if it is still a loading
        // placeholder so faster lower rows don't yank initial focus downward.
        if collectionHome != nil, visibleSections.first?.isLoadingPlaceholder == true {
            return nil
        }
        guard let section = visibleSections.first(where: {
            $0.hasContent && !$0.isLoadingPlaceholder
        }) else { return nil }
        if let folder = section.collectionFolders.first {
            return TVHomeCardIdentity.folderKey(rowID: section.id, folder: folder)
        }
        guard let first = section.items.first else { return nil }
        return TVHomeCardIdentity.key(rowID: section.id, item: first)
    }

    /// The vertical ScrollView can consume a single Up command while its
    /// previous lazy row is still outside the viewport. Defer the fallback
    /// briefly so native focus gets first chance to handle the command; if the
    /// focused card is unchanged, move to the previous row exactly once.
    private func scheduleUpwardFocusFallback(
        from rowIndex: Int,
        sectionID: String,
        expectedCardKey: String?,
        using proxy: ScrollViewProxy
    ) {
        guard rowIndex > 0,
              isActive,
              !isFullScreenOverlayPresented,
              focusWork.restoringOverlayCardID == nil
        else { return }

        focusWork.upwardFocusTask?.cancel()
        focusWork.upwardFocusTask = Task { @MainActor in
            defer { self.focusWork.upwardFocusTask = nil }
            await Task.yield()
            guard !Task.isCancelled,
                  self.isActive,
                  !self.isFullScreenOverlayPresented,
                  self.focusWork.restoringOverlayCardID == nil,
                  self.focusedSectionId == sectionID,
                  expectedCardKey == nil || self.currentFocusedCardID == expectedCardKey
            else { return }

            self.moveFocusToPreviousHomeRow(from: rowIndex, using: proxy)
        }
    }

    private func moveFocusToPreviousHomeRow(from rowIndex: Int, using proxy: ScrollViewProxy) {
        guard isActive,
              !isFullScreenOverlayPresented,
              focusWork.restoringOverlayCardID == nil
        else { return }

        let sections = visibleSections
        let previousIndex = rowIndex - 1
        guard sections.indices.contains(previousIndex) else { return }
        let previousSection = sections[previousIndex]
        let savedIndex = rowScrollStore.index(for: previousSection.id)

        let targetCardKey: String?
        if !previousSection.collectionFolders.isEmpty {
            let folderIndex = min(max(savedIndex, 0), previousSection.collectionFolders.count - 1)
            let folder = previousSection.collectionFolders[folderIndex]
            targetCardKey = TVHomeCardIdentity.folderKey(
                rowID: previousSection.id,
                folder: folder
            )
            settleFolderFocus(folder, in: previousSection.id)
        } else if !previousSection.items.isEmpty {
            let itemIndex = min(max(savedIndex, 0), previousSection.items.count - 1)
            let item = previousSection.items[itemIndex]
            let cardKey = TVHomeCardIdentity.key(
                rowID: previousSection.id,
                item: item
            )
            targetCardKey = cardKey
            settleCatalogFocus(on: item, in: previousSection.id)
            scheduleLandscapeFocus(cardKey: cardKey)
        } else {
            targetCardKey = nil
        }

        focusedSectionId = previousSection.id
        focusedRowIndex = previousIndex
        recordFocusTransition()

        let animation = (isFastScrolling || fastNavigation)
            ? TVHomeLayout.fastVerticalScrollAnimation
            : TVHomeLayout.verticalScrollAnimation
        focusWork.verticalScrollBox.releaseHold()
        withAnimation(animation) {
            proxy.scrollTo(previousSection.id, anchor: .top)
        }

        if let targetCardKey {
            store.lastFocusedCardID = targetCardKey
            setFocusedCardID(targetCardKey)
        }
    }

    private func isHomeRowMaterialized(at index: Int, id: String) -> Bool {
        let isInBuildWindow = (index >= focusedRowIndex - min(3, max(0, rowBuildReach))
                && index <= focusedRowIndex + min(3, rowBuildReach + 2))
            || ((rowBuildReach >= 3 || focusWork.isStagingRowsAfterJump)
                && abs(index - settledRowIndex) <= 4)
        return isInBuildWindow
            || (abs(index - focusedRowIndex) <= 8 && focusWork.rowsBuiltDuringRun.contains(id))
            || systemScrollRowIndex.map { abs(index - $0) <= 3 } == true
    }

    @ViewBuilder
    private func homeSectionRow(
        index: Int,
        section: TVHomeSection,
        horizontalEdgeInset: CGFloat,
        verticalScrollProxy: ScrollViewProxy,
        showsSharedLoadingSpinner: Bool
    ) -> some View {
        if section.isLoadingPlaceholder {
            TVLoadingCatalogRow(
                id: section.id,
                title: section.title,
                tileShape: effectiveTileShape(for: section),
                requestsFocus: false,
                addonName: section.addonName,
                showAddonName: catalogAddonNames,
                showsSharedLoadingSpinner: showsSharedLoadingSpinner,
                horizontalEdgeInset: horizontalEdgeInset,
                initialScrollIndex: rowScrollStore.index(for: section.id),
                onScrollIndexChange: { newIndex in
                    rowScrollStore.setIndex(newIndex, for: section.id)
                },
                externalFocus: cardFocusBinding,
                onFocus: { placeholderIndex in
                    focusWork.upwardFocusTask?.cancel()
                    recordFocusTransition()
                    let cardKey = TVHomeCardIdentity.placeholderKey(rowID: section.id, index: placeholderIndex)
                    noteRowCardFocus(cardKey)
                    if let pending = pendingInitialFocusCardKey, pending != cardKey {
                        TVHomeDebugTrace.log(
                            "home.focus ignoring transient focus on placeholder \(cardKey) while pending=\(pending)"
                        )
                        return
                    }
                    let changedRow = focusedSectionId != section.id || focusedRowIndex != index
                    TVHomeDebugTrace.log(
                        "🎯 [PLACEHOLDER_ROW_FOCUS] section=\(section.id) targetRow=\(index) currentRow=\(focusedRowIndex) changedRow=\(changedRow) isFastScrolling=\(isFastScrolling)"
                    )
                    focusedSectionId = section.id
                    if changedRow {
                        focusedRowIndex = index
                        let animation = (isFastScrolling || fastNavigation)
                            ? TVHomeLayout.fastVerticalScrollAnimation
                            : TVHomeLayout.verticalScrollAnimation
                        TVHomeDebugTrace.log("🚀 [SCROLL_TO] section=\(section.id) anchor=top anim=\(isFastScrolling || fastNavigation ? "FAST" : "NORMAL")")
                        if !moveHome(to: section.id, fast: isFastScrolling || fastNavigation) {
                            focusWork.verticalScrollBox.releaseHold()
                            withAnimation(animation) {
                                verticalScrollProxy.scrollTo(section.id, anchor: .top)
                            }
                        }
                    } else {
                        scrollViewportImmediately(
                            proxy: verticalScrollProxy,
                            sectionID: section.id,
                            anchor: .top
                        )
                    }
                    noteCardFocusEcho(cardKey)
                    store.lastFocusedCardID = cardKey
                    store.prioritizeDeferredCatalogRow(sectionID: section.id)
                },
            )
            .equatable()
            .frame(
                height: estimatedHeight(for: section),
                alignment: .topLeading
            )
            .id(section.id)
        } else if !section.collectionFolders.isEmpty {
            TVCollectionFolderRow(
                id: section.id,
                title: section.title,
                showsSectionTitle: true,
                horizontalEdgeInset: horizontalEdgeInset,
                cardSizeRaw: cardAppearance.cardSize,
                folders: section.collectionFolders,
                initialScrollIndex: rowScrollStore.index(for: section.id),
                onScrollIndexChange: { newIndex in
                    rowScrollStore.setIndex(newIndex, for: section.id)
                },
                initialFocusCardKey: rowInitialFocusCardKey(section.id),
                externalFocus: cardFocusBinding,
                ownsCardFocus: usesRowFocus,
                focusRequest: rowFocusRequest.forRow(section.id),
                restrictFocusToCardKey: rowFocusRestriction(section.id),
                retainFocusAppearanceForCardKey: activeFocusRestrictionCardID,
                suppressFocusAnimations: rowSuppressesReturnFocusAnimations(section.id),
                onInitialFocusRequested: {
                    didRequestInitialCardFocus = true
                },
                onFocus: { folder in
                    focusWork.upwardFocusTask?.cancel()
                    recordFocusTransition()
                    let cardKey = TVHomeCardIdentity.folderKey(rowID: section.id, folder: folder)
                    noteRowCardFocus(cardKey)
                    acknowledgeNativeProfileCardFocus(cardKey)
                    if let pending = pendingInitialFocusCardKey, pending != cardKey {
                        TVHomeDebugTrace.log(
                            "home.focus ignoring transient focus on folder \(cardKey) while pending=\(pending)"
                        )
                        return
                    }
                    acknowledgeNativeOverlayFocusRestore(for: cardKey)
                    let changedRow = focusedSectionId != section.id || focusedRowIndex != index
                    TVHomeDebugTrace.log(
                        "🎯 [FOLDER_ROW_FOCUS] section=\(section.id) targetRow=\(index) currentRow=\(focusedRowIndex) changedRow=\(changedRow) isFastScrolling=\(isFastScrolling)"
                    )
                    focusedSectionId = section.id
                    if changedRow {
                        focusedRowIndex = index
                        if suppressReturnFocusAnimations || pendingInitialFocusCardKey != nil {
                            scrollViewportImmediately(
                                proxy: verticalScrollProxy,
                                sectionID: section.id,
                                anchor: .top
                            )
                        } else {
                            let animation = (isFastScrolling || fastNavigation)
                                ? TVHomeLayout.fastVerticalScrollAnimation
                                : TVHomeLayout.verticalScrollAnimation
                            TVHomeDebugTrace.log("🚀 [SCROLL_TO] section=\(section.id) anchor=top anim=\(isFastScrolling || fastNavigation ? "FAST" : "NORMAL")")
                            if !moveHome(to: section.id, fast: isFastScrolling || fastNavigation) {
                                focusWork.verticalScrollBox.releaseHold()
                                withAnimation(animation) {
                                    verticalScrollProxy.scrollTo(section.id, anchor: .top)
                                }
                            }
                        }
                    } else {
                        scrollViewportImmediately(
                            proxy: verticalScrollProxy,
                            sectionID: section.id,
                            anchor: .top
                        )
                    }
                    noteCardFocusEcho(cardKey)
                    settleFolderFocus(folder, in: section.id)
                },
                onBlur: { folder in
                    noteRowCardBlur(TVHomeCardIdentity.folderKey(rowID: section.id, folder: folder))
                    clearNativeProfileCardFocus(
                        TVHomeCardIdentity.folderKey(rowID: section.id, folder: folder)
                    )
                },
                onSelect: { folder in
                    openCollectionFolderFromHome(
                        folder: folder,
                        sectionTitle: section.title,
                        restoreCardID: TVHomeCardIdentity.folderKey(rowID: section.id, folder: folder)
                    )
                },
            )
            .equatable()
            // Outside the row: while focus is put back on a card in another row, this row
            // is locked out as a whole instead of each of its cards (see `rowFocusRestriction`).
            .disabled(isRowLockedOut(section.id))
            .frame(
                height: estimatedHeight(for: section),
                alignment: .topLeading
            )
            .id(section.id)
        } else {
            TVCatalogRow(
                id: section.id,
                customPosterScreen: collectionHome == nil ? .home : .collections,
                title: section.title,
                addonName: section.addonName,
                showAddonName: catalogAddonNames,
                showsSectionTitle: true,
                horizontalEdgeInset: horizontalEdgeInset,
                cardSizeRaw: cardAppearance.cardSize,
                items: section.items,
                progressByItemId: (section.id == TVHomeSection.continueWatchingId || section.id == TVHomeSection.upcomingId)
                    ? continueWatchingByMetaId : [:],
                revealableNextEpisodeMetaIDs:
                    (section.id == TVHomeSection.continueWatchingId || section.id == TVHomeSection.upcomingId)
                    ? revealableNextEpisodeMetaIDs : [],
                calendarLabelsByItemId: section.id == TVHomeSection.calendarTodayId ? calendarToday.labels : [:],
                collectionOriginsByItemId: collectionHome == nil && section.id == TVHomeSection.continueWatchingId
                    ? continueWatchingOrigins : [:],
                watchedTitleKeys: watchedTitleKeys,
                initialScrollIndex: rowScrollStore.index(for: section.id),
                onScrollIndexChange: { newIndex in
                    rowScrollStore.setIndex(newIndex, for: section.id)
                },
                            initialFocusCardKey: rowInitialFocusCardKey(section.id),
                            landscapeFocusedId: landscapeFocusedId(for: section.id),
                            explicitTileShape: effectiveTileShape(for: section),
                            externalFocus: cardFocusBinding,
                            ownsCardFocus: usesRowFocus,
                            focusRequest: rowFocusRequest.forRow(section.id),
                            stagesCardBuild: abs(index - focusedRowIndex) > 2
                                || (index != focusedRowIndex && (isFastScrolling || fastNavigation || focusWork.isStagingRowsAfterJump)),
                            restrictFocusToCardKey: rowFocusRestriction(section.id),
                            retainFocusAppearanceForCardKey: activeFocusRestrictionCardID,
                suppressFocusAnimations: rowSuppressesReturnFocusAnimations(section.id),
                onInitialFocusRequested: {
                    didRequestInitialCardFocus = true
                },
                onFocus: { meta in
                    focusWork.upwardFocusTask?.cancel()
                    recordFocusTransition()
                    let focusStarted = TVHomeDebugTrace.now()
                    let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: meta)
                    noteRowCardFocus(cardKey)
                    acknowledgeNativeProfileCardFocus(cardKey)
                    if let pending = pendingInitialFocusCardKey, pending != cardKey {
                        TVHomeDebugTrace.log(
                            "home.focus ignoring transient focus on \(cardKey) while pending=\(pending)"
                        )
                        return
                    }
                    acknowledgeNativeOverlayFocusRestore(for: cardKey)
                    let changedRow = focusedSectionId != section.id || focusedRowIndex != index
                    TVHomeDebugTrace.log(
                        "home.focus.begin section=\(section.id) meta=\(meta.id) changedRow=\(changedRow) fromRow=\(focusedRowIndex) toRow=\(index)"
                    )
                    focusedSectionId = section.id
                    if changedRow {
                        focusedRowIndex = index
                        if suppressReturnFocusAnimations || pendingInitialFocusCardKey != nil {
                            scrollViewportImmediately(
                                proxy: verticalScrollProxy,
                                sectionID: section.id,
                                anchor: .top
                            )
                        } else {
                            let animation = (isFastScrolling || fastNavigation)
                                ? TVHomeLayout.fastVerticalScrollAnimation
                                : TVHomeLayout.verticalScrollAnimation
                            TVHomeDebugTrace.log(
                                "🚀 [SCROLL_TO] section=\(section.id) anchor=top fromRow=\(focusedRowIndex) toRow=\(index) anim=\(isFastScrolling || fastNavigation ? "FAST(0.18s)" : "NORMAL(0.28s)")"
                            )
                            if !moveHome(to: section.id, fast: isFastScrolling || fastNavigation) {
                                focusWork.verticalScrollBox.releaseHold()
                                withAnimation(animation) {
                                    verticalScrollProxy.scrollTo(section.id, anchor: .top)
                                }
                            }
                        }
                    } else {
                        scrollViewportImmediately(
                            proxy: verticalScrollProxy,
                            sectionID: section.id,
                            anchor: .top
                        )
                    }
                    noteCardFocusEcho(cardKey)
                    settleCatalogFocus(on: meta, in: section.id)
                    scheduleLandscapeFocus(cardKey: cardKey)
                    TVHomeDebugTrace.log(
                        "home.focus.end section=\(section.id) meta=\(meta.id) ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: focusStarted))"
                    )
                },
                onBlur: { meta in
                    noteRowCardBlur(TVHomeCardIdentity.key(rowID: section.id, item: meta))
                    clearLandscapeFocus(cardKey: TVHomeCardIdentity.key(rowID: section.id, item: meta))
                    clearNativeProfileCardFocus(TVHomeCardIdentity.key(rowID: section.id, item: meta))
                },
                onApproachEnd: { meta in
                    let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: meta)
                    if let pending = pendingInitialFocusCardKey, pending != cardKey {
                        return
                    }
                    guard !suppressReturnFocusAnimations else { return }
                    loadMoreSectionIfNeeded(
                        sectionId: section.id, currentItem: meta)
                },
                onSelect: { meta in
                    let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: meta)
                    if section.id == TVHomeSection.iptvLiveHomeId {
                        let rawID = meta.id.hasPrefix(IPTVHomeLiveSnapshotStore.homeMetaIDPrefix)
                            ? String(meta.id.dropFirst(IPTVHomeLiveSnapshotStore.homeMetaIDPrefix.count))
                            : meta.id
                        prepareForOverlayPresentation(restoreCardID: cardKey)
                        onOpenLiveTVHomeChannel?(rawID)
                    } else if section.id == TVHomeSection.calendarTodayId {
                        openCalendarTodayCard(meta, restoreCardID: cardKey)
                    } else if (section.id == TVHomeSection.continueWatchingId || section.id == TVHomeSection.upcomingId),
                        let item = continueWatchingByMetaId[meta.id]
                    {
                        if ContinueWatchingSelectAction.current().opensDetails(for: item) {
                            navigateToDetailsFromHome(
                                id: meta.id,
                                type: meta.type,
                                restoreCardID: cardKey,
                                preserveCollectionOrigin: !ContinueWatchingSortPolicy.isUpcomingItem(item)
                            )
                        } else {
                            prepareForOverlayPresentation(restoreCardID: cardKey)
                            onResumePlayback(item)
                        }
                    } else {
                        navigateToDetailsFromHome(
                            id: meta.id,
                            type: meta.type,
                            restoreCardID: cardKey
                        )
                    }
                },
                onLongPress: longPressHandler(for: section.id),
                onOpenDetails: { meta in
                    let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: meta)
                    navigateToDetailsFromHome(
                        id: meta.id,
                        type: meta.type,
                        restoreCardID: cardKey,
                        preserveCollectionOrigin: section.id == TVHomeSection.continueWatchingId
                    )
                },
                onPlayContinueWatchingManually: { item in
                    let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: item.meta)
                    prepareForOverlayPresentation(restoreCardID: cardKey)
                    onPlayContinueWatchingManually?(item)
                },
                onStartContinueWatchingFromBeginning: { item in
                    let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: item.meta)
                    prepareForOverlayPresentation(restoreCardID: cardKey)
                    onStartContinueWatchingFromBeginning?(item)
                },
                onRemoveFromContinueWatching: onRemoveFromContinueWatching,
                onRefreshCatalog: { refreshHomeSection(sectionId: section.id) }
            )
            .equatable()
            // Outside the row: while focus is put back on a card in another row, this row
            // is locked out as a whole instead of each of its cards (see `rowFocusRestriction`).
            .disabled(isRowLockedOut(section.id))
            .frame(
                height: estimatedHeight(for: section),
                alignment: .topLeading
            )
            .id(section.id)
        }
    }

    /// Stable, small signature for progressive row publication. It lets the
    /// lazy viewport retry saved-focus preparation without comparing metadata
    /// arrays or rebuilding work for every card.
    private var initialFocusContentSignature: String {
        "\(store.hasLoaded)_\(store.sectionsRevision)_\(continueWatchingVisible ? continueWatchingMetas.count : 0)_\(continueWatchingVisible ? upcomingMetas.count : 0)"
            + "_\(homeCalendarToday ? calendarToday.metas.count : 0)"
    }

    /// Finds a card's section and item index without assuming that section or
    /// card IDs contain no separators. The lazy vertical stack must know the
    /// distant section before its card can run the initial-focus callback.
    private func focusLocation(
        for focusKey: String,
        in sections: [TVHomeSection]
    ) -> (sectionIndex: Int, sectionID: String, cardIndex: Int)? {
        for (sectionIndex, section) in sections.enumerated() {
            let prefix = "\(section.id)\u{1}"
            guard focusKey.hasPrefix(prefix) else { continue }

            if let cardIndex = section.collectionFolders.firstIndex(where: { TVHomeCardIdentity.folderKey(rowID: section.id, folder: $0) == focusKey }) {
                return (sectionIndex, section.id, cardIndex)
            }
            if homeLayout == "Grid View",
               section.collectionFolders.isEmpty,
               section.id != TVHomeSection.continueWatchingId,
               section.id != TVHomeSection.upcomingId,
               section.id != TVHomeSection.calendarTodayId {
                let seeAllKey = "\(section.id)\u{1}\(TVHomeGridLayout.seeAllID)"
                if TVHomeGridLayout.showsAllItems(itemsPerRow: gridItemsPerRow) {
                    if let cardIndex = section.items.firstIndex(where: {
                        TVHomeCardIdentity.key(rowID: section.id, item: $0) == focusKey
                    }) {
                        return (sectionIndex, section.id, cardIndex)
                    }
                    if focusKey == seeAllKey, !section.items.isEmpty {
                        let preferredIndex = rowScrollStore.index(for: section.id)
                        return (sectionIndex, section.id, min(max(preferredIndex, 0), section.items.count - 1))
                    }
                } else {
                    let previewItems = section.items.prefix(TVHomeGridLayout.previewItemCount(
                        rows: gridRows,
                        itemsPerRow: gridItemsPerRow
                    ))
                    if let cardIndex = previewItems.firstIndex(where: {
                        TVHomeCardIdentity.key(rowID: section.id, item: $0) == focusKey
                    }) {
                        return (sectionIndex, section.id, cardIndex)
                    }
                    if focusKey == seeAllKey {
                        return (sectionIndex, section.id, previewItems.count)
                    }
                }
                continue
            }
            if let cardIndex = section.items.firstIndex(where: { TVHomeCardIdentity.key(rowID: section.id, item: $0) == focusKey }) {
                return (sectionIndex, section.id, cardIndex)
            }
        }
        return nil
    }

    private func initialFocusLocation(
        in sections: [TVHomeSection]
    ) -> (sectionIndex: Int, sectionID: String, cardIndex: Int)? {
        guard let focusKey = initialFocusCardKey else { return nil }
        return focusLocation(for: focusKey, in: sections)
    }

    private func verticalScrollAnchor(
        for section: TVHomeSection,
        cardIndex: Int
    ) -> (gridRowIndex: Int, anchor: UnitPoint) {
        let isGridCatalogSection = homeLayout == "Grid View"
            && section.collectionFolders.isEmpty
            && section.id != TVHomeSection.continueWatchingId
            && section.id != TVHomeSection.upcomingId
            && section.id != TVHomeSection.calendarTodayId
        let gridRowIndex: Int
        if isGridCatalogSection && TVHomeGridLayout.showsAllItems(itemsPerRow: gridItemsPerRow) {
            gridRowIndex = cardIndex % TVHomeGridLayout.clampedRows(gridRows)
        } else if isGridCatalogSection {
            gridRowIndex = cardIndex / TVHomeGridLayout.clampedItemsPerRow(gridItemsPerRow)
        } else {
            gridRowIndex = 0
        }
        let scrollAnchor: UnitPoint
        switch gridRowIndex {
        case 1:
            scrollAnchor = .center
        case 2...:
            scrollAnchor = .bottom
        default:
            scrollAnchor = .top
        }
        return (gridRowIndex, scrollAnchor)
    }

    private func scrollViewportImmediately(
        proxy: ScrollViewProxy,
        sectionID: String,
        anchor: UnitPoint
    ) {
        focusWork.verticalScrollBox.releaseHold()
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(sectionID, anchor: anchor)
        }
    }

    private func retargetOutOfPreviewGridFocusIfNeeded(in sections: [TVHomeSection]) {
        guard homeLayout == "Grid View",
              !TVHomeGridLayout.showsAllItems(itemsPerRow: gridItemsPerRow),
              let focusKey = initialFocusCardKey else { return }
        for section in sections {
            guard section.collectionFolders.isEmpty,
                  section.id != TVHomeSection.continueWatchingId,
                  section.id != TVHomeSection.upcomingId,
                  section.id != TVHomeSection.calendarTodayId else {
                continue
            }
            let matchingIndex = section.items.firstIndex {
                TVHomeCardIdentity.key(rowID: section.id, item: $0) == focusKey
            }
            guard let matchingIndex,
                  matchingIndex >= TVHomeGridLayout.previewItemCount(
                    rows: gridRows,
                    itemsPerRow: gridItemsPerRow
                  ) else {
                continue
            }
            guard let target = validRestoreTarget(focusKey) else { return }
            pendingInitialFocusCardKey = target
            store.lastFocusedCardID = target
            TVHomeDebugTrace.log(
                "home.prepareInitialFocusViewport retargeted out-of-preview grid card "
                    + "from=\(focusKey) to=\(target)"
            )
            return
        }
    }

    /// Seeds both vertical and horizontal restoration state before a distant
    /// saved card can request focus from a lazily mounted row.
    private func prepareInitialFocusViewport(
        for sections: [TVHomeSection],
        using proxy: ScrollViewProxy
    ) {
        if let preparedFocusLayout, preparedFocusLayout != homeLayout {
            didPrepareInitialFocusViewport = false
            didRequestInitialCardFocus = false
            if let savedTarget = currentFocusedCardID ?? store.lastFocusedCardID {
                let target = validRestoreTarget(savedTarget) ?? savedTarget
                pendingInitialFocusCardKey = target
                store.lastFocusedCardID = target
            } else {
                pendingInitialFocusCardKey = nil
            }
        }
        preparedFocusLayout = homeLayout
        guard !didPrepareInitialFocusViewport else { return }
        retargetOutOfPreviewGridFocusIfNeeded(in: sections)
        var viewportFocusKey = initialFocusCardKey ?? store.lastFocusedCardID
        if let key = viewportFocusKey,
           let resolved = resolvedVanishedPlaceholderTarget(from: key) {
            if store.lastFocusedCardID == key {
                store.lastFocusedCardID = resolved
            }
            if pendingInitialFocusCardKey == key {
                pendingInitialFocusCardKey = resolved
            }
            viewportFocusKey = resolved
        } else if let key = viewportFocusKey,
                  TVHomeCardIdentity.isPlaceholderKey(key),
                  !sectionIsLoadingPlaceholder(forCardKey: key, in: sections) {
            if store.lastFocusedCardID == key {
                store.lastFocusedCardID = nil
            }
            if pendingInitialFocusCardKey == key {
                pendingInitialFocusCardKey = nil
            }
            viewportFocusKey = nil
        }
        TVHomeDebugTrace.log(
            "home.prepareInitialFocusViewport start target=\(viewportFocusKey ?? "nil") "
                + "sections=\(sections.count) hasLoaded=\(store.hasLoaded)"
        )
        guard let viewportFocusKey else {
            if !store.hasLoaded {
                if pendingInitialFocusCardKey == nil {
                    pendingInitialFocusCardKey = store.lastFocusedCardID
                }
                TVHomeDebugTrace.log(
                    "home.prepareInitialFocusViewport awaiting catalogs for target=\(pendingInitialFocusCardKey ?? "nil")"
                )
                return
            }
            didPrepareInitialFocusViewport = true
            return
        }
        guard let location = focusLocation(for: viewportFocusKey, in: sections) else {
            // Keep a saved target alive while progressive loading has not yet
            // published its section. Once the final tree is known, fall back
            // safely to normal first-row focus if that card truly disappeared.
            if !store.hasLoaded {
                if pendingInitialFocusCardKey == nil {
                    pendingInitialFocusCardKey = store.lastFocusedCardID
                }
                TVHomeDebugTrace.log(
                    "home.prepareInitialFocusViewport awaiting catalogs for target=\(pendingInitialFocusCardKey ?? "nil")"
                )
                return
            }
            TVHomeDebugTrace.log("home.prepareInitialFocusViewport target not found in loaded sections; resetting to first row")
            pendingInitialFocusCardKey = nil
            didPrepareInitialFocusViewport = true
            store.lastFocusedCardID = nil
            return
        }

        let targetSection = sections[location.sectionIndex]
        var restoreTargetCardKey = initialFocusCardKey
        if TVHomeGridLayout.showsAllItems(itemsPerRow: gridItemsPerRow),
           let savedSeeAllKey = initialFocusCardKey,
           savedSeeAllKey == "\(targetSection.id)\u{1}\(TVHomeGridLayout.seeAllID)",
           targetSection.items.indices.contains(location.cardIndex) {
            let migratedKey = TVHomeCardIdentity.key(
                rowID: targetSection.id,
                item: targetSection.items[location.cardIndex]
            )
            pendingInitialFocusCardKey = migratedKey
            store.lastFocusedCardID = migratedKey
            restoreTargetCardKey = migratedKey
        }

        didPrepareInitialFocusViewport = true
        clearPendingInitialFocusIfAlreadyFocused()
        restoreFocusState(for: restoreTargetCardKey ?? viewportFocusKey)
        let placement = verticalScrollAnchor(for: targetSection, cardIndex: location.cardIndex)
        let gridRowIndex = placement.gridRowIndex
        let scrollAnchor = placement.anchor
        TVHomeDebugTrace.log(
            "home.prepareInitialFocusViewport target located: sectionIndex=\(location.sectionIndex) "
                + "sectionID=\(location.sectionID) cardIndex=\(location.cardIndex)"
        )

        // Fresh first-row focus already has the correct viewport. Preserve its
        // existing first-load behavior; align later grid rows even when their
        // section is already the first item in the vertical stack.
        guard location.sectionIndex > 0 || gridRowIndex > 0 else { return }
        let targetSectionID = location.sectionID
        let expectedViewportGeneration = viewportRestoreGeneration
        scrollViewportImmediately(proxy: proxy, sectionID: targetSectionID, anchor: scrollAnchor)
        DispatchQueue.main.async {
            guard self.isActive,
                  !self.isFullScreenOverlayPresented,
                  self.viewportRestoreGeneration == expectedViewportGeneration,
                  self.focusedSectionId == targetSectionID else { return }
            self.scrollViewportImmediately(proxy: proxy, sectionID: targetSectionID, anchor: scrollAnchor)
        }
    }

    /// Catalog poster row estimate (title + strip + labels padding).
    private var estimatedCatalogRowHeight: CGFloat {
        // One 30pt Inter title line plus the row's 10pt internal spacing.
        TVCollectionFolderCardLayout.stripHeight(
            layoutMode: homeLayout, scale: cardAppearance.sizeScale, showsLabels: posterLabels
        ) + TVHomeLayout.rowTitleBlock
    }

    /// Collection folder row estimate. Curated templates may hide every folder
    /// label even when poster labels are enabled globally.
    private func estimatedCollectionRowHeight(for section: TVHomeSection) -> CGFloat {
        let showsLabels = posterLabels && section.collectionFolders.contains { !$0.hideTitle }
        return TVCollectionFolderCardLayout.stripHeight(
            layoutMode: homeLayout, scale: cardAppearance.sizeScale, showsLabels: showsLabels
        ) + TVHomeLayout.rowTitleBlock
    }

    private func estimatedHeight(for section: TVHomeSection) -> CGFloat {
        return section.collectionFolders.isEmpty
            ? estimatedCatalogRowHeight
            : estimatedCollectionRowHeight(for: section)
    }

    private func prepareForOverlayPresentation(restoreCardID: String? = nil, fromGridHero: Bool = false) {
        focusWork.defersOverlayPreparation = true
        focusWork.overlayOpenedFromGridHero = fromGridHero
        focusWork.pendingOverlayRestoreCardID = TVHomeOverlayReturn.savedCardID(
            openedFromGridHero: fromGridHero,
            restoreCardID: restoreCardID,
            focusedCardID: currentFocusedCardID,
            lastFocusedCardID: store.lastFocusedCardID
        )
    }

    /// Captures return identity without publishing SwiftUI state. Publishing
    /// `overlayRestoreCardID` here invalidates the entire Home tree on the same
    /// frame that Details is trying to mount, which is why Search felt faster.
    private func navigateToDetailsFromHome(
        id: String,
        type: String,
        restoreCardID: String? = nil,
        preserveCollectionOrigin: Bool = false,
        fromGridHero: Bool = false
    ) {
        prepareForOverlayPresentation(restoreCardID: restoreCardID, fromGridHero: fromGridHero)
        if preserveCollectionOrigin, let onNavigateToContinueWatchingDetails {
            onNavigateToContinueWatchingDetails(id, type)
        } else {
            onNavigateToDetails(id, type)
        }
    }

    /// A Today card opens Details on its episode, as in the Calendar tab.
    private func openCalendarTodayCard(_ meta: NuvioMeta, restoreCardID: String) {
        guard let entry = calendarToday.entries[meta.id], let onOpenCalendarEntry else {
            navigateToDetailsFromHome(id: meta.id, type: meta.type, restoreCardID: restoreCardID)
            return
        }
        prepareForOverlayPresentation(restoreCardID: restoreCardID)
        onOpenCalendarEntry(entry)
    }

    private func playTitleFromHome(id: String, type: String, fromGridHero: Bool = false) {
        prepareForOverlayPresentation(fromGridHero: fromGridHero)
        onPlayTitle(id, type)
    }

    private func openCollectionFolderFromHome(
        folder: TVCollectionFolderItem,
        sectionTitle: String,
        restoreCardID: String? = nil
    ) {
        if let target = restoreCardID ?? currentFocusedCardID ?? store.lastFocusedCardID {
            store.lastFocusedCardID = target
        }
        focusWork.landscapeScheduler.cancel()
        focusWork.focusSettleTask?.cancel()
        onOpenCollectionFolder(folder, sectionTitle)
    }

    private func effectiveTileShape(for section: TVHomeSection) -> CollectionTileShape {
        if section.id == TVHomeSection.continueWatchingId || section.id == TVHomeSection.upcomingId
            || section.id == TVHomeSection.calendarTodayId {
            return continueWatchingLandscape ? .landscape : .poster
        }
        if section.isCollectionRow {
            return section.tileShape
        }
        if let posterShape = section.posterShape {
            let shape = CollectionTileShape.fromStored(posterShape, fallback: .poster)
            if shape == .poster && landscapePosters {
                return .landscape
            }
            return shape
        }
        if landscapePosters {
            return .landscape
        }
        return section.tileShape
    }

    private var visibleSections: [TVHomeSection] {
#if NUVIO_SIDEBAR_WATCHDOG
        let operation = TVHomeDebugTrace.beginHomeOperation("home.sections.visible")
        defer { TVHomeDebugTrace.endHomeOperation(operation) }
#endif
        let showsResumePlaceholder = continueWatchingVisible
            && collectionHome == nil
            && usesRemoteProgress
            && !didRemoteContinueWatchingAnswer
            && continueWatching.isEmpty
        let resolvedCalendarTodayMetas: [NuvioMeta] = homeCalendarToday
            ? calendarToday.metas.map { meta in
                if let cwMeta = continueWatchingByMetaId[meta.id]?.meta {
                    return meta.fillingMissingHeroMetadata(from: cwMeta)
                }
                return meta
            }
            : []
        let signature = TVHomeFocusWork.VisibleSectionsSignature(
            cwVisible: continueWatchingVisible,
            cwPlaceholder: showsResumePlaceholder,
            cwCount: continueWatchingVisible ? continueWatchingMetas.count : 0,
            cwFirstId: continueWatchingVisible ? continueWatchingMetas.first?.id : nil,
            upCount: continueWatchingVisible ? upcomingMetas.count : 0,
            upFirstId: continueWatchingVisible ? upcomingMetas.first?.id : nil,
            localCount: localTitlesSection?.items.count ?? 0,
            jellyfinCount: jellyfinSections.reduce(0) { $0 + $1.items.count },
            plexCount: plexSections.reduce(0) { $0 + $1.items.count },
            iptvVODCount: (nativeIPTVEnabled && showLiveTVHomeRow) ? iptvVODSections.reduce(0) { $0 + $1.items.count } : 0,
            iptvLiveHomeCount: (nativeIPTVEnabled && showLiveTVHomeRow) ? (iptvLiveHomeSection?.items.count ?? 0) : 0,
            storeRevision: store.sectionsRevision,
            addonCatalogs: homeAddonCatalogsVisible,
            hideUnreleased: hideUnreleased,
            cwLandscape: continueWatchingLandscape,
            landscapePosters: landscapePosters,
            calendarToday: resolvedCalendarTodayMetas
        )

        if let cached = focusWork.cachedVisibleSections, cached.signature == signature {
            return cached.sections
        }

        let resumeSection = TVHomeSection(
            id: TVHomeSection.continueWatchingId,
            title: L10n.string("home_continue_watching", fallback: "Continue Watching"),
            items: continueWatchingMetas,
            posterShape: continueWatchingLandscape ? "landscape" : "poster",
            isLoadingPlaceholder: showsResumePlaceholder
        )
        let upcomingSection = TVHomeSection(
            id: TVHomeSection.upcomingId,
            title: L10n.string("tvos_home_upcoming", fallback: "Upcoming"),
            items: upcomingMetas,
            posterShape: continueWatchingLandscape ? "landscape" : "poster"
        )
        let calendarTodaySection = TVHomeSection(
            id: TVHomeSection.calendarTodayId,
            title: L10n.string("calendar_home_today_row", fallback: "Today"),
            items: resolvedCalendarTodayMetas,
            posterShape: continueWatchingLandscape ? "landscape" : "poster"
        )
        let showsResumeSection = continueWatchingVisible && (!continueWatching.isEmpty || showsResumePlaceholder)
        let pinnedSections = (showsResumeSection ? [resumeSection] : [])
            + ((upcomingMetas.isEmpty || !continueWatchingVisible) ? [] : [upcomingSection])
            + ((resolvedCalendarTodayMetas.isEmpty || !homeCalendarToday) ? [] : [calendarTodaySection])
            + [localTitlesSection].compactMap { $0 }
            + jellyfinSections
            + plexSections
            + ((nativeIPTVEnabled && showLiveTVHomeRow) ? iptvVODSections : [])
            + ((nativeIPTVEnabled && showLiveTVHomeRow) ? [iptvLiveHomeSection].compactMap { $0 } : [])
        // Inside a collection, the store's rows are that collection's own catalogs.
        let allSections = collectionHome == nil
            ? TVHomeSection.homeRows(pinned: pinnedSections, store: store.sections, showsAddonCatalogs: showsAddonCatalogRows)
            : store.sections

        let result: [TVHomeSection]
        if !hideUnreleased {
            result = allSections
        } else {
            let today = ContentReleasePolicy.todayIsoDay()
            result = allSections.map { section in
                // Collection folder rows don't carry title posters; leave them intact.
                if !section.collectionFolders.isEmpty
                    || section.id == TVHomeSection.localTitlesId
                    || section.id == TVHomeSection.jellyfinId
                    || section.id.hasPrefix(TVHomeSection.jellyfinLibraryIdPrefix)
                    || section.id.hasPrefix(TVHomeSection.plexLibraryIdPrefix)
                    || section.id.hasPrefix(TVHomeSection.plexCollectionIdPrefix)
                    || section.id.hasPrefix(TVHomeSection.iptvVODIdPrefix)
                    || section.id == TVHomeSection.iptvLiveHomeId {
                    return section
                }
                var copy = section
                copy.setPreFilteredUniqueItems(section.items.filter {
                    !ContentReleasePolicy.isUnreleased($0, today: today)
                })
                return copy
            }
        }

        let contentSections = result.filter(\.hasContent)
        focusWork.cachedVisibleSections = TVHomeFocusWork.CachedVisibleSections(
            signature: signature,
            sections: contentSections
        )
        return contentSections
    }

    /// Held cards in the Continue Watching / Upcoming row open the resume menu; every other
    /// row keeps the generic title menu. A Continue Watching card whose entry has
    /// since gone (the row refreshed mid-press) falls back rather than doing
    /// nothing.
    private func longPressHandler(for sectionId: String) -> ((NuvioMeta) -> Void)? {
        guard (sectionId == TVHomeSection.continueWatchingId || sectionId == TVHomeSection.upcomingId),
              let onLongPressContinueWatching else {
            return onLongPressCard
        }
        return { meta in
            if let item = continueWatchingByMetaId[meta.id] {
                onLongPressContinueWatching(item)
            } else {
                onLongPressCard?(meta)
            }
        }
    }

    /// Continue Watching context for the hero — only when the focused card is
    /// actually in the Continue Watching / Upcoming / Today row. The same title can also appear in
    /// catalog rows (Popular etc.), where the hero should stay generic.
    private func heroContinueItem(for meta: NuvioMeta) -> ContinueWatchingItem? {
        guard visibleFocusedMeta != nil else { return nil }
        if focusedSectionId == TVHomeSection.continueWatchingId || focusedSectionId == TVHomeSection.upcomingId {
            return continueWatchingByMetaId[meta.id]
        }
        if focusedSectionId == TVHomeSection.calendarTodayId {
            if let existing = continueWatchingByMetaId[meta.id] {
                return existing
            }
            if let entry = calendarToday.entries[meta.id],
               let season = entry.seasonNumber,
               let episode = entry.episodeNumber {
                return ContinueWatchingItem(
                    meta: meta,
                    streamUrl: "",
                    position: 0,
                    duration: 0,
                    lastWatchedAt: Date(),
                    season: season,
                    episode: episode,
                    released: nil,
                    episodeTitleOverride: entry.episodeName,
                    episodeOverviewOverride: entry.overview,
                    episodeThumbnailOverride: entry.stillURL?.absoluteString,
                    isUpNext: true
                )
            }
        }
        return nil
    }

    private var visibleHero: NuvioMeta? {
        TVHomeSection.homeHero(
            storeHero: store.hero.flatMap { isVisible($0) ? $0 : nil },
            rows: visibleSections,
            showsAddonCatalogs: showsAddonCatalogRows
        )
    }


    /// Inside a collection the store's rows are the collection's own, so they always show.
    private var showsAddonCatalogRows: Bool { collectionHome != nil || homeAddonCatalogsVisible }

    private var visibleFocusedMeta: NuvioMeta? {
        guard let focusedMeta, isVisible(focusedMeta) else { return nil }
        return focusedMeta
    }

    /// Featured titles for Grid View's automatic hero. Start with one item from
    /// each catalog for variety, then fill any remaining carousel slots from
    /// the catalog order without duplicates.
    private var gridHeroItems: [NuvioMeta] {
        let catalogSections = visibleSections.filter {
            $0.id != TVHomeSection.continueWatchingId && $0.id != TVHomeSection.upcomingId
                && $0.id != TVHomeSection.calendarTodayId && $0.collectionFolders.isEmpty
        }
        let selectedIDs = (try? JSONDecoder().decode([String].self, from: heroCatalogsData)) ?? []
        let selectedSet = collectionHome == nil ? Set(selectedIDs) : Set<String>()
        let selectedSections = catalogSections.filter { selectedSet.contains($0.id) }
        // Empty is the default "all catalogs" state. If saved catalogs are no
        // longer available, also fall back to all rows instead of losing Hero.
        let heroSections = selectedSet.isEmpty || selectedSections.isEmpty
            ? catalogSections
            : selectedSections
        var seen: Set<String> = []
        var result: [NuvioMeta] = []

        func appendIfNeeded(_ item: NuvioMeta) {
            let key = "\(item.type.lowercased())\u{1f}\(item.id)"
            guard seen.insert(key).inserted else { return }
            result.append(item)
        }

        for section in heroSections {
            if let first = section.items.first { appendIfNeeded(first) }
            if result.count == TVHomeGridLayout.heroPageLimit { return result }
        }
        for section in heroSections {
            for item in section.items {
                appendIfNeeded(item)
                if result.count == TVHomeGridLayout.heroPageLimit { return result }
            }
        }
        return result
    }

    private func landscapeFocusedId(for sectionId: String) -> String? {
        guard let landscapeFocusedId,
              landscapeFocusedId.hasPrefix("\(sectionId)\u{1}") else {
            return nil
        }
        return landscapeFocusedId
    }

    private var homeBackdropURL: String? {
        // Collection folder focus uses its own hero backdrop (Android Modern
        // Home parity). Fall back to the focused/hero title poster otherwise.
        if let folder = focusedCollectionFolder {
            return folder.preferredHeroBackdropURLString
                ?? preferredBackdropURL(for: visibleHero)
        }
        return Self.resolvedHomeBackdropURL(
            focusedMeta: visibleFocusedMeta,
            fallbackHero: visibleHero,
            deferringPosterFallbackForMetaID: heroBackdropEnrichmentPendingMetaID
        ) ?? collectionLoadingBackdropURL
    }

    nonisolated static func hasDedicatedBackdrop(for meta: NuvioMeta) -> Bool {
        for candidate in [meta.backgroundUrl, meta.landscapePosterUrl] {
            let url = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !url.isEmpty { return true }
        }
        return false
    }

    nonisolated static func shouldDeferPosterBackdropFallback(
        for meta: NuvioMeta,
        in sectionId: String
    ) -> Bool {
        guard sectionId == TVHomeSection.calendarTodayId,
              meta.needsHeroMetadataEnrichment else {
            return false
        }
        return !hasDedicatedBackdrop(for: meta)
    }

    nonisolated static func resolvedHomeBackdropURL(
        focusedMeta: NuvioMeta?,
        fallbackHero: NuvioMeta?,
        deferringPosterFallbackForMetaID: String?
    ) -> String? {
        if let focusedMeta,
           deferringPosterFallbackForMetaID == focusedMeta.id,
           !hasDedicatedBackdrop(for: focusedMeta) {
            return nil
        }
        return preferredBackdropURL(for: focusedMeta) ?? preferredBackdropURL(for: fallbackHero)
    }

    nonisolated static func preferredBackdropURL(for meta: NuvioMeta?) -> String? {
        guard let meta else { return nil }

        // Match PosterCard's backdrop artwork selection: clean background fanart
        // takes priority over landscape posters and portrait posters. Falling back
        // to landscapePosterUrl and posterUrl supports catalog items without a
        // dedicated background (such as BetterPosters) while keeping the focused
        // card and the Home hero backdrop in sync.
        for candidate in [meta.backgroundUrl, meta.landscapePosterUrl, meta.posterUrl] {
            let url = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !url.isEmpty { return url }
        }
        return nil
    }

    private func preferredBackdropURL(for meta: NuvioMeta?) -> String? {
        Self.preferredBackdropURL(for: meta)
    }

    private func isVisible(_ meta: NuvioMeta) -> Bool {
        guard hideUnreleased else { return true }
        return !ContentReleasePolicy.isUnreleased(meta)
    }

    private func shouldDisplayContinueWatchingItem(_ item: ContinueWatchingItem) -> Bool {
        let isNextUpAllowed = !item.isUpNextEntry || ContinueWatchingFeatureFlags.nextUpCardsEnabled
        let isMetaVisible = isVisible(item.meta)
        let isAiredAllowed = showUnairedNextUp || !item.isUpNextEntry || item.hasAired || item.isAiringToday
        let notDismissed = !ContinueWatchingDismissStore.isDismissed(item)
        return isNextUpAllowed && isMetaVisible && isAiredAllowed && notDismissed
    }

    private func requestLoadingFocus() {
        guard !useTopNavigation else { return }
        TVHomeDebugTrace.log("home.requestLoadingFocus showsLoading=\(showsLoading)")
        guard showsLoading else { return }
        DispatchQueue.main.async {
            guard self.showsLoading, !self.useTopNavigation else { return }
            self.isLoadingFocusActive = true
            TVHomeDebugTrace.log("home.isLoadingFocusActive set to true")
        }
    }

    @MainActor
    private func loadWithAutomaticRetry(
        for identity: TVHomeContentIdentity,
        forceReload: Bool = false
    ) async {
        guard !Task.isCancelled else { return }
        if collectionHome != nil {
            await load(for: identity, forceReload: forceReload)
            return
        }
        if isProfileFocusPending, contentIdentity == identity {
            profileGateFailedLoadIdentity = nil
        }
        guard identity.profileId != "none" && !identity.profileId.isEmpty else {
            isLoading = false
            return
        }
        await load(for: identity, forceReload: forceReload, automaticallyRetry: true)
        guard !Task.isCancelled, contentIdentity == identity else { return }
        if isProfileFocusPending, !store.isLoaded(for: identity), errorMessage != nil {
            profileGateFailedLoadIdentity = identity
        }
    }

    @MainActor
    private func load(
        for identity: TVHomeContentIdentity,
        forceReload: Bool = false,
        automaticallyRetry: Bool = false,
        forceEager: Bool = false
    ) async {
        guard !Task.isCancelled else { return }
        if let collectionHome {
            guard isActive else { return }
            isLoading = true
            errorMessage = nil
            let failure = await collectionHome.load(identity: identity, force: forceReload)
            guard !Task.isCancelled, isActive, contentIdentity == identity else { return }
            errorMessage = failure
            isLoading = false
            if focusedMeta == nil { focusedMeta = store.hero }
            refreshWatchedTitles()
            return
        }
        guard identity.profileId != "none" && !identity.profileId.isEmpty else {
            isLoading = false
            return
        }
        if isProfileFocusPending, contentIdentity == identity {
            profileGateFailedLoadIdentity = nil
        }
        // Progress is local/account-synced state and does not depend on the
        // catalog network request below. Publish it first so Home is useful
        // even while a large add-on is still resolving its rows.
        refreshContinueWatching()
        refreshWatchedTitles()

        let inputSignature = repository.homeCatalogInputSignature
        let key = TVHomeMainCatalogLoadKey(
            identity: identity,
            catalogInputSignature: inputSignature,
            tmdbSettingsKey: tmdbHomeSettingsKey,
            isGridLayout: homeLayout == "Grid View"
        )
        // Returning from a card: the catalog is still cached in the store, so
        // skip the network round-trip. The saved card re-focuses itself via
        // `initialFocusCardKey`, which restores the row/scroll position too.
        if !forceReload, store.isLoaded(for: key) {
            lastLoadedInputSignature = store.loadedCatalogInputSignature
            isLoading = false
            errorMessage = store.mainCatalogErrorMessage
            return
        }

        lastLoadedInputSignature = inputSignature
        isLoading = true
        errorMessage = nil
        await store.loadMainCatalog(
            for: key,
            forceReload: forceReload,
            automaticallyRetry: automaticallyRetry,
            forceEager: forceEager
        )
        guard !Task.isCancelled, contentIdentity == identity else { return }
        lastLoadedInputSignature = store.loadedCatalogInputSignature
        isLoading = store.mainCatalogIsLoading
        errorMessage = store.mainCatalogErrorMessage
        refreshWatchedTitles()
    }

    @MainActor
    private func waitForHomeLoad(for identity: TVHomeContentIdentity) async {
        while store.isLoading(for: identity) {
            do {
                try await Task.sleep(nanoseconds: 100_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, contentIdentity == identity else { return }
        }
    }

    @MainActor
    private func schedulePendingManualCatalogRefresh() -> Bool {
        guard collectionHome == nil, isActive, !isFullScreenOverlayPresented else { return false }
        let generation = store.manualCatalogRefreshGeneration
        guard generation > store.handledManualCatalogRefreshGeneration else { return false }
        guard store.manualCatalogRefreshProfileID == settingsProfileID else {
            store.markManualCatalogRefreshHandled(generation)
            return false
        }
        if scheduledManualCatalogRefreshGeneration == generation { return true }
        scheduledManualCatalogRefreshGeneration = generation
        homeReloadTask?.cancel()
        let identity = contentIdentity
        homeReloadTask = Task { @MainActor in
            defer {
                if self.scheduledManualCatalogRefreshGeneration == generation {
                    self.scheduledManualCatalogRefreshGeneration = nil
                }
            }
            guard !Task.isCancelled, isActive, !isFullScreenOverlayPresented,
                  contentIdentity == identity else { return }
            let latestGeneration = store.manualCatalogRefreshGeneration
            guard latestGeneration > store.handledManualCatalogRefreshGeneration else { return }
            guard store.manualCatalogRefreshProfileID == settingsProfileID else {
                store.markManualCatalogRefreshHandled(latestGeneration)
                return
            }
            await load(for: identity, forceReload: true, forceEager: true)
            guard !Task.isCancelled else { return }
            store.markManualCatalogRefreshHandled(latestGeneration)
        }
        return true
    }

    @MainActor
    private func refreshSettingsReturnCatalogIfNeeded() {
        guard collectionHome == nil, isActive, !isFullScreenOverlayPresented else { return }
        if schedulePendingManualCatalogRefresh() { return }
        let identity = contentIdentity
        let currentSignature = repository.homeCatalogInputSignature
        let wasLoaded = store.isLoaded(for: identity)
        if store.isLoaded(for: identity), store.loadedCatalogInputSignature == currentSignature {
            lastLoadedInputSignature = currentSignature
            isLoading = false
            return
        }
        guard !scheduledSettingsReturnRefresh else { return }
        scheduledSettingsReturnRefresh = true
        homeReloadTask?.cancel()
        homeReloadTask = Task { @MainActor in
            defer { scheduledSettingsReturnRefresh = false }
            await waitForHomeLoad(for: identity)
            guard !Task.isCancelled, isActive, !isFullScreenOverlayPresented,
                  contentIdentity == identity else { return }
            let latestSignature = repository.homeCatalogInputSignature
            if store.isLoaded(for: identity), store.loadedCatalogInputSignature == latestSignature {
                lastLoadedInputSignature = latestSignature
                isLoading = false
                return
            }
            await loadWithAutomaticRetry(for: identity, forceReload: true)
            if !Task.isCancelled, !wasLoaded {
                ContinueWatchingBuilder.scheduleRebuild(reason: "home loaded")
                await ContinueWatchingStore.refreshMissingEpisodeDetails()
            }
        }
    }

    @MainActor
    private func reloadHomeAfterSyncedInputs(for identity: TVHomeContentIdentity) async {
        if collectionHome != nil {
            await load(for: identity, forceReload: true)
            return
        }
        TVHomeDebugTrace.log("home.reloadHomeAfterSyncedInputs started for \(identity.profileId):\(identity.catalogRevision)")
        guard identity.profileId != "none" && !identity.profileId.isEmpty else { return }
        // Do not overlap the revision-owned load. Waiting preserves its useful
        // rows, then forceReload replaces them using the complete synced inputs.
        while store.isLoading(for: identity) {
            do {
                try await Task.sleep(nanoseconds: 200_000_000)
            } catch {
                return
            }
        }
        guard !Task.isCancelled, identity == contentIdentity else {
            TVHomeDebugTrace.log("home.reloadHomeAfterSyncedInputs cancelled or identity mismatch")
            return
        }
        let currentSig = repository.homeCatalogInputSignature
        let sigChanged = currentSig != lastLoadedInputSignature
        TVHomeDebugTrace.log("home.reloadHomeAfterSyncedInputs sigChanged=\(sigChanged)")
        guard sigChanged else { return }
        await load(for: identity, forceReload: true)
    }

    /// Also used by the Top Shelf's background refresh, which builds the same
    /// rows without Home on screen.
    nonisolated static func makeHomeCatalogSections(
        from catalogs: [NuvioCatalog],
        repository: CatalogRepository
    ) async -> [TVHomeSection] {
        var loadedSections: [TVHomeSection] = []
        loadedSections.reserveCapacity(catalogs.count)

        for catalog in catalogs {
            guard !Task.isCancelled else { return loadedSections }
            var items: [NuvioMeta]
            let pendingItems: [NuvioMeta]
            let nextSkip: Int
            if let catalogItems = catalog.items {
                let initialCount = min(18, catalogItems.count)
                let initialItems = Array(catalogItems.prefix(initialCount))
                items = await TmdbDetailsService.localizedMetadata(for: initialItems)
                let remainingItems = Array(catalogItems.dropFirst(initialCount))
                items.append(contentsOf: remainingItems)
                pendingItems = []
                nextSkip = catalogItems.count
            } else {
                var resolvedItems: [NuvioMeta] = []
                for id in catalog.itemIds {
                    if let meta = try? await repository.getMetadata(
                        id: id,
                        type: catalog.contentType ?? "movie"
                    ) {
                        resolvedItems.append(meta)
                    }
                }
                items = resolvedItems
                pendingItems = []
                nextSkip = items.count
            }

            let canRequestMore = catalog.contentType != nil && catalog.catalogId != nil
            loadedSections.append(
                TVHomeSection(
                    id: catalog.id,
                    title: catalog.name,
                    items: items,
                    contentType: catalog.contentType,
                    catalogId: catalog.catalogId,
                    addonId: catalog.addonId,
                    addonName: catalog.addonName,
                    catalogGenre: catalog.catalogGenre,
                    manifestURL: catalog.manifestURL,
                    manifestShowInHome: catalog.manifestShowInHome,
                    posterShape: catalog.posterShape,
                    pendingItems: pendingItems,
                    nextSkip: nextSkip,
                    hasMore: !items.isEmpty && (!pendingItems.isEmpty || canRequestMore)
                )
            )
        }
        return loadedSections
    }

    /// Pinning is an invariant above the user/catalog order: saved cross-device
    /// row positions may arrange the remainder, but can never push a pinned
    /// collection below a catalog.
    private func homeOrderedSections(_ sections: [TVHomeSection]) -> [TVHomeSection] {
        guard collectionHome == nil else { return sections }
        return TVHomeCatalogOrder.applyKeepingPinnedCollectionsFirst(to: sections)
    }

    /// Puts the current For You rows at the top of the rows already on Home,
    /// without reloading the catalogs.
    @MainActor
    private func applyAIHomeSections() {
        guard collectionHome == nil, !store.sections.isEmpty else { return }
        let ai = AIHomeCatalogStore.shared.sections()
        let rest = store.sections.filter { !AIHomeCatalogs.isSectionID($0.id) }
        let updated = ai + rest
        let unchanged = updated.count == store.sections.count && zip(updated, store.sections).allSatisfy { new, old in
            new.id == old.id && new.items.map(\.id) == old.items.map(\.id)
        }
        if !unchanged { store.sections = updated }
    }

    @MainActor
    private func handleMainHomePublication() {
        guard collectionHome == nil,
              isActive,
              !isFullScreenOverlayPresented,
              handledMainHomePublicationRevision != store.mainHomePublicationRevision else { return }
        handledMainHomePublicationRevision = store.mainHomePublicationRevision

        let visible = store.sections
        if let currentSectionID = focusedSectionId,
           let loadedSection = visible.first(where: { $0.id == currentSectionID && !$0.isLoadingPlaceholder && $0.hasContent }) {
            let savedIndex = rowScrollStore.index(for: currentSectionID)
            let targetCardKey: String?
            if !loadedSection.collectionFolders.isEmpty {
                let folderIndex = min(max(savedIndex, 0), loadedSection.collectionFolders.count - 1)
                targetCardKey = TVHomeCardIdentity.folderKey(rowID: currentSectionID, folder: loadedSection.collectionFolders[folderIndex])
            } else if !loadedSection.items.isEmpty {
                let itemIndex = min(max(savedIndex, 0), loadedSection.items.count - 1)
                targetCardKey = TVHomeCardIdentity.key(rowID: currentSectionID, item: loadedSection.items[itemIndex])
            } else {
                targetCardKey = nil
            }
            if let targetCardKey, store.lastFocusedCardID != targetCardKey {
                TVHomeDebugTrace.log("home.publishHomeSections maintaining focus on newly loaded section=\(currentSectionID) target=\(targetCardKey)")
                store.lastFocusedCardID = targetCardKey
                setFocusedCardID(targetCardKey)
            }
        }

        guard store.mainHomePublicationNeedsFocusSeed,
              focusedSectionId == nil,
              store.lastFocusedCardID == nil else { return }
        focusedMeta = showsAddonCatalogRows ? store.hero : nil
        focusedCollectionFolder = nil
        heroBackdropEnrichmentPendingMetaID = nil
        focusWork.pendingFocusedMeta = focusedMeta
        landscapeFocusedId = nil
        focusWork.landscapeScheduler.cancel()
        didRequestInitialCardFocus = false
        didPrepareInitialFocusViewport = false
        pendingInitialFocusCardKey = nil
    }

    /// Builds one Home row per synced collection with emoji/folder cards.
    /// Uses the same vertical paging / spacing rhythm as catalog rows
    /// (`TVHomeLayout`, measured heights, neighbor materialization) so the
    /// next section (e.g. Popular) peeks under a focused collection the same
    /// way catalog rows do — without flattening folders into title posters.
    private func loadCollectionSections() async -> [TVHomeSection] {
        await Task.detached {
            TVHomeStore.loadCollectionSections()
        }.value
    }

    /// Re-resolves collection rows in place after a sync pull / local edit
    /// lands while Home is already loaded, without disturbing catalog rows.
    private func refreshCollectionSections(for identity: TVHomeContentIdentity) async {
        guard collectionHome == nil else { return }
        guard identity.profileId != "none" && !identity.profileId.isEmpty else { return }
        // The revision is retained even if it changes during the initial catalog
        // request. Wait for that identity to finish, then apply the latest store
        // snapshot instead of dropping an early collection update.
        while store.isLoading(for: identity) {
            do {
                try await Task.sleep(nanoseconds: 100_000_000)
            } catch {
                return
            }
        }
        guard store.isLoaded(for: identity) else { return }
        let fresh = await loadCollectionSections()
        guard !Task.isCancelled, identity == contentIdentity, store.isLoaded(for: identity) else { return }
        let catalogRows = store.sections.filter { !$0.isCollectionRow }
        let pinned = fresh.filter(\.isPinnedCollection)
        let unpinned = fresh.filter { !$0.isPinnedCollection }
        let merged = homeOrderedSections(pinned + catalogRows + unpinned)
        TVHomeCatalogOrder.scheduleSnapshotWrite(merged)
        // Compare ids *and* folder tile shapes / titles / sources so edits
        // like switching Poster ↔ Landscape or changing a folder's TMDB list
        // actually re-render Home (id-only checks skip them).
        let currentSignature = Self.collectionSectionsSignature(store.sections)
        let nextSignature = Self.collectionSectionsSignature(merged)
        if currentSignature != nextSignature {
            store.sections = merged
        }
        guard repository.homeCatalogInputSignature != lastLoadedInputSignature,
              !store.isLoading(for: identity),
              store.isLoaded(for: identity) else { return }
        await load(for: identity, forceReload: true)
    }

    static func collectionSectionsSignature(_ sections: [TVHomeSection]) -> String {
        sections.map { section in
            let folders = section.collectionFolders
                .map {
                    "\($0.id):\($0.tileShape.rawValue):\($0.title):\($0.focusGifEnabled):\($0.focusGifUrl ?? ""):\($0.heroBackdropUrl ?? ""):\($0.titleLogoUrl ?? ""):\($0.viewMode.rawValue):\($0.showAllTab):\($0.showFocusedHero):\($0.sources.map(\.routeKey).joined(separator: "\u{1f}"))"
                }
                .joined(separator: ",")
            return "\(section.id)|\(section.title)|\(section.isPinnedCollection)|\(folders)"
        }.joined(separator: ";")
    }

    /// Idle delay before hero text + full-screen backdrop swap. Short enough to
    /// feel responsive when parked, long enough that continuous left/right/up/down
    /// focus does not kick off decode/crossfade every step.
    private var heroSettleNanoseconds: UInt64 {
        fastNavigation ? 0 : 300_000_000
    }

    /// Catalog title focus: card strip + row offset are immediate; hero/backdrop
    /// publish only after the settle delay (and cancel if focus moves again).
    private func settleCatalogFocus(on meta: NuvioMeta, in sectionId: String) {
        settledRowIndex = focusedRowIndex
        if isActive && !isFullScreenOverlayPresented {
            collectionHome?.prefetchHeroLogos(rowID: sectionId, near: meta)
        }
        focusWork.pendingFocusedMeta = collectionHome?.preparedHero(for: meta) ?? meta
        focusWork.pendingFocusedFolder = nil
        focusWork.pendingSectionId = sectionId
        scheduleHeroSettle()
    }

    /// Collection folder focus: same freeze as catalog — keep previous hero art
    /// until the user rests on a folder card.
    private func settleFolderFocus(_ folder: TVCollectionFolderItem, in sectionId: String) {
        settledRowIndex = focusedRowIndex
        focusWork.pendingFocusedMeta = nil
        focusWork.pendingFocusedFolder = folder
        focusWork.pendingSectionId = sectionId
        scheduleHeroSettle()
    }

    private func scheduleHeroSettle() {
        focusWork.focusSettleTask?.cancel()
        focusWork.heroEnrichmentTask?.cancel()

        let targetMetaId = focusWork.pendingFocusedMeta?.id
        let targetFolderId = focusWork.pendingFocusedFolder?.id
        let targetSectionId = focusWork.pendingSectionId
        let hasFolderPending = targetFolderId != nil
        let delay = heroSettleNanoseconds
        TVHomeDebugTrace.log(
            "hero.schedule section=\(targetSectionId ?? "nil") meta=\(targetMetaId ?? "nil") "
                + "folder=\(targetFolderId ?? "nil") delayMs=\(delay / 1_000_000)"
        )

        focusWork.focusSettleTask = Task { @MainActor in
            let started = TVHomeDebugTrace.now()
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            guard let targetSectionId,
                  focusWork.pendingSectionId == targetSectionId else { return }
            if hasFolderPending {
                guard focusWork.pendingFocusedFolder?.id == targetFolderId else { return }
            } else {
                guard focusWork.pendingFocusedMeta?.id == targetMetaId else { return }
            }
            store.enqueueDeferredCatalogRows(
                aroundSectionID: targetSectionId,
                orderedSectionIDs: visibleSections.map(\.id)
            )

            if hasFolderPending {
                guard let folder = focusWork.pendingFocusedFolder,
                      folder.id == targetFolderId,
                      focusWork.pendingSectionId == targetSectionId else { return }
                // The section is part of the hero state: Continue Watching can
                // change the episode line and description for the same title.
                // Publish it with the settled card, not with the first focus
                // callback during a rapid move.
                focusedSectionId = targetSectionId
                // Publish folder hero only when it actually changes.
                if focusedCollectionFolder?.id != folder.id {
                    focusedCollectionFolder = folder
                }
                if focusedMeta != nil {
                    focusedMeta = nil
                }
                heroBackdropEnrichmentPendingMetaID = nil
                TVHomeDebugTrace.log(
                    "hero.publish folder=\(folder.id) elapsedMs=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
                )
                return
            }

            guard let pendingMeta = focusWork.pendingFocusedMeta,
                  pendingMeta.id == targetMetaId,
                  focusWork.pendingSectionId == targetSectionId else { return }

            let prepared = collectionHome?.preparedHero(for: pendingMeta) ?? pendingMeta
            let settledMeta = cachedEnrichedHeroMeta(for: prepared)
            focusWork.pendingFocusedMeta = settledMeta

            // Leaving a folder hero: clear only after settle so backdrop stays frozen.
            focusedSectionId = targetSectionId
            if focusedCollectionFolder != nil {
                focusedCollectionFolder = nil
            }
            if focusedMeta?.id != settledMeta.id
                || (focusedMeta?.backgroundUrl == nil && settledMeta.backgroundUrl != nil) {
                focusedMeta = settledMeta
            }

            TVHomeDebugTrace.log(
                "hero.publish section=\(targetSectionId) meta=\(settledMeta.id) "
                    + "enrich=\(settledMeta.needsHeroMetadataEnrichment) "
                    + "elapsedMs=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
            )

            guard isActive, !isFullScreenOverlayPresented else {
                heroBackdropEnrichmentPendingMetaID = nil
                return
            }
            heroBackdropEnrichmentPendingMetaID = Self.shouldDeferPosterBackdropFallback(
                for: settledMeta,
                in: targetSectionId
            ) ? settledMeta.id : nil
            if focusWork.isWithinStartupGrace || isFastScrolling {
                focusWork.deferredPostGraceSettledWork = true
                return
            }
            focusWork.deferredPostGraceSettledWork = false
            runSettledPrefetchAndEnrichment(for: settledMeta, in: targetSectionId)
        }
    }

    @MainActor
    private func armStartupGracePeriodIfNeeded() {
        guard focusWork.startupGraceDeadline == 0 else { return }
        focusWork.startupGraceDeadline = CACurrentMediaTime() + TVHomePrefetchPlanner.startupGraceDuration
        focusWork.deferredPostGraceSettledWork = false
        focusWork.startupGraceTask?.cancel()
        focusWork.startupGraceTask = Task { @MainActor in
            let remaining = TVHomePrefetchPlanner.remainingStartupGraceNanoseconds(
                until: focusWork.startupGraceDeadline,
                now: CACurrentMediaTime()
            )
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: remaining)
            }
            guard !Task.isCancelled else { return }
            focusWork.startupGraceTask = nil
            triggerDeferredSettledPrefetchIfReady()
        }
    }

    @MainActor
    private func triggerDeferredSettledPrefetchIfReady() {
        guard focusWork.deferredPostGraceSettledWork,
              !focusWork.isWithinStartupGrace,
              !isFastScrolling,
              isActive,
              !isFullScreenOverlayPresented,
              focusWork.pendingFocusedFolder == nil,
              let settledMeta = focusWork.pendingFocusedMeta,
              let sectionId = focusWork.pendingSectionId else {
            return
        }
        focusWork.deferredPostGraceSettledWork = false
        runSettledPrefetchAndEnrichment(for: settledMeta, in: sectionId)
    }

    @MainActor
    private func runSettledPrefetchAndEnrichment(for settledMeta: NuvioMeta, in sectionId: String) {
        guard isActive,
              !isFullScreenOverlayPresented,
              !isFastScrolling,
              !focusWork.isWithinStartupGrace else {
            focusWork.deferredPostGraceSettledWork = true
            return
        }

        // Third-party catalog responses are often intentionally compact and omit
        // runtime/status and shelf artwork; full `/meta` also warms Details cache.
        if settledMeta.needsHeroMetadataEnrichment {
            enrichSettledCatalogMeta(settledMeta, in: sectionId)
        } else {
            warmSettledDetailsMetadataIfNeeded(settledMeta)
        }

        let sectionsSnapshot = visibleSections
        scheduleRowHeroRatingsPrefetchIfNeeded(
            sectionId: sectionId,
            focusedMetaID: settledMeta.id,
            sectionsSnapshot: sectionsSnapshot
        )
        scheduleAdjacentCardPrefetch(
            settledMeta: settledMeta,
            sectionId: sectionId,
            sectionsSnapshot: sectionsSnapshot
        )
        schedulePosterLookaheadPrefetch(
            settledMeta: settledMeta,
            sectionId: sectionId,
            sectionsSnapshot: sectionsSnapshot
        )
    }

    @MainActor
    private func warmSettledDetailsMetadataIfNeeded(_ settledMeta: NuvioMeta) {
        guard TVHomePrefetchPlanner.shouldWarmRemoteMetadata(for: settledMeta),
              (repository as? CinemetaCatalogRepository)?.isCachedFullMetadata(id: settledMeta.id) != true else {
            return
        }
        let repository = self.repository
        let targetId = settledMeta.id
        let targetType = settledMeta.type
        focusWork.settledDetailsWarmTask?.cancel()
        focusWork.settledDetailsWarmTask = Task.detached(priority: .utility) {
            _ = await Self.fetchMetadataWithTimeout(
                repository: repository,
                id: targetId,
                type: targetType,
                timeoutSeconds: 2.0
            )
        }
    }

    @MainActor
    private func scheduleRowHeroRatingsPrefetchIfNeeded(
        sectionId: String,
        focusedMetaID: String,
        sectionsSnapshot: [TVHomeSection]
    ) {
        let prefetchKey = "\(sectionId):\(focusedMetaID)"
        guard focusWork.lastRatingsPrefetchedSectionID != prefetchKey else { return }
        focusWork.rowRatingsPrefetchTask?.cancel()
        focusWork.rowRatingsBatchNetworkTask?.cancel()
        focusWork.rowRatingsBatchNetworkTask = nil
        focusWork.rowRatingsPrefetchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled,
                  isActive,
                  !isFullScreenOverlayPresented,
                  !isFastScrolling,
                  !focusWork.isWithinStartupGrace,
                  focusWork.pendingSectionId == sectionId else { return }
            focusWork.lastRatingsPrefetchedSectionID = prefetchKey
            let metas = TVHomePrefetchPlanner.rowRatingsPrefetchMetas(
                sections: sectionsSnapshot,
                focusedSectionID: sectionId,
                focusedMetaID: focusedMetaID
            )
            guard !metas.isEmpty else { return }
            let defaults = ProfileSettings.store(for: settingsProfileID)
            focusWork.rowRatingsBatchNetworkTask = AddonRatingsService.prefetchMDBListRowBatch(
                for: metas,
                defaults: defaults
            )
        }
    }

    @MainActor
    private func scheduleAdjacentCardPrefetch(
        settledMeta: NuvioMeta,
        sectionId: String,
        sectionsSnapshot: [TVHomeSection]
    ) {
        guard let row = sectionsSnapshot.first(where: { $0.id == sectionId }),
              let itemIndex = row.items.firstIndex(where: { $0.id == settledMeta.id }) else {
            return
        }
        let adjacentItems = TVHomePrefetchPlanner.adjacentItems(in: row.items, around: itemIndex)
        guard !adjacentItems.isEmpty else { return }

        let repository = self.repository
        let metadataContext = CinemetaCatalogRepository.metadataCacheContext
        let ratingsEnabled = AddonRatingsService.isHomeHeroRatingsEnabled(
            defaults: ProfileSettings.store(for: settingsProfileID)
        )
        let isMainHome = collectionHome == nil
        let defaults = ProfileSettings.store(for: settingsProfileID)
        let uncachedAdjacentMeta: [NuvioMeta] = adjacentItems.filter { item in
            TVHomePrefetchPlanner.shouldWarmRemoteMetadata(for: item)
                && (repository as? CinemetaCatalogRepository)?.isCachedFullMetadata(id: item.id) != true
        }
        focusWork.adjacentRatingsPrefetchTask?.cancel()
        focusWork.adjacentRatingsPrefetchTask = ratingsEnabled
            ? AddonRatingsService.prefetchHeroRatings(for: adjacentItems, defaults: defaults, maxConcurrent: 2)
            : nil

        focusWork.adjacentPrefetchTask?.cancel()
        focusWork.adjacentPrefetchTask = Task.detached(priority: .utility) {
            for item in adjacentItems {
                guard !Task.isCancelled else { return }
                if let backdropRaw = Self.preferredBackdropURL(for: item),
                   let backdropURL = URL(string: backdropRaw),
                   BackdropImageCache.shared.cachedImage(for: backdropURL) == nil {
                    _ = await BackdropImageCache.shared.image(for: backdropURL, priority: .utility)
                }
            }
            for item in uncachedAdjacentMeta {
                guard !Task.isCancelled else { return }
                guard let fetched = await Self.fetchMetadataWithTimeout(
                    repository: repository,
                    id: item.id,
                    type: item.type,
                    timeoutSeconds: 2.0
                ) else { continue }
                guard !Task.isCancelled, isMainHome, item.needsHeroMetadataEnrichment else { continue }
                let enrichmentKey = "\(metadataContext)\u{1f}\(item.type.lowercased())\u{1f}\(item.id)"
                await MainActor.run {
                    guard !Task.isCancelled,
                          metadataContext == CinemetaCatalogRepository.metadataCacheContext else { return }
                    focusWork.enrichedHeroMetadata[enrichmentKey] = fetched
                }
            }
        }
    }

    @MainActor
    private func schedulePosterLookaheadPrefetch(
        settledMeta: NuvioMeta,
        sectionId: String,
        sectionsSnapshot: [TVHomeSection]
    ) {
        let appearance = CardAppearance.stored(in: ProfileSettings.store(for: settingsProfileID))
        let tileShapesBySectionID = sectionsSnapshot.reduce(into: [String: CollectionTileShape]()) { result, section in
            result[section.id] = effectiveTileShape(for: section)
        }
        let requests = TVHomePrefetchPlanner.posterLookaheadRequests(
            sections: sectionsSnapshot,
            focusedSectionID: sectionId,
            focusedMetaID: settledMeta.id,
            tileShapesBySectionID: tileShapesBySectionID,
            homeLayout: homeLayout,
            continueWatchingByMetaId: continueWatchingByMetaId,
            customPosterURLPattern: appearance.customPosterURLPattern,
            customPosterScreen: collectionHome == nil ? .home : .collections,
            customPosterEnabledScreens: appearance.customPosterEnabledScreens,
            cardSizeScale: AppCardStyle.cardSizeScale(for: appearance.cardSize),
            displayScale: UIScreen.main.scale
        )
        focusWork.posterPrefetchTask?.cancel()
        guard !requests.isEmpty else {
            focusWork.posterPrefetchTask = nil
            return
        }
        focusWork.posterPrefetchTask = Task.detached(priority: .background) {
            await PosterArtworkCache.shared.prefetch(requests, maxConcurrent: 3)
        }
    }

    private enum EnrichmentFetchOutcome {
        case completed(NuvioMeta?)
        case timedOut
    }

    private static func fetchMetadataWithTimeout(
        repository: CatalogRepository,
        id: String,
        type: String,
        timeoutSeconds: Double = 2.0
    ) async -> NuvioMeta? {
        await withTaskGroup(of: EnrichmentFetchOutcome.self) { group in
            group.addTask {
                let meta = try? await repository.getMetadata(id: id, type: type)
                return .completed(meta)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                return .timedOut
            }
            defer { group.cancelAll() }
            if let first = await group.next() {
                switch first {
                case .completed(let meta):
                    return meta
                case .timedOut:
                    TVHomeDebugTrace.log("hero.enrich timed out after \(timeoutSeconds)s for \(id)")
                    return nil
                }
            }
            return nil
        }
    }

    @MainActor
    private func cachedEnrichedHeroMeta(for meta: NuvioMeta) -> NuvioMeta {
        let metadataContext = CinemetaCatalogRepository.metadataCacheContext
        if AnimeSource.isAnimeTitleID(meta.id) {
            let enrichmentKey = "\(metadataContext)\u{1f}anilist\u{1f}\(meta.id)"
            return focusWork.enrichedHeroMetadata[enrichmentKey] ?? meta
        }
        let enrichmentKey = "\(metadataContext)\u{1f}\(meta.type.lowercased())\u{1f}\(meta.id)"
        if let cached = focusWork.enrichedHeroMetadata[enrichmentKey] {
            return meta.fillingMissingHeroMetadata(from: cached)
        }
        return meta
    }

    /// Fetches (or reuses the cached) full `/meta` record for a catalog card
    /// focus has rested on and merges the missing fields into it. Debounced by
    /// `scheduleHeroSettle`, so rapid navigation never generates a request per
    /// card passed over. The fetch and decoding run off-main-thread via
    /// `Task.detached(priority: .utility)`. The merged record replaces
    /// `focusedMeta` (hero) and the pending focus target without stalling `@MainActor`.
    @MainActor
    private func enrichSettledCatalogMeta(_ settledMeta: NuvioMeta, in sectionId: String) {
        // Settings → Integrations → AniList: an AniList card already has its description and
        // rating. Its full details would cost AniList requests on every focus, so only its
        // background and logo are asked, from ani.zip.
        if AnimeSource.isAnimeTitleID(settledMeta.id) {
            enrichAniListHero(settledMeta, in: sectionId)
            return
        }
        let metadataContext = CinemetaCatalogRepository.metadataCacheContext
        let enrichmentKey = "\(metadataContext)\u{1f}\(settledMeta.type.lowercased())\u{1f}\(settledMeta.id)"
        if let cached = focusWork.enrichedHeroMetadata[enrichmentKey] {
            if heroBackdropEnrichmentPendingMetaID == settledMeta.id {
                heroBackdropEnrichmentPendingMetaID = nil
            }
            let merged = settledMeta.fillingMissingHeroMetadata(from: cached)
            guard focusWork.pendingFocusedMeta?.id == settledMeta.id,
                  focusWork.pendingSectionId == sectionId,
                  focusWork.pendingFocusedFolder == nil else {
                return
            }
            focusedMeta = merged
            focusWork.pendingFocusedMeta = merged
            TVHomeDebugTrace.log("hero.enrich published cached hero item=\(settledMeta.id)")
            return
        }

        let repository = self.repository
        let targetId = settledMeta.id
        let targetType = settledMeta.type
        focusWork.heroEnrichmentTask?.cancel()
        focusWork.heroEnrichmentTask = Task { @MainActor in
            let fetched = await Task.detached(priority: .utility, operation: {
                await Self.fetchMetadataWithTimeout(
                    repository: repository,
                    id: targetId,
                    type: targetType,
                    timeoutSeconds: 2.0
                )
            }).value
            guard !Task.isCancelled,
                  metadataContext == CinemetaCatalogRepository.metadataCacheContext else { return }
            if heroBackdropEnrichmentPendingMetaID == settledMeta.id {
                heroBackdropEnrichmentPendingMetaID = nil
            }
            guard let fetched else { return }
            focusWork.enrichedHeroMetadata[enrichmentKey] = fetched
            let merged = settledMeta.fillingMissingHeroMetadata(from: fetched)
            guard focusWork.pendingFocusedMeta?.id == settledMeta.id,
                  focusWork.pendingSectionId == sectionId,
                  focusWork.pendingFocusedFolder == nil else {
                return
            }
            focusedMeta = merged
            focusWork.pendingFocusedMeta = merged
            TVHomeDebugTrace.log("hero.enrich published merged hero item=\(settledMeta.id)")
        }
    }

    @MainActor
    private func enrichAniListHero(_ settledMeta: NuvioMeta, in sectionId: String) {
        let metadataContext = CinemetaCatalogRepository.metadataCacheContext
        let enrichmentKey = "\(metadataContext)\u{1f}anilist\u{1f}\(settledMeta.id)"
        if let cached = focusWork.enrichedHeroMetadata[enrichmentKey] {
            if heroBackdropEnrichmentPendingMetaID == settledMeta.id {
                heroBackdropEnrichmentPendingMetaID = nil
            }
            publishAniListHero(cached, for: settledMeta, in: sectionId)
            return
        }
        focusWork.heroEnrichmentTask?.cancel()
        focusWork.heroEnrichmentTask = Task { @MainActor in
            let artwork = await AniListService.heroArtwork(for: settledMeta)
            guard !Task.isCancelled,
                  metadataContext == CinemetaCatalogRepository.metadataCacheContext else { return }
            if heroBackdropEnrichmentPendingMetaID == settledMeta.id {
                heroBackdropEnrichmentPendingMetaID = nil
            }
            guard let artwork else { return }
            let hero = AniListMetaBuilder.applying(artwork, to: settledMeta)
            focusWork.enrichedHeroMetadata[enrichmentKey] = hero
            publishAniListHero(hero, for: settledMeta, in: sectionId)
        }
    }

    @MainActor
    private func publishAniListHero(_ hero: NuvioMeta, for settledMeta: NuvioMeta, in sectionId: String) {
        guard focusWork.pendingFocusedMeta?.id == settledMeta.id,
              focusWork.pendingSectionId == sectionId,
              focusWork.pendingFocusedFolder == nil else {
            return
        }
        focusedMeta = hero
        focusWork.pendingFocusedMeta = hero
        TVHomeDebugTrace.log("hero.enrich published AniList artwork item=\(settledMeta.id)")
    }

    @MainActor
    private func loadMoreSectionIfNeeded(sectionId: String, currentItem: NuvioMeta) {
        if let collectionHome {
            guard isActive, !isFullScreenOverlayPresented else { return }
            collectionHome.loadMore(rowID: sectionId, currentItem: currentItem)
            return
        }
        // The resume row is built locally from the ledger rather than fetched
        // from an add-on catalog, so it pages through its own path.
        if sectionId == TVHomeSection.continueWatchingId {
            loadMoreContinueWatchingIfNeeded(currentItem: currentItem)
            return
        }
        if sectionId == TVHomeSection.upcomingId || sectionId == TVHomeSection.calendarTodayId {
            return
        }
        guard let sectionIndex = store.sections.firstIndex(where: { $0.id == sectionId }) else { return }
        let section = store.sections[sectionIndex]
        guard section.hasMore,
              !section.isLoadingMore,
              let contentType = section.contentType,
              let catalogId = section.catalogId,
              let itemIndex = section.items.firstIndex(where: { $0.id == currentItem.id }),
              pendingInitialFocusCardKey == nil,
              !suppressReturnFocusAnimations,
              (itemIndex > 0 || section.items.count > TVHomeRowPrefetchThreshold),
              itemIndex >= max(section.items.count - TVHomeRowPrefetchThreshold, 0) else {
            return
        }

        let requestedSkip = section.nextSkip ?? section.items.count

        // Some add-ons return hundreds of items in their first response. Home
        // mounts them in small batches to keep the horizontal row responsive;
        // reveal those before making another network request. These records
        // skipped the TMDB enrichment the first 18 items went through, so pass
        // the batch through the same preparation so post-18 cards show the
        // same shelf artwork (logo/backdrop) as the head of the row.
        if !section.pendingItems.isEmpty {
            let batchCount = min(50, section.pendingItems.count)
            let batch = Array(section.pendingItems.prefix(batchCount))
            store.sections[sectionIndex].pendingItems.removeFirst(batchCount)
            let existingIds = Set(store.sections[sectionIndex].items.map(\.homeTitleIdentity))
            store.sections[sectionIndex].items.append(contentsOf: batch.filter { !existingIds.contains($0.homeTitleIdentity) })
            store.sections[sectionIndex].hasMore =
                !store.sections[sectionIndex].pendingItems.isEmpty
                || (store.sections[sectionIndex].contentType != nil && store.sections[sectionIndex].catalogId != nil)
            store.sections[sectionIndex].isLoadingMore = true
            Task.detached {
                let enrichedBatch = await TmdbDetailsService.localizedMetadata(for: batch)
                let enrichedById = Dictionary(TVHomeCardIdentity.uniqueTitles(enrichedBatch).map { ($0.homeTitleIdentity, $0) }, uniquingKeysWith: { first, _ in first })
                await MainActor.run {
                    defer {
                        if let latestIndex = store.sections.firstIndex(where: { $0.id == sectionId }) {
                            store.sections[latestIndex].isLoadingMore = false
                        }
                    }
                    guard let latestIndex = store.sections.firstIndex(where: { $0.id == sectionId }) else {
                        return
                    }
                    store.sections[latestIndex].items = store.sections[latestIndex].items.map { item in
                        enrichedById[item.homeTitleIdentity] ?? item
                    }
                }
            }
            return
        }

        store.sections[sectionIndex].isLoadingMore = true

        let repo = repository
        Task.detached {
            do {
                let page = try await repo.browseCatalog(
                    addonId: section.addonId,
                    manifestURL: section.manifestURL,
                    contentType: contentType,
                    catalogId: catalogId,
                    skip: requestedSkip,
                    genre: section.catalogGenre
                )

                await MainActor.run {
                    guard let latestIndex = store.sections.firstIndex(where: { $0.id == sectionId }) else { return }
                    let existingIds = Set(store.sections[latestIndex].items.map(\.homeTitleIdentity))
                    let newItems = page.items.filter { !existingIds.contains($0.homeTitleIdentity) }

                    store.sections[latestIndex].items.append(contentsOf: newItems)
                    store.sections[latestIndex].nextSkip = page.nextSkip ?? (requestedSkip + page.items.count)
                    store.sections[latestIndex].hasMore = page.hasMore && !newItems.isEmpty
                    store.sections[latestIndex].isLoadingMore = false
                }
            } catch {
                await MainActor.run {
                    guard let latestIndex = store.sections.firstIndex(where: { $0.id == sectionId }) else { return }
                    store.sections[latestIndex].isLoadingMore = false
                }
            }
        }
    }

    @MainActor
    private func checkAndTriggerAutoRefresh() {
        guard isActive && !isFullScreenOverlayPresented else { return }
        if let collectionHome, collectionHome.requiresReload {
            homeReloadTask?.cancel()
            let identity = contentIdentity
            homeReloadTask = Task { @MainActor in await load(for: identity, forceReload: true) }
            return
        }
        guard let lastLoaded = store.lastLoadedAt else { return }

        let thresholdSeconds: TimeInterval?
        switch catalogAutoRefreshInterval {
        case "15m", "15 Minutes":
            thresholdSeconds = 15 * 60
        case "30m", "30 Minutes":
            thresholdSeconds = 30 * 60
        case "1h", "1 Hour":
            thresholdSeconds = 60 * 60
        case "Always", "Every Time":
            thresholdSeconds = 0
        default:
            thresholdSeconds = nil
        }

        // A Home that loaded with some catalogs missing (an add-on timed out, the
        // network was not ready yet) stays that way for the whole session otherwise:
        // the store counts it as loaded, and the automatic retry right after the load
        // gives up when the same rows fail twice. Try again on the next return to
        // Home, whatever the auto-refresh setting says.
        let partialRetrySeconds: TimeInterval? = collectionHome != nil && repository.homeCatalogLoadWasPartial
            ? Self.partialHomeRetryInterval
            : nil
        guard let threshold = [thresholdSeconds, partialRetrySeconds].compactMap({ $0 }).min() else { return }
        let elapsed = Date().timeIntervalSince(lastLoaded)
        if elapsed >= threshold {
            TVHomeDebugTrace.log("home.autoRefresh triggered elapsed=\(Int(elapsed))s threshold=\(Int(threshold))s")
            if collectionHome == nil {
                let key = TVHomeMainCatalogLoadKey(
                    identity: contentIdentity,
                    catalogInputSignature: repository.homeCatalogInputSignature,
                    tmdbSettingsKey: tmdbHomeSettingsKey,
                    isGridLayout: homeLayout == "Grid View"
                )
                guard store.isLoaded(for: key), !store.isLoading(for: contentIdentity) else { return }
                var protectedSectionIDs = Set<String>()
                if let focusedSectionId { protectedSectionIDs.insert(focusedSectionId) }
                protectedSectionIDs.formUnion(
                    store.sections
                        .filter { rowScrollStore.index(for: $0.id) > 0 }
                        .map(\.id)
                )
                store.refreshLoadedMainCatalogRows(for: key, protectedSectionIDs: protectedSectionIDs)
                return
            }
            homeReloadTask?.cancel()
            let identity = contentIdentity
            homeReloadTask = Task { @MainActor in
                await load(for: identity, forceReload: true)
            }
        }
    }

    @MainActor
    private func refreshHomeSection(sectionId: String) {
        if collectionHome != nil {
            homeReloadTask?.cancel()
            let identity = contentIdentity
            homeReloadTask = Task { @MainActor in await load(for: identity, forceReload: true) }
            return
        }
        if sectionId == TVHomeSection.continueWatchingId {
            scheduleContinueWatchingRefresh()
            onRequestAccountRefresh(true)
            return
        }
        if sectionId == TVHomeSection.upcomingId {
            scheduleContinueWatchingRefresh()
            return
        }
        if sectionId == TVHomeSection.calendarTodayId {
            CalendarViewModel.shared.load()
            return
        }
        guard let sectionIndex = store.sections.firstIndex(where: { $0.id == sectionId }) else { return }
        let section = store.sections[sectionIndex]
        store.sections[sectionIndex].isLoadingMore = true

        Task { @MainActor in
            defer {
                if let idx = store.sections.firstIndex(where: { $0.id == sectionId }) {
                    store.sections[idx].isLoadingMore = false
                }
            }

            if section.isCollectionRow {
                let collections = await loadCollectionSections()
                if let matchingCol = collections.first(where: { $0.id == sectionId }),
                   let idx = store.sections.firstIndex(where: { $0.id == sectionId }) {
                    store.sections[idx] = matchingCol
                }
                return
            }

            guard let contentType = section.contentType, let catalogId = section.catalogId else { return }
            do {
                let page = try await repository.browseCatalog(
                    addonId: section.addonId,
                    manifestURL: section.manifestURL,
                    contentType: contentType,
                    catalogId: catalogId,
                    skip: 0,
                    genre: section.catalogGenre
                )
                guard let idx = store.sections.firstIndex(where: { $0.id == sectionId }) else { return }
                store.sections[idx].items = page.items
                store.sections[idx].nextSkip = page.nextSkip ?? page.items.count
                store.sections[idx].hasMore = page.hasMore && !page.items.isEmpty
                store.sections[idx].pendingItems = []
                TVHomeDebugTrace.log("home.refreshSection succeeded section=\(sectionId) count=\(page.items.count)")
            } catch {
                TVHomeDebugTrace.log("home.refreshSection failed section=\(sectionId) error=\(error.localizedDescription)")
            }
        }
    }

    private func scheduleLandscapeFocus(cardKey: String) {
        focusWork.landscapeScheduler.schedule(
            cardKey: cardKey,
            enabled: !suppressReturnFocusAnimations && focusedPosterBackdropEnabled,
            delaySeconds: focusedPosterBackdropDelay,
            current: landscapeFocusedId,
            publish: { key in landscapeFocusedId = key }
        )
    }

    private func armReturnFocusAnimationSuppression() {
        returnFocusAnimationGeneration &+= 1
        let generation = returnFocusAnimationGeneration
        TVHomeDebugTrace.log("home.suppressReturnFocusAnimations armed gen=\(generation)")
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            suppressReturnFocusAnimations = true
            landscapeFocusedId = nil
        }
        focusWork.landscapeScheduler.cancel()

        // Safety fallback: Never leave animations suppressed for longer than 0.5s.
        // If focus restoration takes longer, lands on an unpredicted card, or misses
        // a callback, restore normal motion so scrolling never stays stiff or slow.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard self.isActive, self.returnFocusAnimationGeneration == generation else { return }
            if self.suppressReturnFocusAnimations {
                TVHomeDebugTrace.log("home.suppressReturnFocusAnimations safety timer expired gen=\(generation), releasing suppression")
                self.releaseReturnFocusAnimationSuppression()
            }
        }
    }

    private func releaseReturnFocusAnimationSuppression() {
        guard suppressReturnFocusAnimations else { return }
        let generation = returnFocusAnimationGeneration
        TVHomeDebugTrace.log("home.suppressReturnFocusAnimations scheduling release gen=\(generation)")

        // Let the restored card and row settle for a couple of frames while
        // animations are disabled, then restore normal navigation motion.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard isActive, returnFocusAnimationGeneration == generation else { return }
            TVHomeDebugTrace.log("home.suppressReturnFocusAnimations released gen=\(generation)")
            suppressReturnFocusAnimations = false
            if pendingInitialFocusCardKey != nil {
                pendingInitialFocusCardKey = nil
            }

            // Switching tabs leaves `focusedCardID` intact, so coming back
            // from Settings does not emit PosterCard's normal onFocus callback.
            // Restart the landscape settle timer for that retained card once
            // the no-animation restoration window has finished.
            if let focusedCardID = currentFocusedCardID {
                scheduleLandscapeFocus(cardKey: focusedCardID)
            }
        }
    }

    /// Fast-scroll tracking (matching Android DpadFastScrollModifier):
    /// suppresses intermediate card focus oscillations during continuous remote holding or rapid swiping.
    private func recordFocusTransition() {
        let now = CACurrentMediaTime()
        let delta = now - focusWork.lastFocusTransitionTime
        focusWork.lastFocusTransitionTime = now
        let deltaMs = String(format: "%.1f", delta * 1000)
        if delta > 0 && delta <= 0.28 {
            if !isFastScrolling {
                isFastScrolling = true
                store.suspendMainHomePublicationForFastScrolling = true
                focusWork.cancelPrefetchWork()
                TVHomeDebugTrace.log("⚡️ [FAST_SCROLL_ENTER] delta=\(deltaMs)ms -> isFastScrolling=true")
            }
        }
        TVHomeDebugTrace.log("🕹 [FOCUS_TRANSITION] delta=\(deltaMs)ms isFastScrolling=\(isFastScrolling)")
        focusWork.fastScrollSettleTask?.cancel()
        focusWork.fastScrollSettleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            TVHomeDebugTrace.log("🏁 [FAST_SCROLL_SETTLE] 180ms rest -> isFastScrolling=false")
            self.isFastScrolling = false
            self.store.suspendMainHomePublicationForFastScrolling = false
            self.triggerDeferredSettledPrefetchIfReady()
        }
    }

    private func clearLandscapeFocus(cardKey: String) {
        if focusWork.landscapeScheduler.pending == cardKey {
            focusWork.landscapeScheduler.cancel()
        }

        if !focusWork.defersOverlayPreparation, landscapeFocusedId == cardKey {
            landscapeFocusedId = nil
        }
    }

    /// Prepare annotations outside focus-driven body evaluation. Resolve the
    /// current collection definition so deletes and artwork edits are honored.
    private struct ContinueWatchingSpoilerOutput: Sendable {
        let completedLedgerEpisodeKeysByContentID: [String: Set<String>]
        let hasCachedCompletedLedgerEvidence: Bool
        let revealableNextEpisodeMetaIDs: Set<String>?
    }

    private struct PreparedContinueWatchingPayload: Sendable {
        let origins: [String: CollectionOriginPresentation]
        let plexSnapshot: PlexContinueWatchingMerge.Snapshot
        let appliedSort: String
        let rawItems: [ContinueWatchingItem]
        let isUnchanged: Bool
        let items: [ContinueWatchingItem]
        let metas: [NuvioMeta]
        let upcoming: [ContinueWatchingItem]
        let upcomingMetas: [NuvioMeta]
        let byMetaId: [String: ContinueWatchingItem]
        let indexByMetaId: [String: Int]
        let itemIDs: [String]
        let spoiler: ContinueWatchingSpoilerOutput
    }

    nonisolated private static func isContinueWatchingItemVisible(
        _ item: ContinueWatchingItem,
        hideUnreleased: Bool,
        showUnairedNextUp: Bool
    ) -> Bool {
        let isNextUpAllowed = !item.isUpNextEntry || ContinueWatchingFeatureFlags.nextUpCardsEnabled
        let isMetaVisible = !hideUnreleased || !ContentReleasePolicy.isUnreleased(item.meta)
        let isAiredAllowed = showUnairedNextUp || !item.isUpNextEntry || item.hasAired || item.isAiringToday
        let notDismissed = !ContinueWatchingDismissStore.isDismissed(item)
        return isNextUpAllowed && isMetaVisible && isAiredAllowed && notDismissed
    }

    nonisolated private static func computeContinueWatchingOrigins(
        for items: [ContinueWatchingItem],
        profileID: String,
        isOriginEnabled: Bool
    ) -> [String: CollectionOriginPresentation] {
        guard isOriginEnabled else { return [:] }
        let services = CollectionOriginPresentation.configured(profileID: profileID)
        return CollectionPlaybackOriginStore.presentations(
            for: items.filter { !$0.isUpNextEntry }.map(\.meta),
            profileID: profileID,
            services: services
        )
    }

    nonisolated private static func computeNextEpisodeSpoilerEligibility(
        for items: [ContinueWatchingItem],
        revealNextEpisodeSpoilers: Bool,
        hasCachedCompletedLedgerEvidence: Bool,
        existingLedgerKeys: [String: Set<String>],
        refreshCompletedLedgerEvidence: Bool,
        force: Bool
    ) -> ContinueWatchingSpoilerOutput {
        var latestEvidence = existingLedgerKeys
        var hasCachedEvidence = hasCachedCompletedLedgerEvidence
        var ledgerEvidenceChanged = false
        if refreshCompletedLedgerEvidence || (revealNextEpisodeSpoilers && !hasCachedEvidence) {
            latestEvidence = EpisodeSpoilerPolicy.completedLedgerEpisodeKeysByContentID()
            ledgerEvidenceChanged = !hasCachedEvidence || latestEvidence != existingLedgerKeys
            hasCachedEvidence = true
        }

        guard revealNextEpisodeSpoilers else {
            return ContinueWatchingSpoilerOutput(
                completedLedgerEpisodeKeysByContentID: latestEvidence,
                hasCachedCompletedLedgerEvidence: hasCachedEvidence,
                revealableNextEpisodeMetaIDs: []
            )
        }
        guard force || ledgerEvidenceChanged else {
            return ContinueWatchingSpoilerOutput(
                completedLedgerEpisodeKeysByContentID: latestEvidence,
                hasCachedCompletedLedgerEvidence: hasCachedEvidence,
                revealableNextEpisodeMetaIDs: nil
            )
        }

        let snapshot = WatchedStore.currentSnapshot()
        var eligibleMetaIDs = Set<String>()
        for item in items where item.isUpNextEntry {
            guard let numbers = item.episodeNumbers else { continue }
            let watchedKeys = EpisodeSpoilerPolicy.watchedEpisodeKeys(
                for: item.meta,
                in: item.meta.videos,
                snapshot: snapshot,
                completedLedgerKeysByContentID: latestEvidence
            )
            let revealableKey = EpisodeSpoilerPolicy.revealableNextEpisodeKey(
                in: item.meta.videos,
                watchedEpisodeKeys: watchedKeys
            )
            if revealableKey == "\(numbers.season):\(numbers.episode)" {
                eligibleMetaIDs.insert(item.meta.id)
            }
        }
        return ContinueWatchingSpoilerOutput(
            completedLedgerEpisodeKeysByContentID: latestEvidence,
            hasCachedCompletedLedgerEvidence: hasCachedEvidence,
            revealableNextEpisodeMetaIDs: eligibleMetaIDs
        )
    }

    nonisolated private static func prepareContinueWatchingPayload(
        sourceItems: [ContinueWatchingItem],
        plexMergeInput: PlexContinueWatchingMerge.MergeInput,
        hideUnreleased: Bool,
        showUnairedNextUp: Bool,
        continueWatchingSort: String,
        appliedContinueWatchingSort: String?,
        previousRawItems: [ContinueWatchingItem],
        originProfileID: String,
        isOriginEnabled: Bool,
        revealNextEpisodeSpoilers: Bool,
        hasCachedCompletedLedgerEvidence: Bool,
        completedLedgerEpisodeKeysByContentID: [String: Set<String>]
    ) -> PreparedContinueWatchingPayload {
        let preparedPlex = PlexContinueWatchingMerge.prepareMerge(
            into: sourceItems,
            input: plexMergeInput
        ) { item in
            isContinueWatchingItemVisible(
                item,
                hideUnreleased: hideUnreleased,
                showUnairedNextUp: showUnairedNextUp
            )
        }
        let rawItems = preparedPlex.merged
        let origins = computeContinueWatchingOrigins(
            for: rawItems,
            profileID: originProfileID,
            isOriginEnabled: isOriginEnabled
        )

        let isIdentical = appliedContinueWatchingSort == continueWatchingSort
            && previousRawItems.count == rawItems.count
            && zip(previousRawItems, rawItems).allSatisfy { $0.isContentEqual(to: $1) }
        if isIdentical {
            return PreparedContinueWatchingPayload(
                origins: origins,
                plexSnapshot: preparedPlex.snapshot,
                appliedSort: continueWatchingSort,
                rawItems: rawItems,
                isUnchanged: true,
                items: [],
                metas: [],
                upcoming: [],
                upcomingMetas: [],
                byMetaId: [:],
                indexByMetaId: [:],
                itemIDs: [],
                spoiler: ContinueWatchingSpoilerOutput(
                    completedLedgerEpisodeKeysByContentID: completedLedgerEpisodeKeysByContentID,
                    hasCachedCompletedLedgerEvidence: hasCachedCompletedLedgerEvidence,
                    revealableNextEpisodeMetaIDs: nil
                )
            )
        }

        let (items, upcoming): ([ContinueWatchingItem], [ContinueWatchingItem]) = {
            if continueWatchingSort == "Separate Upcoming Row" {
                let released = ContinueWatchingSortPolicy.sorted(rawItems, preference: continueWatchingSort)
                let unreleased = ContinueWatchingSortPolicy.upcomingItems(rawItems)
                return (released, unreleased)
            } else {
                return (ContinueWatchingSortPolicy.sorted(rawItems, preference: continueWatchingSort), [])
            }
        }()

        let all = items + upcoming
        var byMetaId = Dictionary<String, ContinueWatchingItem>(minimumCapacity: all.count)
        var indexByMetaId = Dictionary<String, Int>(minimumCapacity: items.count)
        for (index, item) in items.enumerated() {
            if let existing = byMetaId[item.meta.id], existing.lastWatchedAt >= item.lastWatchedAt {
                continue
            }
            byMetaId[item.meta.id] = item
            indexByMetaId[item.meta.id] = index
        }
        for item in upcoming where byMetaId[item.meta.id] == nil {
            byMetaId[item.meta.id] = item
        }

        let spoiler = computeNextEpisodeSpoilerEligibility(
            for: Array(byMetaId.values),
            revealNextEpisodeSpoilers: revealNextEpisodeSpoilers,
            hasCachedCompletedLedgerEvidence: hasCachedCompletedLedgerEvidence,
            existingLedgerKeys: completedLedgerEpisodeKeysByContentID,
            refreshCompletedLedgerEvidence: false,
            force: true
        )

        return PreparedContinueWatchingPayload(
            origins: origins,
            plexSnapshot: preparedPlex.snapshot,
            appliedSort: continueWatchingSort,
            rawItems: rawItems,
            isUnchanged: false,
            items: items,
            metas: items.map { $0.meta.persistenceSnapshot },
            upcoming: upcoming,
            upcomingMetas: upcoming.map { $0.meta.persistenceSnapshot },
            byMetaId: byMetaId,
            indexByMetaId: indexByMetaId,
            itemIDs: items.map(\.meta.id),
            spoiler: spoiler
        )
    }

    private func refreshContinueWatchingOrigins(_ items: [ContinueWatchingItem]) {
        focusWork.originsRefreshGeneration &+= 1
        focusWork.originsRefreshTask?.cancel()
        focusWork.originsRefreshTask = nil
        let isOriginEnabled = collectionHome == nil
            && ProfileSettings.activeProfileID == contentIdentity.profileId
        let origins = Self.computeContinueWatchingOrigins(
            for: items,
            profileID: contentIdentity.profileId,
            isOriginEnabled: isOriginEnabled
        )
        if origins != continueWatchingOrigins { continueWatchingOrigins = origins }
    }

    private func scheduleContinueWatchingOriginsRefresh(_ items: [ContinueWatchingItem]) {
        let isOriginEnabled = collectionHome == nil
            && ProfileSettings.activeProfileID == contentIdentity.profileId
        let profileID = contentIdentity.profileId
        let identity = contentIdentity
        focusWork.originsRefreshGeneration &+= 1
        let generation = focusWork.originsRefreshGeneration
        focusWork.originsRefreshTask?.cancel()
        focusWork.originsRefreshTask = Task.detached(priority: .userInitiated) {
            let origins = Self.computeContinueWatchingOrigins(
                for: items,
                profileID: profileID,
                isOriginEnabled: isOriginEnabled
            )
            await MainActor.run {
                guard !Task.isCancelled,
                      focusWork.originsRefreshGeneration == generation,
                      contentIdentity == identity else { return }
                if origins != continueWatchingOrigins {
                    continueWatchingOrigins = origins
                }
            }
        }
    }

    /// Publish Continue Watching and derived lookups together, outside body.
    /// The Top Shelf's Continue Watching in the order Home shows it.
    private func writeDisplayedContinueWatchingToTopShelf() {
        TVHomeDebugTrace.measure("home.topShelf.write") {
            ContinueWatchingStore.writeTopShelfFeed(from: continueWatching + upcomingItems)
        }
    }

    private func applySpoilerOutput(_ output: ContinueWatchingSpoilerOutput) {
        completedLedgerEpisodeKeysByContentID = output.completedLedgerEpisodeKeysByContentID
        hasCachedCompletedLedgerEvidence = output.hasCachedCompletedLedgerEvidence
        if let eligibleMetaIDs = output.revealableNextEpisodeMetaIDs,
           eligibleMetaIDs != revealableNextEpisodeMetaIDs {
            revealableNextEpisodeMetaIDs = eligibleMetaIDs
        }
    }

    private func applyPreparedContinueWatching(_ prepared: PreparedContinueWatchingPayload) {
        PlexContinueWatchingMerge.commitLatestSnapshot(prepared.plexSnapshot)
        if prepared.origins != continueWatchingOrigins {
            continueWatchingOrigins = prepared.origins
        }
        if prepared.isUnchanged {
            scheduleNextEpisodeSpoilerEligibilityRefresh(
                for: Array(continueWatchingByMetaId.values),
                force: true
            )
            return
        }
        TVHomeDebugTrace.log(
            "cw.set incoming=\(prepared.rawItems.count) showing=\(prepared.items.count) upcoming=\(prepared.upcoming.count) "
                + "upNext=\(prepared.rawItems.filter(\.isUpNextEntry).count)"
        )
        appliedContinueWatchingSort = prepared.appliedSort
        rawContinueWatchingItems = prepared.rawItems
        continueWatching = prepared.items
        continueWatchingMetas = prepared.metas
        upcomingItems = prepared.upcoming
        upcomingMetas = prepared.upcomingMetas
        continueWatchingByMetaId = prepared.byMetaId
        continueWatchingIndexByMetaId = prepared.indexByMetaId
        continueWatchingIDs = prepared.itemIDs
        applySpoilerOutput(prepared.spoiler)
    }

    private func setContinueWatching(_ sourceItems: [ContinueWatchingItem]) {
#if NUVIO_SIDEBAR_WATCHDOG
        let operation = TVHomeDebugTrace.beginHomeOperation("home.cw.apply")
        defer { TVHomeDebugTrace.endHomeOperation(operation) }
#endif
        focusWork.localContinueWatchingGeneration &+= 1
        focusWork.localContinueWatchingTask?.cancel()
        focusWork.localContinueWatchingTask = nil
        focusWork.originsRefreshGeneration &+= 1
        focusWork.originsRefreshTask?.cancel()
        focusWork.originsRefreshTask = nil
        focusWork.spoilerEligibilityGeneration &+= 1
        focusWork.spoilerEligibilityTask?.cancel()
        focusWork.spoilerEligibilityTask = nil

        let isOriginEnabled = collectionHome == nil
            && ProfileSettings.activeProfileID == contentIdentity.profileId
        let prepared = Self.prepareContinueWatchingPayload(
            sourceItems: sourceItems,
            plexMergeInput: PlexContinueWatchingMerge.captureMergeInput(),
            hideUnreleased: hideUnreleased,
            showUnairedNextUp: showUnairedNextUp,
            continueWatchingSort: continueWatchingSort,
            appliedContinueWatchingSort: appliedContinueWatchingSort,
            previousRawItems: rawContinueWatchingItems,
            originProfileID: contentIdentity.profileId,
            isOriginEnabled: isOriginEnabled,
            revealNextEpisodeSpoilers: revealNextEpisodeSpoilers,
            hasCachedCompletedLedgerEvidence: hasCachedCompletedLedgerEvidence,
            completedLedgerEpisodeKeysByContentID: completedLedgerEpisodeKeysByContentID
        )
        applyPreparedContinueWatching(prepared)
    }

    private func refreshNextEpisodeSpoilerEligibility(
        for items: [ContinueWatchingItem],
        refreshCompletedLedgerEvidence: Bool = false,
        force: Bool = false
    ) {
#if NUVIO_SIDEBAR_WATCHDOG
        let operation = TVHomeDebugTrace.beginHomeOperation("home.cw.spoilerEligibility")
        defer { TVHomeDebugTrace.endHomeOperation(operation) }
#endif
        let output = Self.computeNextEpisodeSpoilerEligibility(
            for: items,
            revealNextEpisodeSpoilers: revealNextEpisodeSpoilers,
            hasCachedCompletedLedgerEvidence: hasCachedCompletedLedgerEvidence,
            existingLedgerKeys: completedLedgerEpisodeKeysByContentID,
            refreshCompletedLedgerEvidence: refreshCompletedLedgerEvidence,
            force: force
        )
        applySpoilerOutput(output)
    }

    private func scheduleNextEpisodeSpoilerEligibilityRefresh(
        for items: [ContinueWatchingItem],
        refreshCompletedLedgerEvidence: Bool = false,
        force: Bool = false
    ) {
        let revealSpoilers = revealNextEpisodeSpoilers
        let hasCachedEvidence = hasCachedCompletedLedgerEvidence
        let existingLedgerKeys = completedLedgerEpisodeKeysByContentID
        let identity = contentIdentity
        focusWork.spoilerEligibilityGeneration &+= 1
        let generation = focusWork.spoilerEligibilityGeneration
        focusWork.spoilerEligibilityTask?.cancel()
        focusWork.spoilerEligibilityTask = Task.detached(priority: .userInitiated) {
            let output = Self.computeNextEpisodeSpoilerEligibility(
                for: items,
                revealNextEpisodeSpoilers: revealSpoilers,
                hasCachedCompletedLedgerEvidence: hasCachedEvidence,
                existingLedgerKeys: existingLedgerKeys,
                refreshCompletedLedgerEvidence: refreshCompletedLedgerEvidence,
                force: force
            )
            await MainActor.run {
                guard !Task.isCancelled,
                      focusWork.spoilerEligibilityGeneration == generation,
                      contentIdentity == identity else { return }
                applySpoilerOutput(output)
            }
        }
    }

    private func refreshContinueWatching(forceImmediate: Bool = false) {
        guard collectionHome == nil else { return }
        let now = Date()
        let elapsed = now.timeIntervalSince(lastContinueWatchingRefreshedAt)
        let cooldown: TimeInterval = 0.15

        if forceImmediate || elapsed >= cooldown {
            pendingContinueWatchingDebounceTask?.cancel()
            pendingContinueWatchingDebounceTask = nil
            lastContinueWatchingRefreshedAt = now
            performRefreshContinueWatching()
        } else {
            // Already refreshed within the cooldown window: coalesce rapid bursts into a trailing refresh.
            guard pendingContinueWatchingDebounceTask == nil else { return }
            let remaining = max(0.01, cooldown - elapsed)
            pendingContinueWatchingDebounceTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                guard !Task.isCancelled else { return }
                pendingContinueWatchingDebounceTask = nil
                lastContinueWatchingRefreshedAt = Date()
                performRefreshContinueWatching()
            }
        }
    }

    private func performRefreshContinueWatching() {
        guard collectionHome == nil else { return }
        TVHomeDebugTrace.measure("home.refreshContinueWatching") {
            guard !usesRemoteProgress else {
                focusWork.localContinueWatchingGeneration &+= 1
                focusWork.localContinueWatchingTask?.cancel()
                focusWork.localContinueWatchingTask = nil
                print("[ContinueWatching][Home] refreshContinueWatching: usesRemoteProgress=true (\(selectedProgressSource.rawValue))")
                if let displayed = displayedProgressSource, displayed != selectedProgressSource {
                    let cached = loadSavedRemoteContinueWatching()
                    if !cached.isEmpty {
                        setContinueWatching(cached)
                    } else {
                        setContinueWatching([])
                    }
                    displayedProgressSource = selectedProgressSource
                    didRemoteContinueWatchingAnswer = false
                } else if displayedProgressSource == nil {
                    displayedProgressSource = selectedProgressSource
                }
                showSavedRemoteContinueWatchingIfEmpty()
                #if DEBUG
                logRowWindow("remote progress source (\(selectedProgressSource.rawValue))")
                #endif
                return
            }

            let identity = contentIdentity
            let pagedCount = ContinueWatchingBuilder.pagedItems.count
            let memoryOnlyPagedItems = ContinueWatchingBuilder.memoryOnlyPagedItems
            let plexMergeInput = PlexContinueWatchingMerge.captureMergeInput()
            let hideUnreleased = self.hideUnreleased
            let showUnairedNextUp = self.showUnairedNextUp
            let continueWatchingSort = self.continueWatchingSort
            let appliedSort = self.appliedContinueWatchingSort
            let previousRawItems = self.rawContinueWatchingItems
            let originProfileID = identity.profileId
            let isOriginEnabled = collectionHome == nil && ProfileSettings.activeProfileID == originProfileID
            let revealSpoilers = self.revealNextEpisodeSpoilers
            let hasCachedLedger = self.hasCachedCompletedLedgerEvidence
            let existingLedger = self.completedLedgerEpisodeKeysByContentID

            focusWork.localContinueWatchingGeneration &+= 1
            let generation = focusWork.localContinueWatchingGeneration
            focusWork.localContinueWatchingTask?.cancel()
            focusWork.localContinueWatchingTask = Task.detached(priority: .userInitiated) {
                let storedItems = ContinueWatchingStore.items()
                guard !Task.isCancelled else { return }
                let mergedItems = ContinueWatchingBuilder.mergeMemoryOnlyItems(
                    memoryOnlyPagedItems,
                    with: storedItems
                )
                var byId: [String: ContinueWatchingItem] = [:]
                byId.reserveCapacity(mergedItems.count)
                for item in mergedItems {
                    byId[item.meta.id] = item
                }
                let keyedItems: [(item: ContinueWatchingItem, date: Date)] = byId.values.map {
                    (item: $0, date: $0.recencySortDate)
                }
                let orderedItems = keyedItems.sorted { lhs, rhs in
                    if lhs.date == rhs.date { return lhs.item.meta.id < rhs.item.meta.id }
                    return lhs.date > rhs.date
                }
                let visibleItems = orderedItems.map(\.item).filter { item in
                    Self.isContinueWatchingItemVisible(
                        item,
                        hideUnreleased: hideUnreleased,
                        showUnairedNextUp: showUnairedNextUp
                    )
                }
                guard !Task.isCancelled else { return }
                print(
                    "[ContinueWatching][Home] refreshContinueWatching: paged=\(pagedCount), "
                        + "stored=\(storedItems.count), merged=\(byId.count), visible=\(visibleItems.count)"
                )
                let prepared = Self.prepareContinueWatchingPayload(
                    sourceItems: visibleItems,
                    plexMergeInput: plexMergeInput,
                    hideUnreleased: hideUnreleased,
                    showUnairedNextUp: showUnairedNextUp,
                    continueWatchingSort: continueWatchingSort,
                    appliedContinueWatchingSort: appliedSort,
                    previousRawItems: previousRawItems,
                    originProfileID: originProfileID,
                    isOriginEnabled: isOriginEnabled,
                    revealNextEpisodeSpoilers: revealSpoilers,
                    hasCachedCompletedLedgerEvidence: hasCachedLedger,
                    completedLedgerEpisodeKeysByContentID: existingLedger
                )
                await MainActor.run {
                    guard !Task.isCancelled,
                          focusWork.localContinueWatchingGeneration == generation,
                          contentIdentity == identity,
                          collectionHome == nil,
                          !usesRemoteProgress else { return }
                    applyPreparedContinueWatching(prepared)
                    displayedProgressSource = .nuvioSync
                    #if DEBUG
                    logRowWindow("after CW refresh (\(continueWatching.count) item(s), \(upcomingItems.count) upcoming)")
                    #endif
                }
            }
        }
    }

    #if DEBUG
    /// Reports which rows are focusable versus placeholders, and what the row
    /// window is centred on. Vertical navigation dying on Home means the centre
    /// disagrees with where focus actually is, and that is invisible otherwise.
    private func logRowWindow(_ reason: String) {
        let sections = visibleSections.filter(\.hasContent)
    }
    #endif

    /// Pages in more of the account's history as focus nears the end of the
    /// Continue Watching row, the same way a catalog row loads its next page.
    /// Everything is already in the local ledger, so this only costs metadata
    /// lookups for titles this device has not rendered before.
    private func loadMoreContinueWatchingIfNeeded(currentItem: NuvioMeta) {
        let continueIndex = continueWatchingIndexByMetaId[currentItem.id]
        TVHomeDebugTrace.log(
            "cw.approach id=\(currentItem.id) index=\(continueIndex.map(String.init) ?? "nil") "
                + "count=\(continueWatching.count) canMore=\(ContinueWatchingBuilder.canLoadMore) "
                + "loading=\(isLoadingMoreContinueWatching)"
        )
        guard !usesRemoteProgress,
              ContinueWatchingBuilder.canLoadMore,
              !isLoadingMoreContinueWatching,
              pendingInitialFocusCardKey == nil,
              !suppressReturnFocusAnimations,
              let index = continueIndex,
              (index > 0 || continueWatching.count > TVHomeRowPrefetchThreshold),
              index >= max(continueWatching.count - TVHomeRowPrefetchThreshold, 0) else {
            return
        }
        isLoadingMoreContinueWatching = true
        TVHomeDebugTrace.log("cw.approach loadNextPage start count=\(continueWatching.count)")
        Task { @MainActor in
            defer { isLoadingMoreContinueWatching = false }
            _ = await ContinueWatchingBuilder.loadNextPage()
            guard !usesRemoteProgress else { return }
            refreshContinueWatching()
            TVHomeDebugTrace.log("cw.approach loadNextPage end count=\(continueWatching.count)")
        }
    }

    private func scheduleContinueWatchingRefresh() {
        guard collectionHome == nil else { return }
        continueWatchingRefreshTask?.cancel()
        continueWatchingRefreshTask = Task {
            await refreshContinueWatchingFromSelectedSource()
        }
    }

    /// Watched history is an account-level Trakt mirror, so it must refresh
    /// independently of the provider selected for Continue Watching. The
    /// service coalesces overlapping requests and the captured profile keeps a
    /// late response from refreshing another profile's UI.
    private func scheduleTraktWatchedHistorySync() {
        guard collectionHome == nil else { return }
        traktWatchedHistorySyncTask?.cancel()
        guard isActive,
              let profileID = WatchedStore.activeProfileId,
              !profileID.isEmpty,
              ProfileSettings.isActiveStore(ProfileSettings.current),
              TraktAuthStore.isAuthenticated(in: ProfileSettings.current) else {
            traktWatchedHistorySyncTask = nil
            return
        }

        let store = ProfileSettings.store(for: profileID)
        traktWatchedHistorySyncTask = Task.detached(priority: .utility) {
            _ = await TraktHistoryService.syncWatchedHistory(store: store)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard WatchedStore.activeProfileId == profileID else { return }
                refreshWatchedTitles()
            }
        }
    }

    @MainActor
    private func refreshContinueWatchingFromSelectedSource() async {
        guard collectionHome == nil else { return }
        continueWatchingRefreshGeneration &+= 1
        let generation = continueWatchingRefreshGeneration
        let profileID = ContinueWatchingStore.activeProfileId
        let source = selectedProgressSource
        let isSimklRefresh = source == .simkl

        if isSimklRefresh {
            beginSimklHomeLoadingDiagnostic(generation: generation)
        } else {
            finishSimklHomeLoadingDiagnostic()
        }
        defer {
            if isSimklRefresh, generation == continueWatchingRefreshGeneration {
                finishSimklHomeLoadingDiagnostic()
            }
        }

        if usesRemoteProgress {
            if let displayed = displayedProgressSource, displayed != source {
                TVHomeDebugTrace.measure("home.topShelf.write") {
                    ContinueWatchingStore.writeTopShelfFeed(from: [])
                }
            }
            refreshContinueWatching()
        }
        guard usesRemoteProgress else {
            TVHomeDebugTrace.measure("home.topShelf.write") {
                ContinueWatchingStore.writeTopShelfFeed()
            }
            // The ledger this just read is only as fresh as the last account
            // pull. Ask for a new one; it lands via the store's change
            // notification, which already refreshes the row.
            let now = Date()
            if let last = lastAccountRefreshRequestedAt, now.timeIntervalSince(last) < 30 {
                return
            }
            lastAccountRefreshRequestedAt = now
            print("[ContinueWatching][Home] refreshContinueWatchingFromSelectedSource: triggering account refresh for local ledger")
            TVHomeDebugTrace.measure("home.account.refresh.dispatch") {
                onRequestAccountRefresh(false)
            }
            return
        }

        print("[ContinueWatching][Home] refreshContinueWatchingFromSelectedSource: fetching from remote provider \(source.rawValue)")
        let items = await TraktProgressService.fetchContinueWatching(
            repository: repository,
            source: source,
            displayPredicate: shouldDisplayContinueWatchingItem,
            displaySort: { items in
                TraktProgressService.sortContinueWatchingForDisplaySelection(
                    items,
                    preference: continueWatchingSort
                )
            }
        )
        guard !Task.isCancelled else {
            return
        }
        guard generation == continueWatchingRefreshGeneration else {
            return
        }
        guard profileID == ContinueWatchingStore.activeProfileId else {
            return
        }
        guard source == selectedProgressSource else {
            return
        }
        guard usesRemoteProgress else {
            didRemoteContinueWatchingAnswer = true
            return
        }
        guard let items else {
            print("[ContinueWatching][Home] refreshContinueWatchingFromSelectedSource: remote returned nil")
            if !usesRemoteProgress {
                didRemoteContinueWatchingAnswer = true
            }
            return
        }
        // The row shows one card per title, but a remote provider can return a
        // paused playback per episode — two rows for one series otherwise, and
        // a duplicate-key trap downstream. The provider already sorts newest
        // first, so keeping the first occurrence keeps both the order and the
        // episode the user would resume. The local path dedupes the same way.
        var seenMetaIds = Set<String>()
        let visibleItems = items.filter {
            shouldDisplayContinueWatchingItem($0)
                && seenMetaIds.insert($0.meta.id).inserted
        }
        print("[ContinueWatching][Home] refreshContinueWatchingFromSelectedSource: remote returned \(items.count) items -> visible \(visibleItems.count)")
        let focusWasOnPlaceholder = !didRemoteContinueWatchingAnswer
            && continueWatching.isEmpty
            && focusedSectionId == TVHomeSection.continueWatchingId
        didRemoteContinueWatchingAnswer = true
        setContinueWatching(visibleItems)
        if focusWasOnPlaceholder {
            moveFocusFromPlaceholderToFirstContinueWatchingCard()
        }
        displayedProgressSource = source
        RemoteContinueWatchingRowCache.save(visibleItems, profileId: profileID, source: source.rawValue)
        TVHomeDebugTrace.measure("home.topShelf.write") {
            ContinueWatchingStore.writeTopShelfFeed(from: visibleItems)
        }

        // Continue Watching is visible now. Other providers own their own
        // watched snapshots; Trakt is refreshed independently above so its
        // history remains available even when another provider owns resume.
        switch source {
        case .nuvioSync, .trakt:
            break
        case .wetrakr:
            Task.detached(priority: .utility) {
                _ = await WeTrakrProgressService.syncWatchedHistory()
            }
        case .simkl:
            Task.detached(priority: .utility) {
                _ = await SimklHistoryService.syncWatchedHistory()
            }
        case .mdblist:
            Task.detached(priority: .utility) {
                let before = Self.mdbListWatchedSeriesSignature(profileId: profileID)
                let synced = await MdbListProgressService.syncWatchedHistory()
                guard synced else { return }
                let after = Self.mdbListWatchedSeriesSignature(profileId: profileID)
                guard before != after else { return }
                await MainActor.run {
                    guard collectionHome == nil,
                          profileID == ContinueWatchingStore.activeProfileId,
                          selectedProgressSource == .mdblist else { return }
                    scheduleContinueWatchingRefresh()
                }
            }
        }
    }

    nonisolated private static func mdbListWatchedSeriesSignature(profileId: String?) -> Set<String> {
        let items = WatchedStore.items(profileId: profileId).filter {
            $0.meta.isSeries && $0.isVisible(under: .mdblist)
        }
        return Set(items.map {
            "\($0.meta.id.lowercased())|\($0.season ?? -1)|\($0.episode ?? -1)"
        })
    }

    private var selectedProgressSource: TraktWatchProgressSource {
        TraktSettingsStore.watchProgressSource
    }

    /// Until the provider answers, shows the row it returned last time, so
    /// Continue Watching is there when Home opens and can take focus.
    private func showSavedRemoteContinueWatchingIfEmpty() {
        guard rawContinueWatchingItems.isEmpty else { return }
        let saved = loadSavedRemoteContinueWatching()
        guard !saved.isEmpty else { return }
        print("[ContinueWatching][Home] showing saved \(selectedProgressSource.rawValue) row (\(saved.count)) until the fetch returns")
        setContinueWatching(saved)
    }

    private func loadSavedRemoteContinueWatching() -> [ContinueWatchingItem] {
        let source = selectedProgressSource
        let cutoff = source.usesContinueWatchingWindow
            ? TraktSettingsStore.continueWatchingCutoff(in: ProfileSettings.current)
            : nil
        return RemoteContinueWatchingRowCache.load(
            profileId: ContinueWatchingStore.activeProfileId,
            source: source.rawValue
        ).filter { item in
            shouldDisplayContinueWatchingItem(item) && (cutoff.map { item.lastWatchedAt >= $0 } ?? true)
        }
    }

    /// The loading cards had focus when the row arrived: the first title takes it,
    /// so focus stays in the row instead of going wherever the focus engine picks.
    private func moveFocusFromPlaceholderToFirstContinueWatchingCard() {
        DispatchQueue.main.async {
            guard focusedSectionId == TVHomeSection.continueWatchingId,
                  let first = continueWatchingMetas.first else { return }
            let cardKey = TVHomeCardIdentity.key(rowID: TVHomeSection.continueWatchingId, item: first)
            store.lastFocusedCardID = cardKey
            setFocusedCardID(cardKey)
        }
    }

    private var usesRemoteProgress: Bool {
        RemoteTrackingState.isProgressSourceAuthenticated
    }

    private func beginSimklHomeLoadingDiagnostic(generation: Int) {
        simklLoadingTimeoutTask?.cancel()
        simklLoadingStartedAt = Date()
        simklLoadingDebugInfo = nil
        simklLoadingTimeoutTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 60 * 1_000_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled,
                  generation == continueWatchingRefreshGeneration,
                  selectedProgressSource == .simkl else { return }
            simklLoadingDebugInfo = makeSimklHomeLoadingDebugInfo()
        }
    }

    private func finishSimklHomeLoadingDiagnostic() {
        simklLoadingTimeoutTask?.cancel()
        simklLoadingTimeoutTask = nil
        simklLoadingStartedAt = nil
        simklLoadingDebugInfo = nil
    }

    private func makeSimklHomeLoadingDebugInfo() -> String {
        let profileStore = ProfileSettings.store(for: contentIdentity.profileId)
        let scope = contentIdentity.profileId.trimmingCharacters(in: .whitespacesAndNewlines)
        let authenticated = SimklRuntimeSession.authenticatedState(
            store: profileStore,
            profileScope: scope.isEmpty ? "default" : scope
        ) != nil
        let elapsed = simklLoadingStartedAt.map { Int(Date().timeIntervalSince($0)) } ?? 60

        return [
            "SIMKL DEBUG REPORT",
            "reason=Home Continue Watching did not finish after \(elapsed) seconds",
            "stage=Home Simkl progress refresh",
            "source=\(selectedProgressSource.rawValue)",
            "client_id_configured=\(SimklConfig.isConfigured(in: profileStore))",
            "authenticated=\(authenticated)",
            "home_catalog_loading=\(isLoading)",
            "home_sections=\(store.sections.count)",
            "profile_id=\(contentIdentity.profileId)",
            "app_version=\(SimklConfig.appVersion)",
            "os=\(ProcessInfo.processInfo.operatingSystemVersionString)",
            "next=possible Simkl/network timeout, expired credentials, or Home waiting on a provider response"
        ].joined(separator: "\n")
    }

    private func refreshWatchedTitles() {
        let identity = contentIdentity
        focusWork.watchedTitlesGeneration &+= 1
        let generation = focusWork.watchedTitlesGeneration
        focusWork.watchedTitlesTask?.cancel()
        focusWork.watchedTitlesTask = Task.detached(priority: .userInitiated) {
            let keys = WatchedStore.visibleWholeTitleIdentityKeys()
            await MainActor.run {
                guard !Task.isCancelled,
                      focusWork.watchedTitlesGeneration == generation,
                      contentIdentity == identity else { return }
                if watchedTitleKeys != keys {
                    watchedTitleKeys = keys
                }
            }
        }
    }

    @MainActor
    private func loadLocalTitlesSection() async {
        focusWork.localTitlesGeneration &+= 1
        let generation = focusWork.localTitlesGeneration
        focusWork.localTitlesTask?.cancel()
        focusWork.localTitlesTask = nil

        guard collectionHome == nil else { return }
        guard contentIdentity.profileId != "none" && !contentIdentity.profileId.isEmpty else {
            localTitlesSection = nil
            return
        }
        guard smbLocalRowEnabled else {
            localTitlesSection = nil
            return
        }
        let indexed = SMBLibraryIndex.shared.titles()
        guard !indexed.isEmpty else {
            localTitlesSection = nil
            return
        }
        let identity = contentIdentity
        let repository = self.repository
        let sectionTitle = L10n.string("home_local_titles", fallback: "Local titles")
        let task = Task.detached(priority: .userInitiated) { () -> TVHomeSection? in
            var metasByContentId: [String: NuvioMeta] = [:]
            await withTaskGroup(of: (String, NuvioMeta?).self) { group in
                var iterator = indexed.makeIterator()
                func startNext() {
                    guard !Task.isCancelled, let title = iterator.next() else { return }
                    group.addTask {
                        (title.contentId, try? await repository.getMetadata(id: title.contentId, type: title.type))
                    }
                }
                for _ in 0..<6 { startNext() }
                while let (contentId, meta) = await group.next() {
                    if let meta { metasByContentId[contentId] = meta }
                    startNext()
                }
            }
            guard !Task.isCancelled else { return nil }
            let metas = indexed.compactMap { metasByContentId[$0.contentId] }
            guard !metas.isEmpty else { return nil }
            return TVHomeSection(
                id: TVHomeSection.localTitlesId,
                title: sectionTitle,
                items: metas
            )
        }
        focusWork.localTitlesTask = task
        let section = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled,
              focusWork.localTitlesGeneration == generation,
              contentIdentity == identity,
              collectionHome == nil,
              smbLocalRowEnabled else { return }
        localTitlesSection = section
    }

    @MainActor
    private func loadJellyfinSection() async {
        focusWork.jellyfinSectionsGeneration &+= 1
        let generation = focusWork.jellyfinSectionsGeneration
        focusWork.jellyfinSectionsTask?.cancel()
        focusWork.jellyfinSectionsTask = nil

        guard collectionHome == nil else { return }
        guard contentIdentity.profileId != "none" && !contentIdentity.profileId.isEmpty else {
            focusWork.cachedVisibleSections = nil
            jellyfinSections = []
            return
        }
        guard jellyfinLocalRowEnabled else {
            focusWork.cachedVisibleSections = nil
            jellyfinSections = []
            return
        }

        let indexedTitles = JellyfinLibraryIndex.shared.titles(includeBoxSets: true)
        guard !indexedTitles.isEmpty else {
            focusWork.cachedVisibleSections = nil
            jellyfinSections = []
            return
        }

        let identity = contentIdentity
        let serverOrder = Dictionary(uniqueKeysWithValues: JellyfinServerStore.shared.servers.enumerated().map {
            ($0.element.id, $0.offset)
        })
        let serverAccessByID = JellyfinLibraryIndex.shared.serverAccessSnapshot(
            for: Set(indexedTitles.map(\.serverID))
        )
        let fallbackSectionTitle = L10n.string("home_jellyfin_titles", fallback: "Jellyfin")
        let episodeTitleTemplate = L10n.resolvedFormatTemplate("jellyfin_episode_fallback_title", fallback: "Episode %d")
        let locale = AppLocaleManager.shared.locale

        let task = Task.detached(priority: .userInitiated) {
            Self.buildJellyfinSections(
                indexedTitles: indexedTitles,
                serverOrder: serverOrder,
                serverAccessByID: serverAccessByID,
                fallbackSectionTitle: fallbackSectionTitle,
                episodeTitleTemplate: episodeTitleTemplate,
                locale: locale
            )
        }
        focusWork.jellyfinSectionsTask = task
        let sections = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled,
              focusWork.jellyfinSectionsGeneration == generation,
              contentIdentity == identity,
              collectionHome == nil,
              jellyfinLocalRowEnabled else { return }
        focusWork.cachedVisibleSections = nil
        jellyfinSections = sections
    }

    nonisolated private static func buildJellyfinSections(
        indexedTitles: [JellyfinIndexedTitle],
        serverOrder: [String: Int],
        serverAccessByID: [String: JellyfinServerAccess],
        fallbackSectionTitle: String,
        episodeTitleTemplate: String,
        locale: Locale
    ) -> [TVHomeSection] {
        let playableTitles = indexedTitles.filter { $0.type != "boxset" }
        let firstTitleByID = jellyfinFirstTitleByID(playableTitles)
        let legacyTitles = playableTitles.filter { $0.libraryID == nil || $0.libraryName == nil }
        var sections: [TVHomeSection] = []
        let legacyMetas = jellyfinMetas(
            legacyTitles,
            firstTitleByID: firstTitleByID,
            serverAccessByID: serverAccessByID,
            episodeTitleTemplate: episodeTitleTemplate,
            locale: locale
        )
        if !legacyMetas.isEmpty {
            sections.append(TVHomeSection(
                id: TVHomeSection.jellyfinId,
                title: fallbackSectionTitle,
                items: legacyMetas
            ))
        }

        let libraryTitles = indexedTitles.filter { $0.libraryID != nil && $0.libraryName != nil }
        let groupedTitles = Dictionary(grouping: libraryTitles) {
            JellyfinHomeLibraryKey(serverID: $0.serverID, libraryID: $0.libraryID!)
        }
        let orderedKeys = groupedTitles.keys.sorted { lhs, rhs in
            let lhsServerOrder = serverOrder[lhs.serverID] ?? Int.max
            let rhsServerOrder = serverOrder[rhs.serverID] ?? Int.max
            if lhsServerOrder != rhsServerOrder { return lhsServerOrder < rhsServerOrder }
            if lhs.serverID != rhs.serverID { return lhs.serverID < rhs.serverID }
            let lhsName = groupedTitles[lhs]?.first?.libraryName ?? lhs.libraryID
            let rhsName = groupedTitles[rhs]?.first?.libraryName ?? rhs.libraryID
            if lhsName != rhsName { return lhsName < rhsName }
            return lhs.libraryID < rhs.libraryID
        }
        for key in orderedKeys {
            guard !Task.isCancelled else { return [] }
            guard let titles = groupedTitles[key],
                  let libraryName = titles.first?.libraryName else { continue }
            let playableTitles = titles.filter { $0.type != "boxset" }
            let boxSetTitles = titles.filter { $0.type == "boxset" }
            let metas = jellyfinMetas(
                playableTitles,
                firstTitleByID: firstTitleByID,
                serverAccessByID: serverAccessByID,
                episodeTitleTemplate: episodeTitleTemplate,
                locale: locale
            )
            let sectionID = TVHomeSection.jellyfinLibraryId(serverID: key.serverID, libraryID: key.libraryID)
            let folders = jellyfinFolders(
                boxSetTitles,
                collectionID: sectionID,
                serverAccessByID: serverAccessByID
            )
            guard !metas.isEmpty || !folders.isEmpty else { continue }
            if !metas.isEmpty && !folders.isEmpty {
                sections.append(TVHomeSection(id: sectionID, title: libraryName, items: metas))
                sections.append(TVHomeSection(
                    id: "\(sectionID)_boxsets",
                    title: libraryName,
                    items: [],
                    posterShape: folders.first?.tileShape.rawValue,
                    collectionFolders: folders
                ))
            } else {
                sections.append(TVHomeSection(
                    id: sectionID,
                    title: libraryName,
                    items: metas,
                    posterShape: metas.isEmpty ? folders.first?.tileShape.rawValue : nil,
                    collectionFolders: folders
                ))
            }
        }
        return sections
    }

    nonisolated private static func jellyfinMetas(
        _ titles: [JellyfinIndexedTitle],
        firstTitleByID: [String: JellyfinIndexedTitle],
        serverAccessByID: [String: JellyfinServerAccess],
        episodeTitleTemplate: String,
        locale: Locale
    ) -> [NuvioMeta] {
        titles.sorted {
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.contentId < $1.contentId
        }.compactMap {
            guard let matchingTitle = firstTitleByID[$0.contentId] else { return nil }
            return JellyfinLibraryIndex.meta(
                for: matchingTitle,
                requestedContentId: $0.contentId,
                serverAccessByID: serverAccessByID,
                artworkTitle: $0,
                episodeTitleTemplate: episodeTitleTemplate,
                locale: locale
            )
        }
    }

    nonisolated private static func jellyfinFolders(
        _ titles: [JellyfinIndexedTitle],
        collectionID: String,
        serverAccessByID: [String: JellyfinServerAccess]
    ) -> [TVCollectionFolderItem] {
        titles.sorted {
            if $0.collectionOrder != $1.collectionOrder {
                return ($0.collectionOrder ?? Int.max) < ($1.collectionOrder ?? Int.max)
            }
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.contentId < $1.contentId
        }.compactMap { title in
            guard let meta = JellyfinLibraryIndex.meta(
                for: title,
                requestedContentId: title.contentId,
                serverAccessByID: serverAccessByID,
                artworkTitle: title
            ) else { return nil }
            let shape = CollectionTileShape.fromAspectRatio(title.primaryImageAspectRatio)
            let folder = NuvioCollectionFolder(
                id: title.itemId,
                title: title.name,
                coverImageUrl: meta.posterUrl,
                heroBackdropUrl: meta.backgroundUrl,
                tileShape: shape
            )
            let source = NuvioCollectionSource(
                provider: "jellyfin",
                jellyfinServerID: title.serverID,
                jellyfinItemID: title.itemId
            )
            return TVCollectionFolderItem(
                collectionId: collectionID,
                folder: folder,
                sources: [source]
            )
        }
    }

    /// Preserves `titles().first(where:)` resolution for duplicate synthetic
    /// IDs and raw Jellyfin item IDs while allowing Home to reuse one index.
    nonisolated static func jellyfinFirstTitleByID(_ titles: [JellyfinIndexedTitle]) -> [String: JellyfinIndexedTitle] {
        var firstTitleByID: [String: JellyfinIndexedTitle] = [:]
        for title in titles where title.type != "boxset" {
            if firstTitleByID[title.contentId] == nil {
                firstTitleByID[title.contentId] = title
            }
            if firstTitleByID[title.itemId] == nil {
                firstTitleByID[title.itemId] = title
            }
        }
        return firstTitleByID
    }
}

extension TVHomeView {
    /// One Home row per synced Plex library, in server then library order.
    @MainActor
    fileprivate func loadPlexSections() async {
        focusWork.plexSectionsGeneration &+= 1
        let generation = focusWork.plexSectionsGeneration
        focusWork.plexSectionsTask?.cancel()
        focusWork.plexSectionsTask = nil

        guard collectionHome == nil,
              contentIdentity.profileId != "none", !contentIdentity.profileId.isEmpty,
              plexLocalRowEnabled else {
            focusWork.cachedVisibleSections = nil
            plexSections = []
            return
        }
        let index = PlexLibraryIndex.shared
        let titles = index.titles()
        guard !titles.isEmpty else {
            focusWork.cachedVisibleSections = nil
            plexSections = []
            return
        }
        let identity = contentIdentity
        let serverOrder = Dictionary(uniqueKeysWithValues: PlexServerStore.shared.servers.enumerated().map {
            ($0.element.id, $0.offset)
        })
        let serverAccessByID = index.serverAccessSnapshot(for: Set(titles.map(\.serverID)))
        let episodeTitleTemplate = L10n.resolvedFormatTemplate("jellyfin_episode_fallback_title", fallback: "Episode %d")
        let locale = AppLocaleManager.shared.locale

        let task = Task.detached(priority: .userInitiated) {
            Self.buildPlexSections(
                titles: titles,
                serverOrder: serverOrder,
                serverAccessByID: serverAccessByID,
                episodeTitleTemplate: episodeTitleTemplate,
                locale: locale
            )
        }
        focusWork.plexSectionsTask = task
        let sections = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled,
              focusWork.plexSectionsGeneration == generation,
              contentIdentity == identity,
              collectionHome == nil,
              plexLocalRowEnabled else { return }
        focusWork.cachedVisibleSections = nil
        plexSections = sections
    }

    @MainActor
    fileprivate func loadIPTVLiveHomeSection() {
        let profileId = contentIdentity.profileId
        guard collectionHome == nil,
              nativeIPTVEnabled,
              showLiveTVHomeRow,
              profileId != "none", !profileId.isEmpty else {
            if iptvLiveHomeSection != nil {
                focusWork.cachedVisibleSections = nil
                iptvLiveHomeSection = nil
            }
            return
        }
        let nextSection = IPTVHomeLiveSnapshotStore.shared.homeSection(for: profileId)
        focusWork.cachedVisibleSections = nil
        iptvLiveHomeSection = nextSection
    }

    @MainActor
    fileprivate func loadIPTVVODSections(triggerSync: Bool) async {
        focusWork.iptvVODSectionsGeneration &+= 1
        let generation = focusWork.iptvVODSectionsGeneration
        focusWork.iptvVODSectionsTask?.cancel()
        focusWork.iptvVODSectionsTask = nil

        let profileId = contentIdentity.profileId
        guard collectionHome == nil,
              profileId != "none", !profileId.isEmpty else {
            focusWork.cachedVisibleSections = nil
            iptvVODSections = []
            return
        }
        let showsHomeRows = nativeIPTVEnabled && showLiveTVHomeRow
        if !showsHomeRows {
            if !iptvVODSections.isEmpty {
                focusWork.cachedVisibleSections = nil
                iptvVODSections = []
            }
            guard nativeIPTVEnabled && triggerSync else { return }
            let warmTask = Task.detached(priority: .utility) { () -> [TVHomeSection] in
                await IPTVVODLibraryIndex.shared.syncConfiguredSources(profileID: profileId, force: false)
                return []
            }
            focusWork.iptvVODSectionsTask = warmTask
            return
        }
        let identity = contentIdentity
        let immediate = IPTVVODLibraryIndex.shared.homeSections(for: profileId)
        if !immediate.isEmpty || !triggerSync {
            focusWork.cachedVisibleSections = nil
            iptvVODSections = immediate
        }
        guard triggerSync else { return }

        let task = Task.detached(priority: .utility) { () -> [TVHomeSection] in
            await IPTVVODLibraryIndex.shared.syncConfiguredSources(profileID: profileId, force: false)
            return IPTVVODLibraryIndex.shared.homeSections(for: profileId)
        }
        focusWork.iptvVODSectionsTask = task
        let sections = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled,
              focusWork.iptvVODSectionsGeneration == generation,
              contentIdentity == identity,
              collectionHome == nil else { return }
        focusWork.cachedVisibleSections = nil
        iptvVODSections = sections
    }

    nonisolated private static func buildPlexSections(
        titles: [PlexIndexedTitle],
        serverOrder: [String: Int],
        serverAccessByID: [String: PlexServerAccess],
        episodeTitleTemplate: String,
        locale: Locale
    ) -> [TVHomeSection] {
        let grouped = Dictionary(grouping: titles) { "\($0.serverID):\($0.libraryID)" }
        let orderedKeys = grouped.keys.sorted { lhs, rhs in
            let l = grouped[lhs]!.first!, r = grouped[rhs]!.first!
            let lo = serverOrder[l.serverID] ?? Int.max, ro = serverOrder[r.serverID] ?? Int.max
            if lo != ro { return lo < ro }
            return (l.libraryName, lhs) < (r.libraryName, rhs)
        }
        return orderedKeys.compactMap { key in
            guard !Task.isCancelled else { return nil }
            guard let titles = grouped[key], let first = titles.first else { return nil }
            let metas = titles
                .sorted { ($0.name, $0.contentId) < ($1.name, $1.contentId) }
                .compactMap {
                    PlexLibraryIndex.meta(
                        for: $0,
                        serverAccessByID: serverAccessByID,
                        episodeTitleTemplate: episodeTitleTemplate,
                        locale: locale
                    )
                }
            guard !metas.isEmpty else { return nil }
            return TVHomeSection(
                id: TVHomeSection.plexLibraryId(serverID: first.serverID, libraryID: first.libraryID),
                title: first.libraryName,
                items: metas
            )
        }
    }
}

private struct JellyfinHomeLibraryKey: Hashable {
    let serverID: String
    let libraryID: String
}

struct TVHomeSection: Identifiable, Sendable {
    static let continueWatchingId = "continue_watching"
    static let upcomingId = "upcoming"
    /// The Today row: the calendar's titles coming out today.
    static let calendarTodayId = "calendar_today"
    static let localTitlesId = "local_titles"
    static let jellyfinId = "jellyfin_titles"
    static let jellyfinLibraryIdPrefix = "jellyfin_library_"
    static func jellyfinLibraryId(serverID: String, libraryID: String) -> String {
        "\(jellyfinLibraryIdPrefix)\(serverID):\(libraryID)"
    }
    static let plexLibraryIdPrefix = "plex_library_"
    static func plexLibraryId(serverID: String, libraryID: String) -> String {
        "\(plexLibraryIdPrefix)\(serverID):\(libraryID)"
    }
    static let plexCollectionIdPrefix = "plex_collection_"
    static func plexCollectionId(serverID: String, ratingKey: String) -> String {
        "\(plexCollectionIdPrefix)\(serverID):\(ratingKey)"
    }
    static let iptvVODIdPrefix = "iptv_vod_"
    static let iptvLiveHomeId = "iptv_live_home"
    static func iptvVODMoviesId(sourceID: UUID) -> String {
        "\(iptvVODIdPrefix)movies_\(sourceID.uuidString.lowercased())"
    }
    static func iptvVODSeriesId(sourceID: UUID) -> String {
        "\(iptvVODIdPrefix)series_\(sourceID.uuidString.lowercased())"
    }
    /// Id prefix for rows built from account-synced collections.
    static let collectionIdPrefix = "collection_"

    let id: String
    let title: String
    private var _items: [NuvioMeta]
    var items: [NuvioMeta] {
        get { _items }
        set { _items = TVHomeCardIdentity.uniqueTitles(newValue) }
    }
    mutating func setPreFilteredUniqueItems(_ unique: [NuvioMeta]) {
        _items = unique
    }
    var contentType: String? = nil
    var catalogId: String? = nil
    var addonId: String? = nil
    /// Display name of the add-on this row came from, for the Settings list.
    var addonName: String? = nil
    var catalogGenre: String? = nil
    var manifestURL: String? = nil
    var manifestShowInHome: Bool? = nil
    var posterShape: String? = nil
    /// Items already returned by the first add-on response but not mounted yet.
    var pendingItems: [NuvioMeta] = []
    var nextSkip: Int? = nil
    var hasMore: Bool = false
    var isLoadingMore: Bool = false
    /// A row the last Home had, whose catalog request has not answered yet. It
    /// holds the row's place with spinner cards instead of letting the row pop
    /// in underneath the user later. Mirrors the Android app, which seeds the
    /// same skeleton from placeholder items (it shimmers where this spins).
    var isLoadingPlaceholder: Bool = false
    /// Pinned collections render above the standard catalog rows.
    var isPinnedCollection: Bool = false
    /// Folder cards for a collection row (emoji / cover tiles). When non-empty,
    /// Home renders `TVCollectionFolderRow` with the same paging rhythm as
    /// catalog rows; catalogs stay grouped inside folders.
    private var _collectionFolders: [TVCollectionFolderItem] = []
    var collectionFolders: [TVCollectionFolderItem] {
        get { _collectionFolders }
        set { _collectionFolders = TVHomeCardIdentity.uniqueFolders(newValue) }
    }

    var tileShape: CollectionTileShape {
        if let posterShape {
            return CollectionTileShape.fromStored(posterShape, fallback: .poster)
        }
        return items.first(where: { $0.tileShape != .poster })?.tileShape ?? .poster
    }

    init(
        id: String, title: String, items: [NuvioMeta],
        contentType: String? = nil, catalogId: String? = nil,
        addonId: String? = nil, addonName: String? = nil,
        catalogGenre: String? = nil, manifestURL: String? = nil,
        manifestShowInHome: Bool? = nil, posterShape: String? = nil,
        pendingItems: [NuvioMeta] = [], nextSkip: Int? = nil,
        hasMore: Bool = false, isLoadingMore: Bool = false,
        isLoadingPlaceholder: Bool = false, isPinnedCollection: Bool = false,
        collectionFolders: [TVCollectionFolderItem] = []
    ) {
        self.id = id
        self.title = title
        self._items = TVHomeCardIdentity.uniqueTitles(items)
        self.contentType = contentType
        self.catalogId = catalogId
        self.addonId = addonId
        self.addonName = addonName
        self.catalogGenre = catalogGenre
        self.manifestURL = manifestURL
        self.manifestShowInHome = manifestShowInHome
        self.posterShape = posterShape
        self.pendingItems = pendingItems
        self.nextSkip = nextSkip
        self.hasMore = hasMore
        self.isLoadingMore = isLoadingMore
        self.isLoadingPlaceholder = isLoadingPlaceholder
        self.isPinnedCollection = isPinnedCollection
        self._collectionFolders = TVHomeCardIdentity.uniqueFolders(collectionFolders)
    }

    var isCollectionRow: Bool { id.hasPrefix(Self.collectionIdPrefix) }
    var isPlexCollectionRow: Bool { id.hasPrefix(Self.plexCollectionIdPrefix) }
    /// Skeletons count as content so every consumer — row rendering, the
    /// materialization window, paging offsets — sees one list with one set of
    /// indices. The few places that need a *real* row (hero, initial focus)
    /// filter on `isLoadingPlaceholder` instead.
    var hasContent: Bool { !items.isEmpty || !collectionFolders.isEmpty || isLoadingPlaceholder }

    /// The key this row is hidden/shown by, in the account's format. Collections
    /// use `collection_<id>`; catalogs use `<addonId>_<type>_<catalogId>`, with
    /// the built-in rows attributed to Cinemeta since they have no manifest of
    /// their own. Nil for rows that are not a catalog at all (Continue
    /// Watching), which therefore cannot be toggled.
    var catalogSettingsKey: String? {
        if isCollectionRow || isPlexCollectionRow { return id }
        guard let contentType, let catalogId else { return nil }
        return TVHomeCatalogOrder.catalogSettingsKey(
            addonId: addonId ?? CinemetaCatalogRepository.cinemetaAddonId,
            contentType: contentType,
            catalogId: catalogId
        )
    }
}

extension TVHomeSection {
    /// A row of the catalog store that an add-on's catalog fills. The store's other rows are
    /// the user's collections and Plex collections.
    var isAddonCatalogRow: Bool {
        collectionFolders.isEmpty
            && !id.hasPrefix(Self.collectionIdPrefix)
            && !id.hasPrefix(Self.plexCollectionIdPrefix)
    }

    /// Home's rows: its own and the media server rows first, then the catalog store's.
    /// With `showsAddonCatalogs` off, the store's add-on catalog rows are left out.
    static func homeRows(pinned: [TVHomeSection], store: [TVHomeSection], showsAddonCatalogs: Bool) -> [TVHomeSection] {
        pinned + (showsAddonCatalogs ? store : store.filter { !$0.isAddonCatalogRow })
    }

    /// The title Home's hero shows before a card is focused. The catalog store's hero comes
    /// from an add-on catalog, so with `showsAddonCatalogs` off the hero is the first title
    /// of the rows that are left, and there is none when those rows are empty.
    static func homeHero(storeHero: NuvioMeta?, rows: [TVHomeSection], showsAddonCatalogs: Bool) -> NuvioMeta? {
        guard !showsAddonCatalogs else { return storeHero ?? rows.first?.items.first }
        return rows.lazy.compactMap(\.items.first).first
    }
}

/// User-controlled ordering of Home rows (Settings → Layout → Home Catalogs).
/// The saved order lives in the active profile's settings; Home records a
/// titles snapshot on every load so the Settings list can render row names
/// without refetching catalogs.
enum TVHomeCatalogOrder {
    static let changedNotification = Notification.Name("nuvio.tv.homeCatalogOrder.changed")
    static let snapshotChangedNotification = Notification.Name("nuvio.tv.homeCatalogSnapshot.changed")
    static let forceRefreshNotification = Notification.Name("nuvio.tv.homeCatalog.forceRefresh")
    private static let snapshotDirectoryName = "catalogSnapshots"
    private static let snapshotWriter = TVHomeCatalogSnapshotWriter()
    private static let snapshotPersistenceQueue = DispatchQueue(label: "nuvio.tv.catalogSnapshot.persistence", qos: .utility)
    private static let snapshotCacheLock = NSLock()
    private static var snapshotCacheData: [String: Data] = [:]
    private static var snapshotCacheRows: [String: [SnapshotRow]] = [:]

    static func waitForSnapshotPersistenceForTesting() {
        snapshotPersistenceQueue.sync {}
    }

    static func invalidateSnapshotCache(for storageKey: String? = nil) {
        snapshotCacheLock.lock()
        defer { snapshotCacheLock.unlock() }
        if let storageKey {
            snapshotCacheData.removeValue(forKey: storageKey)
            snapshotCacheRows.removeValue(forKey: storageKey)
        } else {
            snapshotCacheData.removeAll()
            snapshotCacheRows.removeAll()
        }
    }

    private static func snapshotStorageKey(for settings: UserDefaults) -> String {
        let profileID = settings.string(forKey: "nuvio.tv.profile.settings.profileID") ?? (ProfileSettings.activeProfileID ?? "default")
        return "homeCatalogTitles_\(profileID)"
    }

    static func cleanCatalogTitle(_ name: String, addonName: String?) -> String {
        var title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let addonName = addonName?.trimmingCharacters(in: .whitespacesAndNewlines), !addonName.isEmpty else {
            return title
        }

        let candidates = [
            addonName,
            addonName.replacingOccurrences(of: "Addon", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespaces),
            addonName.replacingOccurrences(of: "Metadata", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespaces),
            addonName.replacingOccurrences(of: "Streams", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespaces)
        ].filter { !$0.isEmpty }

        for candidate in candidates {
            let bracketedPrefixes = [
                "[\(candidate)]",
                "(\(candidate))",
                "【\(candidate)】"
            ]
            for prefix in bracketedPrefixes {
                if let range = title.range(of: prefix, options: [.caseInsensitive, .anchored]) {
                    title = String(title[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if title.hasPrefix("-") || title.hasPrefix(":") || title.hasPrefix("|") || title.hasPrefix("•") {
                        title = String(title.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    return title
                }
            }

            let separators = [" - ", ": ", " | ", " • ", " – ", " — ", "- "]
            for sep in separators {
                let prefix = candidate + sep
                if let range = title.range(of: prefix, options: [.caseInsensitive, .anchored]) {
                    title = String(title[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    return title
                }
            }

            if let range = title.range(of: candidate, options: [.caseInsensitive, .anchored]) {
                let remainder = String(title[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if remainder.hasPrefix("-") || remainder.hasPrefix(":") || remainder.hasPrefix("|") || remainder.hasPrefix("•") {
                    title = String(remainder.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                    return title
                }
            }
        }

        return title
    }

    static func catalogDisplayTitle(
        _ name: String,
        contentType: String,
        showType: Bool,
        addonName: String? = nil,
        customTitle: String? = nil
    ) -> String {
        if let customTitle = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !customTitle.isEmpty {
            return customTitle
        }
        let cleaned = cleanCatalogTitle(name, addonName: addonName)
        guard showType else { return cleaned }
        let normalized = contentType.lowercased().replacingOccurrences(of: "_", with: "-")
        let suffix: String
        switch normalized {
        case "movie": suffix = "Movies"
        case "series", "show", "tvshow", "tv-show", "tv": suffix = "Series"
        case "anime": suffix = "Anime"
        case "channel", "live", "livetv", "live-tv", "iptv", "radio": suffix = "Channels"
        default: suffix = contentType.prefix(1).uppercased() + contentType.dropFirst()
        }
        let lower = cleaned.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.hasSuffix(suffix.lowercased()),
              !(suffix == "Series" && (lower.hasSuffix("tv shows") || lower.hasSuffix("tv show") || lower.hasSuffix("shows") || lower.hasSuffix("series"))) else { return cleaned }
        return "\(cleaned) - \(suffix)"
    }

    static func customCatalogTitles() -> [String: String] {
        HomeCatalogPayloadStore.customCatalogTitles()
    }

    static func customTitle(forCatalogKey key: String) -> String? {
        guard let title = customCatalogTitles()[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }

    static func setCustomCatalogTitles(_ titles: [String: String]) {
        guard let data = try? JSONEncoder().encode(titles) else { return }
        _ = HomeCatalogPayloadStore.write(data, forKey: SettingsKey.homeCatalogCustomTitles)
    }

    static func savedOrder() -> [String] {
        guard let data = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogOrder),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return normalizedOrder(keys)
    }

    static func save(_ keys: [String]) {
        let keys = normalizedOrder(keys)
        guard let data = try? JSONEncoder().encode(keys) else { return }
        guard HomeCatalogPayloadStore.write(data, forKey: SettingsKey.homeCatalogOrder) else { return }
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    static func clearOrder() {
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogOrder)
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogSyncedOrder)
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogExplicitEnabled)
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogCustomTitles)
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogDeleted)
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogAddonManifestOrder)
        ProfileSettings.current.removeObject(forKey: SettingsKey.homeCatalogTitles)
        if ProfileSettings.current.object(forKey: SettingsKey.homeCatalogDisabledAddonIDs) != nil {
            ProfileSettings.current.removeObject(forKey: SettingsKey.homeCatalogDisabledAddonIDs)
        }
        if ProfileSettings.current.object(forKey: SettingsKey.homeCatalogDisabledAddonNames) != nil {
            ProfileSettings.current.removeObject(forKey: SettingsKey.homeCatalogDisabledAddonNames)
        }
        let storageKey = snapshotStorageKey(for: ProfileSettings.current)
        LargePayloadStore.remove(key: storageKey, directory: snapshotDirectoryName)
        invalidateSnapshotCache(for: storageKey)
        NotificationCenter.default.post(name: changedNotification, object: nil)
        NotificationCenter.default.post(name: snapshotChangedNotification, object: nil)
    }

    static func isFollowAddonOrderEnabled(in settings: UserDefaults = ProfileSettings.current) -> Bool {
        settings.object(forKey: SettingsKey.followAddonCatalogOrder) as? Bool ?? false
    }

    static func setFollowAddonOrderEnabled(_ enabled: Bool, in settings: UserDefaults = ProfileSettings.current) {
        let previous = isFollowAddonOrderEnabled(in: settings)
        settings.set(enabled, forKey: SettingsKey.followAddonCatalogOrder)
        if previous != enabled {
            NotificationCenter.default.post(name: changedNotification, object: nil)
        }
    }

    static func manifestCatalogOrderMap(in settings: UserDefaults = ProfileSettings.current) -> [String: [String]] {
        guard let data = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogAddonManifestOrder, in: settings),
              let map = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return [:]
        }
        return map
    }

    static func recordManifestCatalogOrder(
        _ catalogKeys: [String],
        forManifestURL url: URL,
        in settings: UserDefaults = ProfileSettings.current
    ) {
        recordManifestCatalogOrders([(manifestURL: url, catalogKeys: catalogKeys)], in: settings)
    }

    static func recordManifestCatalogOrders(
        _ entries: [(manifestURL: URL, catalogKeys: [String])],
        in settings: UserDefaults = ProfileSettings.current
    ) {
        guard !entries.isEmpty else { return }
        var map = manifestCatalogOrderMap(in: settings)
        var didChange = false
        for entry in entries {
            let normalizedURL = CinemetaCatalogRepository.normalizedManifestURL(from: entry.manifestURL.absoluteString)?.absoluteString
                ?? entry.manifestURL.absoluteString
            let normalizedKeys = normalizedOrder(entry.catalogKeys)
            if map[normalizedURL] != normalizedKeys {
                map[normalizedURL] = normalizedKeys
                didChange = true
            }
        }
        guard didChange else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(map) else { return }
        _ = HomeCatalogPayloadStore.write(data, forKey: SettingsKey.homeCatalogAddonManifestOrder, in: settings)
    }

    /// Settings → Home Catalogs → Reset to Default. Shows hidden catalog and
    /// collection rows again, turns Show Add-on Catalogs back on, brings back
    /// deleted rows and drops the row order saved on this Apple TV. Add-ons,
    /// collections, the account's own order and custom names are kept.
    static func resetToDefaults() {
        // Off, this switch hides every add-on catalog row at once.
        ProfileSettings.current.removeObject(forKey: SettingsKey.homeAddonCatalogsVisible)
        // Collections go through the pending journal, so an account pull
        // that lands before the push cannot hide them again.
        for id in disabledCollectionIds() {
            setCollectionEnabled(id, isEnabled: true)
        }
        // Rows turned on by hand stay on: the reset only shows rows.
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogDisabled)
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogDeleted)
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogOrder)

        let accountOrder = syncedCatalogOrderIndex()
        if accountOrder.isEmpty {
            // No account order to fall back to: Home records its rows again
            // in their natural order.
            let storageKey = snapshotStorageKey(for: ProfileSettings.current)
            LargePayloadStore.remove(key: storageKey, directory: snapshotDirectoryName)
            invalidateSnapshotCache(for: storageKey)
        } else {
            // The catalog push sends the recorded rows in their recorded
            // order. Put the rows the account knows back in the account's
            // order first, or the push would send the dropped order to it.
            let rows = snapshotRows()
            func accountIndex(_ row: SnapshotRow) -> Int? {
                accountOrder[row.settingsKey ?? sectionOrderKey(row.id)]
            }
            var known = rows.filter { accountIndex($0) != nil }
                .sorted { (accountIndex($0) ?? 0) < (accountIndex($1) ?? 0) }
                .makeIterator()
            let reordered = rows.map { row in
                accountIndex(row) == nil ? row : (known.next() ?? row)
            }
            if reordered != rows {
                writeSnapshotRows(reordered)
            }
        }
        NotificationCenter.default.post(name: changedNotification, object: nil)
        NotificationCenter.default.post(name: snapshotChangedNotification, object: nil)
    }

    static func syncedOrder() -> [String] {
        guard let data = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogSyncedOrder),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return normalizedOrder(keys)
    }

    static func effectiveOrderKeys() -> [String] {
        let local = savedOrder()
        if !local.isEmpty { return local }
        return syncedOrder()
    }

    /// Home sections use `addon_<catalog-key>` ids while the account layout
    /// uses the catalog key without that UI prefix. Store the canonical form
    /// locally too, so a locally saved reorder survives the next catalog load.
    static func normalizedOrder(_ keys: [String]) -> [String] {
        var seen = Set<String>()
        return keys.compactMap { rawKey in
            let key = sectionOrderKey(rawKey)
            guard !key.isEmpty, seen.insert(key).inserted else { return nil }
            return key
        }
    }

    static func sectionOrderKey(_ id: String) -> String {
        if id.hasPrefix("addon_") {
            return String(id.dropFirst("addon_".count))
        }
        return id
    }

    /// Account catalog keys (`<addonId>_<type>_<catalogId>`) the user has hidden
    /// from Home on another device, pulled from the account. The repository
    /// consults this to drop hidden catalog rows before building Home.
    static func disabledCatalogKeys() -> Set<String> {
        guard let data = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogDisabled),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(keys)
    }

    /// Keys or IDs permanently deleted locally from Home layout.
    static func deletedCatalogKeys(in settings: UserDefaults = ProfileSettings.current) -> Set<String> {
        guard let data = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogDeleted, in: settings),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(keys)
    }

    /// Keys explicitly enabled by a local toggle or by the account's Home
    /// order. Local reorder and snapshot rows are intentionally not intent.
    static func explicitHomeCatalogKeys() -> Set<String> {
        explicitHomeCatalogKeys(disabled: disabledCatalogKeys())
    }

    private static func explicitHomeCatalogKeys(disabled: Set<String>) -> Set<String> {
        let account = syncedOrder()
        return localExplicitHomeCatalogKeys().union(account)
            .filter { !$0.hasPrefix(TVHomeSection.collectionIdPrefix) }
            .subtracting(disabled)
    }

    private static func localExplicitHomeCatalogKeys() -> Set<String> {
        guard let data = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogExplicitEnabled),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(keys)
    }

    struct HomeVisibilityContext {
        let collectionSources: [CatalogHomeVisibilityResolver.Source]
        let explicitHomeKeys: Set<String>
        let disabledCatalogKeys: Set<String>
        let enabledPlexCollectionSectionIDs: Set<String>
    }

    static func homeVisibilityContext() -> HomeVisibilityContext {
        let disabled = disabledCatalogKeys()
        let enabledPlexIDs = Set(
            PlexCollectionStore.loadCollections(in: ProfileSettings.current)
                .filter(\.isEnabledOnHome)
                .map(\.homeSectionID)
        )
        return HomeVisibilityContext(
            collectionSources: CatalogHomeVisibilityResolver.collectionSources(),
            explicitHomeKeys: explicitHomeCatalogKeys(disabled: disabled),
            disabledCatalogKeys: disabled,
            enabledPlexCollectionSectionIDs: enabledPlexIDs
        )
    }

    static func clearDeletedFlag(forSectionID sectionID: String, in settings: UserDefaults = ProfileSettings.current) {
        var deleted = deletedCatalogKeys(in: settings)
        guard deleted.remove(sectionID) != nil else { return }
        guard let data = try? JSONEncoder().encode(Array(deleted).sorted()) else { return }
        _ = HomeCatalogPayloadStore.write(data, forKey: SettingsKey.homeCatalogDeleted, in: settings)
    }

    static func disabledAddonIDs() -> Set<String> {
        guard let data = ProfileSettings.current.data(forKey: SettingsKey.homeCatalogDisabledAddonIDs),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }

    static func disabledAddonNames() -> Set<String> {
        guard let data = ProfileSettings.current.data(forKey: SettingsKey.homeCatalogDisabledAddonNames),
              let names = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(names)
    }

    static func normalizedAddonSourceName(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func setDisabledAddonSources(ids: Set<String>, names: Set<String>) {
        persist(ids, forKey: SettingsKey.homeCatalogDisabledAddonIDs)
        persist(
            Set(names.map(Self.normalizedAddonSourceName)),
            forKey: SettingsKey.homeCatalogDisabledAddonNames
        )
    }

    private static let pendingCollectionVisibilityKey = "nuvio.tv.homeCollectionVisibility.pending"

    /// Local choices remain authoritative until an explicit remote item confirms
    /// them. This small profile-scoped journal also survives a failed push/restart.
    static func pendingCollectionVisibility(in settings: UserDefaults = ProfileSettings.current) -> [String: Bool] {
        guard let data = settings.data(forKey: pendingCollectionVisibilityKey),
              let values = try? JSONDecoder().decode([String: Bool].self, from: data) else { return [:] }
        return values
    }

    private static func savePendingCollectionVisibility(_ values: [String: Bool], in settings: UserDefaults) {
        if values.isEmpty {
            settings.removeObject(forKey: pendingCollectionVisibilityKey)
        } else if let data = try? JSONEncoder().encode(values) {
            settings.set(data, forKey: pendingCollectionVisibilityKey)
        }
    }

    private static func recordCollectionVisibility(_ id: String, isEnabled: Bool) {
        let settings = ProfileSettings.current
        var pending = pendingCollectionVisibility(in: settings)
        pending[id] = isEnabled
        savePendingCollectionVisibility(pending, in: settings)
    }

    /// A missing remote item is not an acknowledgement. Conflicting duplicate
    /// items are also left pending rather than discarding the user's choice.
    static func acknowledgeCollectionVisibility(_ remote: [(id: String, enabled: Bool)], in settings: UserDefaults) {
        var pending = pendingCollectionVisibility(in: settings)
        let original = pending
        for (id, enabled) in original {
            let matches = remote.filter { $0.id == id }
            if !matches.isEmpty, matches.allSatisfy({ $0.enabled == enabled }) {
                pending.removeValue(forKey: id)
            }
        }
        if pending != original { savePendingCollectionVisibility(pending, in: settings) }
    }

    /// Remote visibility plus local choices not yet acknowledged by the account.
    static func disabledCollectionIds() -> Set<String> {
        let data = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCollectionDisabled)
        let keys = data.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        var disabled = Set(keys)
        for (id, enabled) in pendingCollectionVisibility() {
            if enabled { disabled.remove(id) } else { disabled.insert(id) }
        }
        return disabled
    }

    /// Account catalog keys in the account's Home order → position, used by the
    /// repository to order the add-on catalog rows. Empty when nothing synced.
    static func syncedCatalogOrderIndex() -> [String: Int] {
        guard let data = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogSyncedOrder),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [:] }
        var index: [String: Int] = [:]
        for (position, key) in keys.enumerated() where index[key] == nil {
            index[key] = position
        }
        return index
    }

    /// Saved order first (rows the user has placed), then any new rows in
    /// their natural position order — mirrors Android's orderedKeys behavior.
    /// Falls back to the account-synced order when no local reorder exists.
    /// When `followAddonCatalogOrder` is enabled, catalog rows follow each
    /// add-on's manifest order while keeping the saved custom order intact.
    static func apply(to sections: [TVHomeSection]) -> [TVHomeSection] {
        guard !sections.isEmpty else { return sections }
        let targets = sections.map {
            OrderTarget(
                id: $0.id,
                settingsKey: $0.catalogSettingsKey,
                manifestURL: $0.manifestURL,
                isCollection: $0.isCollectionRow,
                isPinnedCollection: $0.isCollectionRow && $0.isPinnedCollection
            )
        }
        let customOrder = effectiveOrderKeys()
        let followAddonOrder = isFollowAddonOrderEnabled() && !targets.allSatisfy(\.isPinnedCollection)
        let sortedIndices = orderedIndices(
            for: targets,
            customOrder: customOrder,
            followAddonOrder: followAddonOrder,
            in: ProfileSettings.current
        )
        return sortedIndices.map { sections[$0] }
    }

    static func applyAddonOrder(
        toSnapshotRows rows: [SnapshotRow],
        pinnedCollectionIDs: Set<String> = [],
        in settings: UserDefaults = ProfileSettings.current
    ) -> [SnapshotRow] {
        guard !rows.isEmpty else { return rows }
        let targets = rows.map { row in
            let isCollection = row.id.hasPrefix(TVHomeSection.collectionIdPrefix)
            let collectionID = isCollection
                ? String(row.id.dropFirst(TVHomeSection.collectionIdPrefix.count))
                : ""
            return OrderTarget(
                id: row.id,
                settingsKey: row.settingsKey,
                manifestURL: row.manifestURL,
                isCollection: isCollection,
                isPinnedCollection: isCollection && pinnedCollectionIDs.contains(collectionID)
            )
        }
        let sortedIndices = orderedIndices(
            for: targets,
            customOrder: effectiveOrderKeys(),
            followAddonOrder: true,
            in: settings
        )
        return sortedIndices.map { rows[$0] }
    }

    private struct OrderTarget {
        let id: String
        let settingsKey: String?
        let manifestURL: String?
        let isCollection: Bool
        let isPinnedCollection: Bool
    }

    private static func orderKeys(for target: OrderTarget) -> [String] {
        var keys = [target.id]
        let normalized = sectionOrderKey(target.id)
        if normalized != target.id {
            keys.append(normalized)
        }
        if let settingsKey = target.settingsKey, !keys.contains(settingsKey) {
            keys.append(settingsKey)
        }
        return keys
    }

    private static func bestOrderIndex(for target: OrderTarget, in indexByKey: [String: Int]) -> Int? {
        for key in orderKeys(for: target) {
            if let index = indexByKey[key] {
                return index
            }
        }
        return nil
    }

    private static func orderedIndicesByCustomOrder(
        _ indices: [Int],
        targets: [OrderTarget],
        customOrder: [String]
    ) -> [Int] {
        guard !customOrder.isEmpty, indices.count > 1 else { return indices }
        var indexByKey: [String: Int] = [:]
        for (index, key) in customOrder.enumerated() where indexByKey[key] == nil {
            indexByKey[key] = index
        }
        let known = indices
            .filter { bestOrderIndex(for: targets[$0], in: indexByKey) != nil }
            .sorted {
                let lhs = bestOrderIndex(for: targets[$0], in: indexByKey) ?? 0
                let rhs = bestOrderIndex(for: targets[$1], in: indexByKey) ?? 0
                return lhs != rhs ? lhs < rhs : $0 < $1
            }
        let unknown = indices.filter { bestOrderIndex(for: targets[$0], in: indexByKey) == nil }
        return known + unknown
    }

    private static func orderedIndices(
        for targets: [OrderTarget],
        customOrder: [String],
        followAddonOrder: Bool,
        in settings: UserDefaults
    ) -> [Int] {
        let allIndices = Array(targets.indices)
        guard followAddonOrder else {
            return orderedIndicesByCustomOrder(allIndices, targets: targets, customOrder: customOrder)
        }

        let pinnedIndices = orderedIndicesByCustomOrder(
            allIndices.filter { targets[$0].isPinnedCollection },
            targets: targets,
            customOrder: customOrder
        )
        let unpinnedIndices = allIndices.filter { !targets[$0].isPinnedCollection }
        let catalogIndices = unpinnedIndices.filter { !targets[$0].isCollection }
        let unpinnedCollectionIndices = unpinnedIndices.filter { targets[$0].isCollection }

        let configuredURLs = CinemetaCatalogRepository.configuredStreamAddonManifestURLs(in: settings)
        var addonIndexByURL: [String: Int] = [:]
        for (idx, url) in configuredURLs.enumerated() {
            let normalized = CinemetaCatalogRepository.normalizedManifestURL(from: url.absoluteString)?.absoluteString
                ?? url.absoluteString
            if addonIndexByURL[normalized] == nil {
                addonIndexByURL[normalized] = idx
            }
        }
        let manifestOrders = manifestCatalogOrderMap(in: settings)
        let cinemetaURL = CinemetaCatalogRepository.normalizedManifestURL(
            from: "https://v3-cinemeta.strem.io/manifest.json"
        )?.absoluteString
        let cinemetaDefaultCatalogRank: [String: Int] = [
            "com.linvo.cinemeta_movie_top": 0,
            "movie_top": 0,
            "com.linvo.cinemeta_series_top": 1,
            "series_top": 1,
            "com.linvo.cinemeta_movie_imdbRating": 2,
            "movie_rating": 2,
            "com.linvo.cinemeta_series_imdbRating": 3,
            "series_rating": 3
        ]

        struct CatalogRank: Comparable {
            let tier: Int
            let addonIndex: Int
            let catalogIndex: Int
            let offset: Int

            static func < (lhs: CatalogRank, rhs: CatalogRank) -> Bool {
                if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
                if lhs.addonIndex != rhs.addonIndex { return lhs.addonIndex < rhs.addonIndex }
                if lhs.catalogIndex != rhs.catalogIndex { return lhs.catalogIndex < rhs.catalogIndex }
                return lhs.offset < rhs.offset
            }
        }

        func manifestURLForTarget(_ target: OrderTarget) -> String? {
            if let raw = target.manifestURL,
               let normalized = CinemetaCatalogRepository.normalizedManifestURL(from: raw)?.absoluteString {
                return normalized
            }
            if ["movie_top", "series_top", "movie_rating", "series_rating"].contains(target.id)
                || target.settingsKey?.hasPrefix("\(CinemetaCatalogRepository.cinemetaAddonId)_") == true {
                return cinemetaURL
            }
            return nil
        }

        func catalogMetadata(for offset: Int) -> (rank: CatalogRank, blockID: String) {
            let target = targets[offset]
            if let url = manifestURLForTarget(target), let addonIndex = addonIndexByURL[url] {
                let catalogKeys = manifestOrders[url] ?? []
                var catalogIndex: Int?
                for key in orderKeys(for: target) {
                    if let idx = catalogKeys.firstIndex(of: key) {
                        catalogIndex = idx
                        break
                    }
                }
                if catalogIndex == nil, url == cinemetaURL {
                    for key in orderKeys(for: target) {
                        if let idx = cinemetaDefaultCatalogRank[key] {
                            catalogIndex = idx
                            break
                        }
                    }
                }
                return (
                    CatalogRank(tier: 1, addonIndex: addonIndex, catalogIndex: catalogIndex ?? Int.max, offset: offset),
                    "addon:\(url)"
                )
            }
            return (
                CatalogRank(tier: 0, addonIndex: 0, catalogIndex: 0, offset: offset),
                "builtin:\(offset)"
            )
        }

        let rankedCatalogs = catalogIndices.map { offset -> (offset: Int, rank: CatalogRank, blockID: String) in
            let meta = catalogMetadata(for: offset)
            return (offset, meta.rank, meta.blockID)
        }.sorted { $0.rank < $1.rank }

        guard !unpinnedCollectionIndices.isEmpty else {
            return pinnedIndices + rankedCatalogs.map(\.offset)
        }

        var customIndexByKey: [String: Int] = [:]
        for (index, key) in customOrder.enumerated() where customIndexByKey[key] == nil {
            customIndexByKey[key] = index
        }

        // Group sorted catalogs into contiguous source blocks so an unpinned
        // collection never splits an add-on's manifest block.
        var blocks: [(blockID: String, offsets: [Int], minCustomPos: Int?)] = []
        for entry in rankedCatalogs {
            let pos = bestOrderIndex(for: targets[entry.offset], in: customIndexByKey)
            if let lastIndex = blocks.indices.last, blocks[lastIndex].blockID == entry.blockID {
                blocks[lastIndex].offsets.append(entry.offset)
                if let pos {
                    blocks[lastIndex].minCustomPos = min(blocks[lastIndex].minCustomPos ?? pos, pos)
                }
            } else {
                blocks.append((entry.blockID, [entry.offset], pos))
            }
        }

        // Place each unpinned collection before the first block whose earliest
        // custom position is after the collection's custom position; unplaced
        // collections trail after all catalog blocks.
        var collectionsBySlot: [[Int]] = Array(repeating: [], count: blocks.count + 1)
        for colOffset in unpinnedCollectionIndices {
            guard let colPos = bestOrderIndex(for: targets[colOffset], in: customIndexByKey) else {
                collectionsBySlot[blocks.count].append(colOffset)
                continue
            }
            var slot = blocks.count
            for (blockIndex, block) in blocks.enumerated() {
                if let blockPos = block.minCustomPos, blockPos > colPos {
                    slot = blockIndex
                    break
                }
            }
            collectionsBySlot[slot].append(colOffset)
        }

        for slot in collectionsBySlot.indices where collectionsBySlot[slot].count > 1 {
            collectionsBySlot[slot].sort {
                let lhs = bestOrderIndex(for: targets[$0], in: customIndexByKey) ?? Int.max
                let rhs = bestOrderIndex(for: targets[$1], in: customIndexByKey) ?? Int.max
                return lhs != rhs ? lhs < rhs : $0 < $1
            }
        }

        var orderedUnpinned: [Int] = []
        orderedUnpinned.reserveCapacity(unpinnedIndices.count)
        for (blockIndex, block) in blocks.enumerated() {
            orderedUnpinned.append(contentsOf: collectionsBySlot[blockIndex])
            orderedUnpinned.append(contentsOf: block.offsets)
        }
        orderedUnpinned.append(contentsOf: collectionsBySlot[blocks.count])
        return pinnedIndices + orderedUnpinned
    }

    /// Home's row order: pinned collections above every other row, and each
    /// group in the saved order. Pinned collections follow the saved order
    /// among themselves, as in the desktop app, rather than the order of the
    /// collections list.
    static func applyKeepingPinnedCollectionsFirst(to sections: [TVHomeSection]) -> [TVHomeSection] {
        let isPinned: (TVHomeSection) -> Bool = { $0.isCollectionRow && $0.isPinnedCollection }
        return apply(to: sections.filter(isPinned)) + apply(to: sections.filter { !isPinned($0) })
    }

    /// One row as the Settings list needs it: what to call it, which add-on it
    /// came from, and the key that hides it.
    struct SnapshotRow: Equatable, Sendable {
        let id: String
        let title: String
        var addonName: String? = nil
        var addonId: String? = nil
        var contentType: String? = nil
        var catalogId: String? = nil
        var manifestURL: String? = nil
        var manifestShowInHome: Bool? = nil
        /// Nil for a row that cannot be hidden (Continue Watching).
        var settingsKey: String? = nil
        var posterShape: String? = nil
    }

    /// The account's key for a catalog row. Kept here so the repository, Home
    /// and Settings cannot drift into two spellings of the same key.
    static func catalogSettingsKey(addonId: String, contentType: String, catalogId: String) -> String {
        "\(addonId)_\(contentType)_\(catalogId)"
    }

    /// Records the effective rows after a Home load.
    ///
    /// Preserves all previously recorded snapshot rows (both hidden rows and
    /// active rows whose network requests may have been empty, in-flight, or
    /// temporarily failed) at their existing positions so the user's custom
    /// layout order is never purged or scrambled.
    static func writeSnapshot(_ sections: [TVHomeSection]) {
        TVHomeDebugTrace.measure("TVHomeCatalogOrder.writeSnapshot count=\(sections.count)") {
            let rows = mergedSnapshotRows(
                current: makeSnapshotRows(from: sections),
                previous: snapshotRows(in: ProfileSettings.current)
            )
            writeSnapshotRows(rows, in: ProfileSettings.current)
        }
    }

    /// Coalesces Home's progressive catalog updates and persists the result on
    /// a non-main actor. The caller only builds the small row descriptor array;
    /// UserDefaults I/O, JSON serialization, and notification delivery happen
    /// after a quiet period so a catalog response cannot block focus/layout.
    static func scheduleSnapshotWrite(_ sections: [TVHomeSection]) {
        let rows = makeSnapshotRows(from: sections)
        schedulePrecomputedSnapshotWrite(rows, profileID: ProfileSettings.activeProfileID)
    }

    static func schedulePrecomputedSnapshotWrite(_ rows: [SnapshotRow], profileID: String?) {
        Task {
            await snapshotWriter.schedule(rows: rows, profileID: profileID)
        }
    }

    /// Batches multiple add-on snapshot row updates into a single snapshot write,
    /// avoiding repeated disk writes, settings version bumps, and sync pushes.
    static func batchReplaceSnapshotRows(
        _ updates: [(addonID: String, addonName: String, additions: [SnapshotRow])]
    ) {
        guard !updates.isEmpty else { return }
        for update in updates {
            if let url = update.additions.compactMap(\.manifestURL).first {
                AddonCatalogRemovalStore.didDiscover(addonID: update.addonID, manifestURL: url, in: ProfileSettings.current)
            }
        }
        let current = snapshotRows()
        let deleted = deletedCatalogKeys()
        func isDeleted(_ row: SnapshotRow) -> Bool {
            deleted.contains(row.id)
                || (row.settingsKey != nil && deleted.contains(row.settingsKey!))
                || deleted.contains(sectionOrderKey(row.id))
        }

        var rows = current
        for update in updates {
            let normalizedName = normalizedAddonSourceName(update.addonName)
            func belongsToSource(_ row: SnapshotRow) -> Bool {
                if row.addonId == update.addonID { return true }
                guard row.addonId == nil, let rowName = row.addonName else { return false }
                return normalizedAddonSourceName(rowName) == normalizedName
            }

            let insertionIndex = rows.firstIndex(where: belongsToSource) ?? rows.count
            rows = rows.filter { !belongsToSource($0) && !isDeleted($0) }
            var seen = Set<String>()
            let uniqueAdditions = update.additions.filter { !isDeleted($0) && seen.insert($0.id).inserted }
            rows.insert(contentsOf: uniqueAdditions, at: min(insertionIndex, rows.count))
        }

        guard rows != current else { return }
        writeSnapshotRows(rows)
    }

    /// Replaces one add-on's rows with the catalogs that actually returned
    /// content. Dynamic manifests rotate candidates, so merging would retain
    /// stale recommendations that no longer exist on Home.
    static func replaceSnapshotRows(
        forAddonID addonID: String,
        addonName: String,
        with additions: [SnapshotRow]
    ) {
        batchReplaceSnapshotRows([(addonID: addonID, addonName: addonName, additions: additions)])
    }

    static func writeSnapshotRows(_ rows: [SnapshotRow], in settings: UserDefaults = ProfileSettings.current) {
        TVHomeDebugTrace.measure("TVHomeCatalogOrder.writeSnapshotRows count=\(rows.count)") {
            let deleted = deletedCatalogKeys(in: settings)
            let removed = AddonCatalogRemovalStore.context(in: settings)
            let filteredRows = rows.filter { row in
                if removed.removes(row) { return false }
                if deleted.contains(row.id) { return false }
                if let key = row.settingsKey, deleted.contains(key) { return false }
                let normalized = sectionOrderKey(row.id)
                if deleted.contains(normalized) { return false }
                return true
            }
            let uniqueRows = uniqueSnapshotRows(filteredRows)
            let storageKey = snapshotStorageKey(for: settings)
            let removalGeneration = AddonCatalogRemovalStore.generation(in: settings)

            // Synchronously update in-memory row cache under lock so immediate callers/reads reflect changes
            snapshotCacheLock.withLock {
                snapshotCacheRows[storageKey] = uniqueRows
            }

            // Serial persistence stops an older write landing after cleanup.
            snapshotPersistenceQueue.async {
                guard AddonCatalogRemovalStore.generation(in: settings) == removalGeneration else { return }
                let removedNow = AddonCatalogRemovalStore.context(in: settings)
                let payload = uniqueRows.filter { !removedNow.removes($0) }.map { row -> [String: String] in
                    var entry = ["id": row.id, "title": row.title]
                    if let addonName = row.addonName { entry["addon"] = addonName }
                    if let addonId = row.addonId { entry["addonId"] = addonId }
                    if let contentType = row.contentType { entry["type"] = contentType }
                    if let catalogId = row.catalogId { entry["catalogId"] = catalogId }
                    if let manifestURL = row.manifestURL { entry["manifestURL"] = manifestURL }
                    if let manifestShowInHome = row.manifestShowInHome {
                        entry["manifestShowInHome"] = manifestShowInHome ? "true" : "false"
                    }
                    if let settingsKey = row.settingsKey { entry["key"] = settingsKey }
                    if let posterShape = row.posterShape { entry["posterShape"] = posterShape }
                    return entry
                }
                guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
                let isSameAsCached: Bool = snapshotCacheLock.withLock {
                    snapshotCacheData[storageKey] == data
                }
                if isSameAsCached {
                    if settings.object(forKey: SettingsKey.homeCatalogTitles) != nil {
                        settings.removeObject(forKey: SettingsKey.homeCatalogTitles)
                    }
                    if UserDefaults.standard.object(forKey: SettingsKey.homeCatalogTitles) != nil {
                        UserDefaults.standard.removeObject(forKey: SettingsKey.homeCatalogTitles)
                    }
                    return
                }

                let existing = LargePayloadStore.read(key: storageKey, directory: snapshotDirectoryName)
                if existing != data {
                    if LargePayloadStore.write(data, key: storageKey, directory: snapshotDirectoryName) {
                        if settings.object(forKey: SettingsKey.homeCatalogTitles) != nil {
                            settings.removeObject(forKey: SettingsKey.homeCatalogTitles)
                        }
                        if UserDefaults.standard.object(forKey: SettingsKey.homeCatalogTitles) != nil {
                            UserDefaults.standard.removeObject(forKey: SettingsKey.homeCatalogTitles)
                        }
                    }
                    snapshotCacheLock.withLock {
                        snapshotCacheData[storageKey] = data
                    }
                    postSnapshotChangedNotification()
                } else {
                    snapshotCacheLock.withLock {
                        snapshotCacheData[storageKey] = data
                    }
                    if settings.object(forKey: SettingsKey.homeCatalogTitles) != nil {
                        settings.removeObject(forKey: SettingsKey.homeCatalogTitles)
                    }
                    if UserDefaults.standard.object(forKey: SettingsKey.homeCatalogTitles) != nil {
                        UserDefaults.standard.removeObject(forKey: SettingsKey.homeCatalogTitles)
                    }
                }
            }
        }
    }

    static func snapshotRows(in settings: UserDefaults = ProfileSettings.current) -> [SnapshotRow] {
        let storageKey = snapshotStorageKey(for: settings)
        let cached = snapshotCacheLock.withLock {
            snapshotCacheRows[storageKey]
        }
        if let cached {
            let removed = AddonCatalogRemovalStore.context(in: settings)
            return cached.filter { !removed.removes($0) }
        }
        let data: Data? = {
            if let fileData = LargePayloadStore.read(key: storageKey, directory: snapshotDirectoryName) {
                return fileData
            }
            guard let legacy = settings.data(forKey: SettingsKey.homeCatalogTitles) ?? UserDefaults.standard.data(forKey: SettingsKey.homeCatalogTitles) else {
                return nil
            }
            if LargePayloadStore.write(legacy, key: storageKey, directory: snapshotDirectoryName) {
                if settings.object(forKey: SettingsKey.homeCatalogTitles) != nil {
                    settings.removeObject(forKey: SettingsKey.homeCatalogTitles)
                }
                if UserDefaults.standard.object(forKey: SettingsKey.homeCatalogTitles) != nil {
                    UserDefaults.standard.removeObject(forKey: SettingsKey.homeCatalogTitles)
                }
            }
            return legacy
        }()
        guard let data else { return [] }
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: String]] else {
            LargePayloadStore.remove(key: storageKey, directory: snapshotDirectoryName)
            invalidateSnapshotCache(for: storageKey)
            return []
        }
        let customTitles: [String: String]
        if let customData = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogCustomTitles, in: settings),
           let decoded = try? JSONDecoder().decode([String: String].self, from: customData) {
            customTitles = decoded
        } else {
            customTitles = [:]
        }
        let deleted = deletedCatalogKeys(in: settings)
        let removed = AddonCatalogRemovalStore.context(in: settings)
        let resolvedRows: [SnapshotRow] = rows.compactMap { (row: [String: String]) -> SnapshotRow? in
            guard let id = row["id"], let title = row["title"] else { return nil }
            if deleted.contains(id) { return nil }
            let addonName = row["addon"]
            let settingsKey = row["key"]
            if let settingsKey, deleted.contains(settingsKey) { return nil }
            let normalized = sectionOrderKey(id)
            if deleted.contains(normalized) { return nil }
            // Resolve the display title: custom title from sync takes precedence,
            // then strip the add-on name prefix from the persisted catalog name.
            let resolvedTitle: String
            if id.hasPrefix(TVHomeSection.plexCollectionIdPrefix) {
                resolvedTitle = title
            } else if let key = settingsKey, let custom = customTitles[key], !custom.isEmpty {
                resolvedTitle = custom
            } else {
                resolvedTitle = cleanCatalogTitle(title, addonName: addonName)
            }
            return SnapshotRow(
                id: id,
                title: resolvedTitle,
                addonName: addonName,
                addonId: row["addonId"],
                contentType: row["type"],
                catalogId: row["catalogId"],
                manifestURL: row["manifestURL"],
                manifestShowInHome: row["manifestShowInHome"].flatMap(Bool.init),
                settingsKey: settingsKey,
                posterShape: row["posterShape"]
            )
        }
        let uniqueRows = uniqueSnapshotRows(resolvedRows.filter { !removed.removes($0) })
        snapshotCacheLock.withLock {
            snapshotCacheData[storageKey] = data
            snapshotCacheRows[storageKey] = uniqueRows
        }
        return uniqueRows
    }

    static func makeSnapshotRows(from sections: [TVHomeSection]) -> [SnapshotRow] {
        sections.map {
            SnapshotRow(
                id: $0.id,
                title: $0.title,
                addonName: $0.addonName,
                addonId: $0.addonId,
                contentType: $0.contentType,
                catalogId: $0.catalogId,
                manifestURL: $0.manifestURL,
                manifestShowInHome: $0.manifestShowInHome,
                settingsKey: $0.catalogSettingsKey,
                posterShape: $0.posterShape ?? $0.items.first(where: { $0.posterShape != nil })?.posterShape
            )
        }
    }

    private static func uniqueSnapshotRows(_ rows: [SnapshotRow]) -> [SnapshotRow] {
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id).inserted }
    }

    static func mergedSnapshotRows(
        current: [SnapshotRow],
        previous: [SnapshotRow]
    ) -> [SnapshotRow] {
        let deleted = deletedCatalogKeys()
        func isDeleted(_ row: SnapshotRow) -> Bool {
            deleted.contains(row.id)
                || (row.settingsKey != nil && deleted.contains(row.settingsKey!))
                || deleted.contains(sectionOrderKey(row.id))
        }
        var rows = uniqueSnapshotRows(current).filter { !isDeleted($0) }
        var seen = Set(rows.map(\.id))

        for (index, previousRow) in previous.enumerated() {
            guard !isDeleted(previousRow), seen.insert(previousRow.id).inserted else { continue }
            rows.insert(previousRow, at: min(index, rows.count))
        }
        return rows
    }

    private static func postSnapshotChangedNotification() {
        let post = {
            NotificationCenter.default.post(name: snapshotChangedNotification, object: nil)
        }
        if Thread.isMainThread {
            post()
        } else {
            DispatchQueue.main.async(execute: post)
        }
    }

    /// Rows for the Settings reorder list, from the last Home snapshot.
    static func snapshotRows() -> [SnapshotRow] {
        snapshotRows(in: ProfileSettings.current)
    }

    /// Builds the account payload for the current Home catalog snapshot.
    /// Home's `addon_...` ids are UI-only; sync receives the source add-on id,
    /// media type, catalog id, enabled state, and saved row order.
    static func syncItems() -> [[String: Any]] {
        var items: [[String: Any]] = []
        var seenCollectionIds = Set<String>()
        let visibility = homeVisibilityContext()
        let rawRows = snapshotRows()
        let customOrder = effectiveOrderKeys()
        let orderedRows: [SnapshotRow]
        if isFollowAddonOrderEnabled(), !customOrder.isEmpty {
            let targets = rawRows.map {
                OrderTarget(
                    id: $0.id,
                    settingsKey: $0.settingsKey,
                    manifestURL: $0.manifestURL,
                    isCollection: $0.id.hasPrefix(TVHomeSection.collectionIdPrefix),
                    isPinnedCollection: false
                )
            }
            orderedRows = orderedIndicesByCustomOrder(
                Array(rawRows.indices),
                targets: targets,
                customOrder: customOrder
            ).map { rawRows[$0] }
        } else {
            orderedRows = rawRows
        }
        for row in orderedRows {
            guard let settingsKey = row.settingsKey else { continue }
            if settingsKey.hasPrefix(TVHomeSection.plexCollectionIdPrefix) {
                continue
            }

            if settingsKey.hasPrefix(TVHomeSection.collectionIdPrefix) {
                let collectionId = String(settingsKey.dropFirst(TVHomeSection.collectionIdPrefix.count))
                guard !collectionId.isEmpty, seenCollectionIds.insert(collectionId).inserted else { continue }
                let customTitle = customTitle(forCatalogKey: settingsKey) ?? ""
                items.append([
                    "addon_id": "",
                    "type": "",
                    "catalog_id": "",
                    "enabled": isRowEnabled(row, context: visibility),
                    "order": items.count,
                    "custom_title": customTitle,
                    "is_collection": true,
                    "collection_id": collectionId
                ])
                continue
            }

            let source = catalogSyncSource(for: row)
            guard !source.addonId.isEmpty,
                  !source.contentType.isEmpty,
                  !source.catalogId.isEmpty else { continue }
            let catalogKey = catalogSettingsKey(addonId: source.addonId, contentType: source.contentType, catalogId: source.catalogId)
            if row.manifestShowInHome != true,
               !visibility.disabledCatalogKeys.contains(catalogKey),
               !visibility.explicitHomeKeys.contains(catalogKey),
               CatalogHomeVisibilityResolver.isCollectionSource(
                   addonID: source.addonId,
                   contentType: source.contentType,
                   catalogID: source.catalogId,
                   collectionSources: visibility.collectionSources,
                   manifestURL: row.manifestURL.flatMap(URL.init(string:))
               ) {
                // A folder's default-hidden state is derived, not a user choice.
                continue
            }
            let customTitle = customTitle(forCatalogKey: catalogKey) ?? ""
            items.append([
                "addon_id": source.addonId,
                "type": source.contentType,
                "catalog_id": source.catalogId,
                "enabled": isRowEnabled(row, context: visibility),
                "order": items.count,
                "custom_title": customTitle,
                "is_collection": false,
                "collection_id": ""
            ])
        }
        // Hidden/new collections may never have appeared in a rendered Home
        // snapshot. Still send their visibility, otherwise the remote merge
        // preserves an old enabled item and the next pull turns them back on.
        if CollectionsStore.activeProfileId == ProfileSettings.activeProfileID {
            let disabled = disabledCollectionIds()
            let deleted = deletedCatalogKeys()
            for collection in CollectionsStore.collections() {
                guard !collection.id.isEmpty, seenCollectionIds.insert(collection.id).inserted else { continue }
                let key = TVHomeSection.collectionIdPrefix + collection.id
                items.append([
                    "addon_id": "", "type": "", "catalog_id": "",
                    "enabled": !disabled.contains(collection.id) && !deleted.contains(key),
                    "order": items.count,
                    "custom_title": customTitle(forCatalogKey: key) ?? "",
                    "is_collection": true,
                    "collection_id": collection.id
                ])
            }
        }
        return items
    }

    private static func catalogSyncSource(
        for row: SnapshotRow
    ) -> (addonId: String, contentType: String, catalogId: String) {
        if let addonId = row.addonId,
           let contentType = row.contentType,
           let catalogId = row.catalogId {
            return (addonId, contentType, catalogId)
        }

        switch row.id {
        case "movie_top": return (CinemetaCatalogRepository.cinemetaAddonId, "movie", "top")
        case "series_top": return (CinemetaCatalogRepository.cinemetaAddonId, "series", "top")
        case "movie_rating": return (CinemetaCatalogRepository.cinemetaAddonId, "movie", "imdbRating")
        case "series_rating": return (CinemetaCatalogRepository.cinemetaAddonId, "series", "imdbRating")
        case "addon_simkl_movie_plantowatch", "simkl_plantowatch_movie": return ("simkl", "movie", "plantowatch")
        case "addon_simkl_series_plantowatch", "simkl_plantowatch_series": return ("simkl", "series", "plantowatch")
        default: return ("", "", "")
        }
    }

    /// True when the row is currently shown on Home.
    static func isRowEnabled(_ row: SnapshotRow) -> Bool {
        isRowEnabled(row, context: homeVisibilityContext())
    }

    static func isRowEnabled(_ row: SnapshotRow, context: HomeVisibilityContext) -> Bool {
        if row.addonId == CinemetaCatalogRepository.cinemetaAddonId
            || (row.settingsKey?.hasPrefix(CinemetaCatalogRepository.cinemetaAddonId + "_") ?? false)
            || ["movie_top", "series_top", "movie_rating", "series_rating"].contains(row.id) {
            if !CinemetaCatalogRepository.isCinemetaEnabled {
                return false
            }
        }
        if row.addonId == "simkl"
            || (row.settingsKey?.hasPrefix("simkl_") ?? false)
            || ["addon_simkl_movie_plantowatch", "addon_simkl_series_plantowatch", "simkl_plantowatch_movie", "simkl_plantowatch_series"].contains(row.id) {
            if !SimklSettingsStore.isPlanToWatchHomeCatalogsEnabled || SimklRuntimeSession.authenticatedState() == nil {
                return false
            }
        }
        if row.addonId == AniListService.addonID
            || (row.settingsKey?.hasPrefix(AniListService.addonID + "_") ?? false) {
            // Only the catalogs chosen in AniList Catalogs and MAL Catalogs.
            let catalogID = AniListSettings.homeCatalogID(rowID: row.id, catalogId: row.catalogId)
            if !AniListSettings.showsHomeRow(catalogId: catalogID) {
                return false
            }
        }
        if let addonId = row.addonId, disabledAddonIDs().contains(addonId) {
            return false
        }
        if let addonName = row.addonName,
           disabledAddonNames().contains(normalizedAddonSourceName(addonName)) {
            return false
        }
        if row.id.hasPrefix(TVHomeSection.plexCollectionIdPrefix) {
            return context.enabledPlexCollectionSectionIDs.contains(row.id)
        }
        if let key = row.settingsKey, key.hasPrefix(TVHomeSection.collectionIdPrefix) {
            let id = String(key.dropFirst(TVHomeSection.collectionIdPrefix.count))
            return !disabledCollectionIds().contains(id)
        }
        guard row.manifestShowInHome != false else { return false }
        let source = catalogSyncSource(for: row)
        guard !source.addonId.isEmpty,
              !source.contentType.isEmpty,
              !source.catalogId.isEmpty else {
            guard let key = row.settingsKey else { return true }
            return !context.disabledCatalogKeys.contains(key)
        }
        let key = row.settingsKey ?? catalogSettingsKey(
            addonId: source.addonId,
            contentType: source.contentType,
            catalogId: source.catalogId
        )
        guard !context.disabledCatalogKeys.contains(key) else { return false }
        return CatalogHomeVisibilityResolver.shouldInclude(
            addonID: source.addonId,
            contentType: source.contentType,
            catalogID: source.catalogId,
            collectionSources: context.collectionSources,
            manifestURL: row.manifestURL.flatMap(URL.init(string:)),
            explicitHomeKeys: context.explicitHomeKeys,
            manifestShowInHome: row.manifestShowInHome,
            disabledHomeKeys: context.disabledCatalogKeys
        )
    }

    /// Hides or restores one Home row. Writes the same profile settings the
    /// account pull writes, so the repository drops the row on Home's next load
    /// exactly as it would for a catalog hidden on another device.
    static func setRowEnabled(_ row: SnapshotRow, isEnabled: Bool) {
        guard let key = row.settingsKey else { return }
        if key.hasPrefix(TVHomeSection.plexCollectionIdPrefix) {
            PlexCollectionStore.setEnabledOnHome(isEnabled, forSectionID: row.id)
            return
        }
        if key.hasPrefix(TVHomeSection.collectionIdPrefix) {
            let id = String(key.dropFirst(TVHomeSection.collectionIdPrefix.count))
            setCollectionEnabled(id, isEnabled: isEnabled)
            return
        } else {
            var keys = disabledCatalogKeys()
            var explicitlyEnabled = localExplicitHomeCatalogKeys()
            if isEnabled {
                keys.remove(key)
                explicitlyEnabled.insert(key)
            } else {
                keys.insert(key)
                explicitlyEnabled.remove(key)
            }
            persist(keys, forKey: SettingsKey.homeCatalogDisabled)
            persist(explicitlyEnabled, forKey: SettingsKey.homeCatalogExplicitEnabled)
        }
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// Also used before Home has recorded a snapshot for a newly added collection.
    static func setCollectionEnabled(_ id: String, isEnabled: Bool) {
        guard !id.isEmpty else { return }
        recordCollectionVisibility(id, isEnabled: isEnabled)
        var ids = disabledCollectionIds()
        if isEnabled { ids.remove(id) } else { ids.insert(id) }
        if isEnabled {
            // The collection manager can restore a row even after Home Catalogs
            // deleted its snapshot entry. Remove only this collection's marker
            // so the next Home snapshot can record the restored row again.
            let key = TVHomeSection.collectionIdPrefix + id
            var deleted = deletedCatalogKeys()
            if deleted.remove(key) != nil {
                persist(deleted, forKey: SettingsKey.homeCatalogDeleted)
            }
        }
        persist(ids, forKey: SettingsKey.homeCollectionDisabled)
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// Permanently deletes a Home catalog row from snapshots, ordering, and active visibility.
    static func deleteRow(_ row: SnapshotRow) {
        if row.id.hasPrefix(TVHomeSection.plexCollectionIdPrefix) {
            PlexCollectionStore.removeFromSettings(sectionID: row.id)
            let normalized = sectionOrderKey(row.id)
            let order = savedOrder().filter { key in
                key != row.id && (row.settingsKey == nil || key != row.settingsKey!) && key != normalized
            }
            save(order)
            let currentSnapshot = snapshotRows().filter { r in
                r.id != row.id && (row.settingsKey == nil || r.settingsKey != row.settingsKey) && sectionOrderKey(r.id) != normalized
            }
            writeSnapshotRows(currentSnapshot)
            NotificationCenter.default.post(name: changedNotification, object: nil)
            NotificationCenter.default.post(name: snapshotChangedNotification, object: nil)
            return
        }
        var deleted = deletedCatalogKeys()
        deleted.insert(row.id)
        if let key = row.settingsKey {
            deleted.insert(key)
        }
        let normalized = sectionOrderKey(row.id)
        if !normalized.isEmpty {
            deleted.insert(normalized)
        }
        persist(deleted, forKey: SettingsKey.homeCatalogDeleted)

        if let key = row.settingsKey {
            if key.hasPrefix(TVHomeSection.collectionIdPrefix) {
                let id = String(key.dropFirst(TVHomeSection.collectionIdPrefix.count))
                recordCollectionVisibility(id, isEnabled: false)
                var ids = disabledCollectionIds()
                ids.insert(id)
                persist(ids, forKey: SettingsKey.homeCollectionDisabled)
            } else {
                var disabled = disabledCatalogKeys()
                var explicitlyEnabled = localExplicitHomeCatalogKeys()
                disabled.insert(key)
                explicitlyEnabled.remove(key)
                persist(disabled, forKey: SettingsKey.homeCatalogDisabled)
                persist(explicitlyEnabled, forKey: SettingsKey.homeCatalogExplicitEnabled)
            }
        }

        let order = savedOrder().filter { key in
            key != row.id && (row.settingsKey == nil || key != row.settingsKey!) && key != normalized
        }
        save(order)

        let currentSnapshot = snapshotRows().filter { r in
            r.id != row.id && (row.settingsKey == nil || r.settingsKey != row.settingsKey) && sectionOrderKey(r.id) != normalized
        }
        writeSnapshotRows(currentSnapshot)

        NotificationCenter.default.post(name: changedNotification, object: nil)
        NotificationCenter.default.post(name: snapshotChangedNotification, object: nil)
    }

    private static func persist(_ keys: Set<String>, forKey key: String) {
        guard let data = try? JSONEncoder().encode(Array(keys).sorted()) else { return }
        let usesFileStorage = [
            SettingsKey.homeCatalogOrder,
            SettingsKey.homeCatalogSyncedOrder,
            SettingsKey.homeCatalogDisabled,
            SettingsKey.homeCollectionDisabled,
            SettingsKey.homeCatalogCustomTitles,
            SettingsKey.homeCatalogExplicitEnabled,
            SettingsKey.homeCatalogDeleted
        ].contains(key)
        if usesFileStorage {
            _ = HomeCatalogPayloadStore.write(data, forKey: key)
        } else {
            ProfileSettings.current.set(data, forKey: key)
        }
    }
}

/// Debounces Home snapshot writes away from the main actor. The latest tree is
/// the only one that matters once progressive catalog responses settle.
private actor TVHomeCatalogSnapshotWriter {
    private var pendingRows: [TVHomeCatalogOrder.SnapshotRow]?
    private var pendingProfileID: String?
    private var scheduledFlush: Task<Void, Never>?

    func schedule(
        rows: [TVHomeCatalogOrder.SnapshotRow],
        profileID: String?
    ) {
        pendingRows = rows
        pendingProfileID = profileID
        scheduledFlush?.cancel()
        scheduledFlush = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 1_500_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    private func flush() {
        guard let rows = pendingRows else { return }
        let profileID = pendingProfileID
        pendingRows = nil
        pendingProfileID = nil
        scheduledFlush = nil
        guard profileID == ProfileSettings.activeProfileID else { return }

        let settings = ProfileSettings.store(for: profileID)
        let merged = TVHomeCatalogOrder.mergedSnapshotRows(
            current: rows,
            previous: TVHomeCatalogOrder.snapshotRows(in: settings)
        )
        TVHomeCatalogOrder.writeSnapshotRows(merged, in: settings)
    }
}

/// Section identifier for custom ordering on the Details screen.
enum TVDetailsSection: String, CaseIterable, Identifiable, Codable {
    case episodes
    case cast
    case related
    case network
    case production
    case comments

    var id: String { rawValue }

    init?(caseInsensitive: String) {
        let normalized = caseInsensitive.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "episodes":
            self = .episodes
        case "cast":
            self = .cast
        case "more_like_this", "morelikethis", "related":
            self = .related
        case "network", "networks":
            self = .network
        case "production", "companies":
            self = .production
        case "comments":
            self = .comments
        default:
            return nil
        }
    }

    var title: String {
        switch self {
        case .episodes:
            return L10n.string("settings_meta_episodes", fallback: "Episodes")
        case .cast:
            return L10n.string("details_cast_and_crew", fallback: "Cast & Crew")
        case .related:
            return L10n.string("settings_tmdb_module_more_like_this", fallback: "More Like This")
        case .network:
            return L10n.string("details_network", fallback: "Networks")
        case .production:
            return L10n.string("details_production", fallback: "Production")
        case .comments:
            return L10n.string("details_comments", fallback: "Comments")
        }
    }

    var subtitle: String {
        switch self {
        case .episodes:
            return L10n.string("tvos_settings_details_section_episodes_subtitle", fallback: "Season selector and episode cards")
        case .cast:
            return L10n.string("tvos_settings_details_section_cast_subtitle", fallback: "Creators, actors, and trailer button")
        case .related:
            return L10n.string("tvos_settings_details_section_related_subtitle", fallback: "Similar and recommended titles")
        case .network:
            return L10n.string("tvos_settings_details_section_network_subtitle", fallback: "Broadcast and streaming networks")
        case .production:
            return L10n.string("tvos_settings_details_section_production_subtitle", fallback: "Production companies and studios")
        case .comments:
            return L10n.string("tvos_settings_details_section_comments_subtitle", fallback: "Trakt reviews and viewer comments")
        }
    }
}

/// User-controlled ordering and visibility of sections on the Details screen (Settings → Layout → Details Sections).
enum TVDetailsSectionOrder {
    static let changedNotification = Notification.Name("nuvio.tv.detailsSectionOrder.changed")
    static let defaultOrder: [TVDetailsSection] = [.episodes, .cast, .related, .network, .production, .comments]

    static func currentOrder(in settings: UserDefaults = ProfileSettings.current) -> [TVDetailsSection] {
        var result: [TVDetailsSection] = []
        var seen = Set<TVDetailsSection>()

        if let data = settings.data(forKey: SettingsKey.detailsSectionOrder),
           let rawKeys = try? JSONDecoder().decode([String].self, from: data) {
            for raw in rawKeys {
                if let section = TVDetailsSection(caseInsensitive: raw), seen.insert(section).inserted {
                    result.append(section)
                }
            }
        }

        // Append any default sections not present in saved order to preserve forward compatibility
        for section in defaultOrder {
            if seen.insert(section).inserted {
                result.append(section)
            }
        }
        return result
    }

    static func disabledSections(in settings: UserDefaults = ProfileSettings.current) -> Set<TVDetailsSection> {
        guard let data = settings.data(forKey: SettingsKey.detailsSectionDisabled),
              let rawKeys = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        var disabled = Set<TVDetailsSection>()
        for raw in rawKeys {
            if let section = TVDetailsSection(caseInsensitive: raw) {
                disabled.insert(section)
            }
        }
        return disabled
    }

    static func isSectionEnabled(_ section: TVDetailsSection, in settings: UserDefaults = ProfileSettings.current) -> Bool {
        !disabledSections(in: settings).contains(section)
    }

    static func activeSections(in settings: UserDefaults = ProfileSettings.current) -> [TVDetailsSection] {
        let disabled = disabledSections(in: settings)
        return currentOrder(in: settings).filter { !disabled.contains($0) }
    }

    static func activeSectionCount(in settings: UserDefaults = ProfileSettings.current) -> Int {
        activeSections(in: settings).count
    }

    static func setSectionEnabled(_ section: TVDetailsSection, isEnabled: Bool, in settings: UserDefaults = ProfileSettings.current) {
        var disabled = disabledSections(in: settings)
        if isEnabled {
            disabled.remove(section)
        } else {
            disabled.insert(section)
        }
        let rawKeys = disabled.map(\.rawValue).sorted()
        if let data = try? JSONEncoder().encode(rawKeys) {
            settings.set(data, forKey: SettingsKey.detailsSectionDisabled)
        }
        notifyChange()
    }

    static func saveOrder(_ order: [TVDetailsSection], in settings: UserDefaults = ProfileSettings.current) {
        var seen = Set<TVDetailsSection>()
        var normalized: [TVDetailsSection] = []
        for section in order {
            if seen.insert(section).inserted {
                normalized.append(section)
            }
        }
        for section in defaultOrder {
            if seen.insert(section).inserted {
                normalized.append(section)
            }
        }
        let rawKeys = normalized.map(\.rawValue)
        if let data = try? JSONEncoder().encode(rawKeys) {
            settings.set(data, forKey: SettingsKey.detailsSectionOrder)
        }
        notifyChange()
    }

    static func resetToDefaults(in settings: UserDefaults = ProfileSettings.current) {
        settings.removeObject(forKey: SettingsKey.detailsSectionOrder)
        settings.removeObject(forKey: SettingsKey.detailsSectionDisabled)
        notifyChange()
    }

    private static func notifyChange() {
        ProfileSettings.notifySettingsChanged()
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }
}

/// Reorderable transport buttons shown in the player controls row.
enum TVPlayerButton: String, CaseIterable, Identifiable {
    case pip
    case episodes
    case sources
    case subtitles
    case audio
    case speed
    case engine

    var id: String { rawValue }

    init?(caseInsensitive rawValue: String) {
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "pip": self = .pip
        case "episodes": self = .episodes
        case "sources": self = .sources
        case "subtitles": self = .subtitles
        case "audio": self = .audio
        case "speed": self = .speed
        case "engine": self = .engine
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .pip:
            return L10n.string("tvos_settings_player_pip", fallback: "Picture in Picture")
        case .episodes:
            return L10n.string("tvos_settings_player_episodes", fallback: "Episodes Button")
        case .sources:
            return L10n.string("tvos_settings_player_sources", fallback: "Streams & Sources Button")
        case .subtitles:
            return L10n.string("tvos_settings_player_subtitles", fallback: "Subtitles Button")
        case .audio:
            return L10n.string("tvos_settings_player_audio", fallback: "Audio & Sound Button")
        case .speed:
            return L10n.string("tvos_settings_player_speed", fallback: "Playback Speed Button")
        case .engine:
            return L10n.string("tvos_settings_player_engine_switch", fallback: "Engine Switch Button")
        }
    }
}

/// Profile-scoped ordering for the player controls row.
enum TVPlayerButtonOrder {
    static let changedNotification = Notification.Name("nuvio.tv.playerButtonOrder.changed")
    static let defaultOrder: [TVPlayerButton] = [.pip, .episodes, .sources, .subtitles, .audio, .speed, .engine]

    static func currentOrder(in settings: UserDefaults = ProfileSettings.current) -> [TVPlayerButton] {
        var result: [TVPlayerButton] = []
        var seen = Set<TVPlayerButton>()

        if let data = settings.data(forKey: SettingsKey.playerButtonOrder),
           let rawKeys = try? JSONDecoder().decode([String].self, from: data) {
            for raw in rawKeys {
                if let button = TVPlayerButton(caseInsensitive: raw), seen.insert(button).inserted {
                    result.append(button)
                }
            }
        }

        for button in defaultOrder where seen.insert(button).inserted {
            result.append(button)
        }
        return result
    }

    static func saveOrder(_ order: [TVPlayerButton], in settings: UserDefaults = ProfileSettings.current) {
        var seen = Set<TVPlayerButton>()
        var normalized: [TVPlayerButton] = []
        for button in order where seen.insert(button).inserted {
            normalized.append(button)
        }
        for button in defaultOrder where seen.insert(button).inserted {
            normalized.append(button)
        }
        if let data = try? JSONEncoder().encode(normalized.map(\.rawValue)) {
            settings.set(data, forKey: SettingsKey.playerButtonOrder)
        }
        notifyChange()
    }

    static func resetToDefaults(in settings: UserDefaults = ProfileSettings.current) {
        saveOrder(defaultOrder, in: settings)
    }

    private static func notifyChange() {
        ProfileSettings.notifySettingsChanged()
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }
}

/// Profile-scoped order and visibility for InSight panel tabs.
enum TVSceneTabOrder {
    static let changedNotification = Notification.Name("nuvio.tv.sceneTabOrder.changed")
    /// Chapters first: they show only for a file that has them, and the panel then opens on
    /// the playing chapter. A saved order without them gets them at the end.
    static let defaultOrder: [SceneTab] = [.chapters, .autoSync, .scene, .info, .upNext, .watchParty]
    static let defaultDisabledTabs: Set<SceneTab> = [.autoSync]

    static func stableID(for tab: SceneTab) -> String {
        switch tab {
        case .chapters: return "chapters"
        case .autoSync: return "auto_sync"
        case .scene: return "scene"
        case .info: return "info"
        case .upNext: return "up_next"
        case .watchParty: return "watch_party"
        }
    }

    static func currentOrder(in settings: UserDefaults = ProfileSettings.current) -> [SceneTab] {
        var result: [SceneTab] = []
        var seen = Set<SceneTab>()

        if let data = settings.data(forKey: SettingsKey.sceneTabOrder),
           let rawIDs = try? JSONDecoder().decode([String].self, from: data) {
            for rawID in rawIDs {
                if let tab = sceneTab(for: rawID), seen.insert(tab).inserted {
                    result.append(tab)
                }
            }
        }

        for tab in defaultOrder where seen.insert(tab).inserted {
            result.append(tab)
        }
        return result
    }

    static func disabledTabs(in settings: UserDefaults = ProfileSettings.current) -> Set<SceneTab> {
        guard let data = settings.data(forKey: SettingsKey.sceneTabDisabled),
              let rawIDs = try? JSONDecoder().decode([String].self, from: data) else {
            return defaultDisabledTabs
        }
        return Set(rawIDs.compactMap { sceneTab(for: $0) })
    }

    static func enabledTabs(in settings: UserDefaults = ProfileSettings.current) -> [SceneTab] {
        let disabled = disabledTabs(in: settings)
        return currentOrder(in: settings).filter { !disabled.contains($0) }
    }

    static func enabledTabCount(in settings: UserDefaults = ProfileSettings.current) -> Int {
        enabledTabs(in: settings).count
    }

    static func setTabEnabled(_ tab: SceneTab, isEnabled: Bool, in settings: UserDefaults = ProfileSettings.current) {
        var disabled = disabledTabs(in: settings)
        if isEnabled {
            disabled.remove(tab)
        } else {
            disabled.insert(tab)
        }
        let rawIDs = defaultOrder.filter { disabled.contains($0) }.map { stableID(for: $0) }
        if let data = try? JSONEncoder().encode(rawIDs) {
            settings.set(data, forKey: SettingsKey.sceneTabDisabled)
        }
        notifyChange()
    }

    static func saveOrder(_ order: [SceneTab], in settings: UserDefaults = ProfileSettings.current) {
        var seen = Set<SceneTab>()
        var normalized: [SceneTab] = []
        for tab in order where seen.insert(tab).inserted {
            normalized.append(tab)
        }
        for tab in defaultOrder where seen.insert(tab).inserted {
            normalized.append(tab)
        }
        if let data = try? JSONEncoder().encode(normalized.map { stableID(for: $0) }) {
            settings.set(data, forKey: SettingsKey.sceneTabOrder)
        }
        notifyChange()
    }

    static func resetToDefaults(in settings: UserDefaults = ProfileSettings.current) {
        if let orderData = try? JSONEncoder().encode(defaultOrder.map { stableID(for: $0) }),
           let disabledData = try? JSONEncoder().encode(
               defaultOrder.filter { defaultDisabledTabs.contains($0) }.map { stableID(for: $0) }
           ) {
            settings.set(orderData, forKey: SettingsKey.sceneTabOrder)
            settings.set(disabledData, forKey: SettingsKey.sceneTabDisabled)
        }
        settings.set(true, forKey: SettingsKey.sceneFeatureEnabled)
        notifyChange()
    }

    private static func sceneTab(for rawID: String) -> SceneTab? {
        switch rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "chapters": return .chapters
        case "auto_sync", "autosync": return .autoSync
        case "scene", "insight", "in_sight": return .scene
        case "info": return .info
        case "up_next", "up next", "upnext": return .upNext
        case "watch_party", "watch party", "watchparty": return .watchParty
        default: return nil
        }
    }

    private static func notifyChange() {
        ProfileSettings.notifySettingsChanged()
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }
}

/// Keeps catalogs used only inside synced collection folders out of top-level
/// Home rows. Inputs are explicit so the matching rule remains deterministic.
enum CatalogHomeVisibilityResolver {
    struct Source {
        let addonIdentifier: String
        let contentType: String
        let catalogID: String
        let collectionID: String

        init(addonIdentifier: String, contentType: String, catalogID: String, collectionID: String = "") {
            self.addonIdentifier = addonIdentifier
            self.contentType = contentType
            self.catalogID = catalogID
            self.collectionID = collectionID
        }
    }

    /// Resolves every stored folder source, including folders in collections
    /// hidden from Home. Parent visibility must not change source membership.
    static func collectionSources() -> [Source] {
        CollectionsStore.collections()
            .flatMap { collection in
                collection.folders.flatMap { $0.resolvedSources }
                    .filter { $0.normalizedProvider == "addon" }
                    .compactMap { source in
                        guard let addonId = source.addonId,
                              let type = source.type,
                              let catalogId = source.catalogId else { return nil }
                        return Source(
                            addonIdentifier: addonId,
                            contentType: type,
                            catalogID: catalogId,
                            collectionID: collection.id
                        )
                    }
            }
    }

    /// Compatibility name retained for existing callers.
    static func activeCollectionSources() -> [Source] { collectionSources() }

    static func shouldInclude(
        addonID: String,
        contentType: String,
        catalogID: String,
        collectionSources: [Source],
        manifestURL: URL?,
        explicitHomeKeys: Set<String>,
        manifestShowInHome: Bool? = nil,
        disabledHomeKeys: Set<String> = []
    ) -> Bool {
        let key = TVHomeCatalogOrder.catalogSettingsKey(
            addonId: addonID,
            contentType: contentType,
            catalogId: catalogID
        )
        guard !disabledHomeKeys.contains(key), manifestShowInHome != false else { return false }
        if manifestShowInHome == true || explicitHomeKeys.contains(key) { return true }
        return !isCollectionSource(
            addonID: addonID,
            contentType: contentType,
            catalogID: catalogID,
            collectionSources: collectionSources,
            manifestURL: manifestURL
        )
    }

    static func isCollectionSource(
        addonID: String,
        contentType: String,
        catalogID: String,
        collectionSources: [Source],
        manifestURL: URL?
    ) -> Bool {
        collectionSources.contains { source in
            source.contentType == contentType
                && source.catalogID == catalogID
                && matches(source.addonIdentifier, addonID: addonID, manifestURL: manifestURL)
        }
    }

    static func matches(_ raw: String, addonID: String, manifestURL: URL?) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.caseInsensitiveCompare(addonID) == .orderedSame { return true }
        if (value.caseInsensitiveCompare(CinemetaCatalogRepository.cinemetaAddonId) == .orderedSame || value.caseInsensitiveCompare("cinemeta") == .orderedSame)
            && (addonID.caseInsensitiveCompare(CinemetaCatalogRepository.cinemetaAddonId) == .orderedSame || addonID.caseInsensitiveCompare("cinemeta") == .orderedSame) {
            return true
        }
        var candidates = [value]
        if value.lowercased().hasPrefix("addon:"),
           let separator = value.dropFirst("addon:".count).firstIndex(of: ":") {
            candidates.append(String(value[value.index(after: separator)...]))
            let embeddedID = String(value[value.index(value.startIndex, offsetBy: "addon:".count)..<separator])
            if embeddedID.caseInsensitiveCompare(addonID) == .orderedSame { return true }
        }
        guard let canonical = manifestURL.map(canonicalURL) else { return false }
        return candidates.compactMap(URL.init(string:)).contains {
            canonicalURL($0) == canonical
        }
    }

    private static func canonicalURL(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        var path = components.percentEncodedPath
        if path.split(separator: "/").last?.lowercased() == "manifest.json" {
            path = droppingTrailingSlash(String(path.dropLast("manifest.json".count)))
        } else {
            path = droppingTrailingSlash(path)
        }
        components.percentEncodedPath = path
        return components.string ?? url.absoluteString
    }

    private static func droppingTrailingSlash(_ input: String) -> String {
        var value = input
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        return value == "/" ? "" : value
    }
}

/// Cache key for the profile-scoped inputs that build Home's catalog tree.
/// The sync revision is retained by `NuvioSyncManager`, so Home sees the latest
/// identity even when account sync finishes before this view is mounted.
struct TVHomeContentIdentity: Hashable {
    let profileId: String
    let catalogRevision: UInt
    var collectionScope: String? = nil
}

struct TVHomeMainCatalogLoadKey: Hashable {
    let identity: TVHomeContentIdentity
    let catalogInputSignature: String
    let tmdbSettingsKey: String
    let isGridLayout: Bool
}

enum TVProfileGateReadiness: Equatable {
    case waiting(hasFocusableContent: Bool, targetSignature: String?)
    case ready(targetSignature: String, storeLoaded: Bool)
    case empty
    case overlay
}

/// Holds the Home screen's browsing state outside `TVHomeView` so it survives
/// the details/player push (which tears the view down). Owned by `ContentView`;
/// lets returning from a card restore the cached catalog + the focused card
/// instead of reloading and jumping back to the top.
final class TVHomeStore: ObservableObject {
    @MainActor private static var unimprovedHomeFailures: Set<String> = []
    private static let maximumConcurrentDeferredCatalogRequests = 3
    private static let initialDeferredCatalogRequestCount = 4

    private struct DeferredCatalogRequest: Sendable {
        let section: TVHomeSection
        let host: String
        let token: UUID
        let purpose: DeferredCatalogRequestPurpose
    }

    private enum DeferredCatalogRequestPurpose: Sendable {
        case viewport
        case automaticRefresh(generation: UInt)
    }

    private enum DeferredCatalogPreparationResult: Sendable {
        case success(page: CatalogPage, section: TVHomeSection)
        case empty
        case failure
    }

    struct MainHomePublicationResult: Sendable {
        let visibleSections: [TVHomeSection]
        let snapshotRows: [TVHomeCatalogOrder.SnapshotRow]?
        let hero: NuvioMeta?
        let unchanged: Bool
        let wasEmpty: Bool
        let isEmptyResult: Bool
    }

    @MainActor private var pendingDeferredPublicationTask: Task<Void, Never>?
    @MainActor private var mainPublicationGeneration: UInt = 0
    @MainActor private var pendingMainPublicationTask: Task<Void, Never>?
    @MainActor private var pendingAdaptivePublicationTask: Task<Void, Never>?
    @MainActor private var lastAdaptivePublicationAt: Date = .distantPast

    let mainCatalogRepository: CinemetaCatalogRepository

    @Published var sections: [TVHomeSection] = [] {
        didSet { sectionsRevision &+= 1 }
    }
    @Published var sectionsRevision: UInt = 0
    @Published var hero: NuvioMeta?
    @Published var lastLoadedAt: Date?
    @Published private(set) var mainCatalogIsLoading = false
    @Published private(set) var mainCatalogErrorMessage: String?
    @Published private(set) var mainLoadingPlaceholders: [TVHomeSection] = []
    @Published private(set) var mainHomePublicationRevision: UInt = 0
    private(set) var mainHomePublicationNeedsFocusSeed = false
    /// Input signature of the last successfully published main Home tree.
    private(set) var loadedCatalogInputSignature: String?
    @Published private(set) var manualCatalogRefreshGeneration: UInt = 0
    private(set) var manualCatalogRefreshProfileID: String?
    private(set) var handledManualCatalogRefreshGeneration: UInt = 0
    /// True when any last-known-good tree is available. Cache reuse additionally
    /// requires `loadedContentIdentity` to match the requested profile/revision.
    @Published private(set) var hasLoaded = false
    /// Composite "<sectionId>\u{1}<metaId>" key of the last focused card.
    var lastFocusedCardID: String?
    private var loadedContentIdentity: TVHomeContentIdentity?
    private var loadingContentIdentity: TVHomeContentIdentity?
    private var loadGeneration: UInt = 0
    private var activeMainCatalogKey: TVHomeMainCatalogLoadKey?
    private var currentMainCatalogKey: TVHomeMainCatalogLoadKey?
    private var activeMainCatalogUsesEagerLoading = false
    private var currentMainCatalogUsesEagerLoading = false
    private var completedMainCatalogKey: TVHomeMainCatalogLoadKey?
    private var activeMainCatalogTask: Task<Void, Never>?
    private var mainCatalogRequestGeneration: UInt = 0
    private var mainCatalogSections: [TVHomeSection] = []
    private var mainCollectionSections: [TVHomeSection] = []
    private var mainPlexCollectionSections: [TVHomeSection] = []
    private var mainCatalogWasColdStart = false
    private var deferredAddonRowsByID: [String: TVHomeSection] = [:]
    private var deferredAddonRowOrder: [String] = []
    private var deferredReadyRowsByID: [String: TVHomeSection] = [:]
    private var deferredFailedIDs: Set<String> = []
    private var deferredQueue: [String] = []
    private var queuedDeferredIDs: Set<String> = []
    private var initialDeferredIDs: Set<String> = []
    private var automaticRefreshQueue: [String] = []
    private var automaticRefreshQueuedIDs: Set<String> = []
    private var automaticRefreshSectionsByID: [String: TVHomeSection] = [:]
    private var automaticRefreshPendingIDs: Set<String> = []
    private var automaticRefreshKey: TVHomeMainCatalogLoadKey?
    private var automaticRefreshProtectedIDs: Set<String> = []
    private var automaticRefreshGeneration: UInt = 0
    private var automaticRefreshDidPublish = false
    private var deferredViewportWantedOrder: [String] = []
    private var deferredViewportWantedIDs: Set<String> = []
    private var activeDeferredRequestsByID: [String: DeferredCatalogRequest] = [:]
    private var activeDeferredTasksByID: [String: Task<Void, Never>] = [:]
    private var activeDeferredHosts: [String: UUID] = [:]
    private var deferredDiscoveryComplete = false
    private var hasSeenViewportCatalogs = false
    /// Fast scrolling only gates publication; it is deliberately not observable.
    var suspendMainHomePublicationForFastScrolling = false

    init(mainCatalogRepository: CinemetaCatalogRepository = CinemetaCatalogRepository()) {
        self.mainCatalogRepository = mainCatalogRepository
    }

    func isLoaded(for identity: TVHomeContentIdentity) -> Bool {
        hasLoaded && loadedContentIdentity == identity
    }

    func isLoading(for identity: TVHomeContentIdentity) -> Bool {
        loadingContentIdentity == identity || (mainCatalogIsLoading && activeMainCatalogKey?.identity == identity)
    }

    func isLoaded(for key: TVHomeMainCatalogLoadKey) -> Bool {
        isLoaded(for: key.identity) && completedMainCatalogKey == key
    }

    func requestManualCatalogRefresh(profileID: String?) {
        manualCatalogRefreshProfileID = profileID
        manualCatalogRefreshGeneration &+= 1
    }

    func markManualCatalogRefreshHandled(_ generation: UInt) {
        guard generation <= manualCatalogRefreshGeneration else { return }
        handledManualCatalogRefreshGeneration = max(handledManualCatalogRefreshGeneration, generation)
    }

    @discardableResult
    func beginLoad(for identity: TVHomeContentIdentity) -> UInt {
        let previousProfileId = loadedContentIdentity?.profileId
            ?? loadingContentIdentity?.profileId
        if let previousProfileId, previousProfileId != identity.profileId {
            sections = []
            hero = nil
            lastFocusedCardID = nil
            loadedContentIdentity = nil
            loadedCatalogInputSignature = nil
            completedMainCatalogKey = nil
            mainCatalogErrorMessage = nil
            mainLoadingPlaceholders = []
        }

        loadGeneration &+= 1
        loadingContentIdentity = identity
        hasLoaded = false
        return loadGeneration
    }

    func isCurrentLoad(
        _ generation: UInt,
        for identity: TVHomeContentIdentity
    ) -> Bool {
        loadGeneration == generation && loadingContentIdentity == identity
    }

    func finishLoad(
        _ generation: UInt,
        for identity: TVHomeContentIdentity,
        catalogInputSignature: String? = nil
    ) {
        guard isCurrentLoad(generation, for: identity) else { return }
        loadedContentIdentity = identity
        loadingContentIdentity = nil
        hasLoaded = true
        lastLoadedAt = Date()
        loadedCatalogInputSignature = identity.collectionScope == nil ? catalogInputSignature : nil
        // Collection tabs reuse this store; only the main Home feeds the shelf.
        if identity.collectionScope == nil {
            writeTopShelfFeed()
        }
    }

    /// Mirrors the populated catalog rows on Home into the App Group for the
    /// Top Shelf, which shows the ones chosen in Settings (the first by
    /// default). Rows the shelf already covers (Continue Watching) and rows
    /// that aren't plain title lists are skipped.
    private func writeTopShelfFeed() {
        guard TopShelfFeedStore.isAvailable else { return }
        TopShelfConfigurationStore.setLabels(
            starring: L10n.string("details_cast", fallback: "Cast"),
            director: L10n.string("details_director", fallback: "Director"),
            featured: L10n.string("tvos_topshelf_featured", fallback: "Featured"))
        TopShelfFeedStore.writeCatalogRows(Self.topShelfCatalogRows(from: sections))
    }

    /// The shelf's copy of Home's catalog rows, in Home order.
    static func topShelfCatalogRows(from sections: [TVHomeSection]) -> [TopShelfFeedRow] {
        let skippedIds: Set<String> = [
            TVHomeSection.continueWatchingId,
            TVHomeSection.upcomingId,
            TVHomeSection.localTitlesId,
            TVHomeSection.jellyfinId,
        ]
        var seenIds = Set<String>()
        let rows = sections
            .filter {
                !skippedIds.contains($0.id) && $0.collectionFolders.isEmpty
                    && !$0.isLoadingPlaceholder && !$0.items.isEmpty
                    && seenIds.insert($0.id).inserted
            }
            .prefix(Self.topShelfCatalogRowLimit)
            .map { row in
                TopShelfFeedRow(
                    id: row.id,
                    title: row.title,
                    entries: row.items.prefix(15).map {
                        TopShelfEntry(meta: $0, subtitle: nil, progress: nil, action: .details, screen: .home)
                    })
            }
        return Array(rows)
    }

    /// Settings offers this many Home catalogs for the shelf.
    static let topShelfCatalogRowLimit = 30

    @MainActor
    func loadMainCatalog(
        for key: TVHomeMainCatalogLoadKey,
        forceReload: Bool,
        automaticallyRetry: Bool,
        forceEager: Bool = false
    ) async {
        guard !Task.isCancelled else { return }
        let useEagerLoading = key.isGridLayout || forceEager
        if let task = activeMainCatalogTask, activeMainCatalogKey == key {
            if !useEagerLoading || activeMainCatalogUsesEagerLoading {
                await task.value
                return
            }
        }
        if !forceReload, isLoaded(for: key) { return }

        activeMainCatalogTask?.cancel()
        cancelDeferredCatalogWork(clearState: true)
        mainCatalogRequestGeneration &+= 1
        let requestGeneration = mainCatalogRequestGeneration
        activeMainCatalogKey = key
        currentMainCatalogKey = key
        activeMainCatalogUsesEagerLoading = useEagerLoading
        currentMainCatalogUsesEagerLoading = useEagerLoading
        mainCatalogSections = []
        mainCollectionSections = []
        mainCatalogWasColdStart = false
        mainCatalogIsLoading = true
        mainCatalogErrorMessage = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.mainCatalogRequestGeneration == requestGeneration,
                   self.activeMainCatalogKey == key {
                    self.activeMainCatalogTask = nil
                    self.activeMainCatalogKey = nil
                    self.activeMainCatalogUsesEagerLoading = false
                    self.mainCatalogIsLoading = false
                }
            }
            await self.runMainCatalogLoad(
                key: key,
                requestGeneration: requestGeneration,
                automaticallyRetry: automaticallyRetry,
                useEagerLoading: useEagerLoading
            )
        }
        activeMainCatalogTask = task
        await task.value
    }

    @MainActor
    @discardableResult
    func refreshLoadedMainCatalogRows(
        for key: TVHomeMainCatalogLoadKey,
        protectedSectionIDs: Set<String>
    ) -> Bool {
        guard !mainCatalogIsLoading,
              currentMainCatalogKey == key,
              isLoaded(for: key),
              automaticRefreshKey != key else { return false }

        let candidates = sections.filter { section in
            guard Self.isNetworkCatalogPosition(section),
                  !section.isLoadingPlaceholder,
                  !section.items.isEmpty,
                  !section.isLoadingMore,
                  !protectedSectionIDs.contains(section.id),
                  activeDeferredRequestsByID[section.id] == nil,
                  !queuedDeferredIDs.contains(section.id),
                  !automaticRefreshQueuedIDs.contains(section.id) else { return false }
            if let lastFocusedCardID,
               lastFocusedCardID.hasPrefix(section.id + "\u{1}") { return false }
            return true
        }
        guard !candidates.isEmpty else { return false }

        automaticRefreshGeneration &+= 1
        automaticRefreshKey = key
        automaticRefreshProtectedIDs = protectedSectionIDs
        automaticRefreshDidPublish = false
        var seen = Set<String>()
        let uniqueCandidates = candidates.filter { seen.insert($0.id).inserted }
        automaticRefreshPendingIDs = Set(uniqueCandidates.map(\.id))
        automaticRefreshQueue = uniqueCandidates.map(\.id)
        automaticRefreshQueuedIDs = Set(uniqueCandidates.map(\.id))
        automaticRefreshSectionsByID = Dictionary(
            uniqueKeysWithValues: uniqueCandidates.map { ($0.id, $0) }
        )
        // Advance the TTL from dispatch so a slow provider failure is not
        // retried again on every return to Home.
        lastLoadedAt = Date()
        startDeferredCatalogWorkers()
        return true
    }

    @MainActor
    private func runMainCatalogLoad(
        key: TVHomeMainCatalogLoadKey,
        requestGeneration: UInt,
        automaticallyRetry: Bool,
        useEagerLoading: Bool
    ) async {
        let maximumAttempts = automaticallyRetry ? 3 : 1
        for attempt in 0..<maximumAttempts {
            guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration) else { return }
            await performMainCatalogAttempt(
                key: key,
                requestGeneration: requestGeneration,
                useEagerLoading: useEagerLoading
            )
            guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration) else { return }

            guard isLoaded(for: key) else {
                guard attempt < maximumAttempts - 1 else { return }
                do {
                    try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 1_000_000_000)
                } catch {
                    return
                }
                continue
            }

            guard automaticallyRetry, mainCatalogRepository.homeCatalogLoadWasPartial else { return }
            let failure = mainCatalogRepository.homeCatalogFailureSignature
            if let failure, Self.unimprovedHomeFailures.contains(failure) { return }
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch {
                return
            }
            guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration) else { return }
            await performMainCatalogAttempt(
                key: key,
                requestGeneration: requestGeneration,
                useEagerLoading: useEagerLoading
            )
            guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration) else { return }
            if let failure, mainCatalogRepository.homeCatalogFailureSignature == failure {
                Self.unimprovedHomeFailures.insert(failure)
            }
            return
        }
    }

    @MainActor
    private func performMainCatalogAttempt(
        key: TVHomeMainCatalogLoadKey,
        requestGeneration: UInt,
        useEagerLoading: Bool
    ) async {
        let identity = key.identity
        let generation = beginLoad(for: identity)
        mainCatalogIsLoading = true
        mainCatalogErrorMessage = nil
        deferredDiscoveryComplete = false
        hasSeenViewportCatalogs = false

        let collectionSections = await Task.detached {
            Self.loadCollectionSections()
        }.value
        let plexCollectionSections = PlexCollectionStore.shared.homeSections()
        guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
              isCurrentLoad(generation, for: identity) else { return }

        let homeVisibility = TVHomeCatalogOrder.homeVisibilityContext()
        let previouslyLoadedCatalogSections = sections.filter {
            !$0.isCollectionRow && !$0.isPlexCollectionRow && !$0.isLoadingPlaceholder
                && Self.isMainCatalogSectionFromEnabledSource($0, context: homeVisibility)
        }
        let isColdStart = previouslyLoadedCatalogSections.isEmpty
        mainCatalogSections = previouslyLoadedCatalogSections
        mainCollectionSections = collectionSections
        mainPlexCollectionSections = plexCollectionSections
        mainCatalogWasColdStart = isColdStart
        mainLoadingPlaceholders = Self.homeSkeletonSections(
            excluding: Set(previouslyLoadedCatalogSections.map(\.id))
                .union(collectionSections.map(\.id))
                .union(plexCollectionSections.map(\.id))
        )
        await publishMainHomeSectionsNowAsync(
            catalogSections: previouslyLoadedCatalogSections,
            collectionSections: collectionSections,
            plexCollectionSections: plexCollectionSections,
            resetFocusIfEmpty: isColdStart
        )
        guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
              isCurrentLoad(generation, for: identity) else { return }

        var receivedCatalogUpdate = false
        var receivedCatalogPublication = false
        do {
            var latestCatalogSections: [TVHomeSection] = []
            if useEagerLoading {
                for try await catalogs in mainCatalogRepository.homeCatalogsProgressively() {
                    try Task.checkCancellation()
                    guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                          isCurrentLoad(generation, for: identity) else { return }
                    receivedCatalogPublication = true
                    let catalogSections = await TVHomeView.makeHomeCatalogSections(
                        from: catalogs,
                        repository: mainCatalogRepository
                    )
                    try Task.checkCancellation()
                    guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                          isCurrentLoad(generation, for: identity) else { return }
                    latestCatalogSections = catalogSections
                    receivedCatalogUpdate = receivedCatalogUpdate || !catalogSections.isEmpty
                    guard !catalogSections.isEmpty else { continue }
                    let loadedIDs = Set(catalogSections.map(\.id))
                    let retainedPrevious = previouslyLoadedCatalogSections.filter { !loadedIDs.contains($0.id) }
                    mainCatalogSections = catalogSections + retainedPrevious

                    let hasPublishedCatalogContent = sections.contains {
                        !$0.isCollectionRow && !$0.isLoadingPlaceholder && !$0.items.isEmpty
                    }
                    if !hasPublishedCatalogContent || Date().timeIntervalSince(lastAdaptivePublicationAt) >= 0.45 {
                        pendingAdaptivePublicationTask?.cancel()
                        pendingAdaptivePublicationTask = nil
                        guard await waitForMainCatalogPublication(
                            key: key,
                            requestGeneration: requestGeneration,
                            loadGeneration: generation
                        ) else { return }
                        await publishMainHomeSectionsNowAsync(
                            catalogSections: mainCatalogSections,
                            collectionSections: collectionSections,
                            plexCollectionSections: mainPlexCollectionSections,
                            resetFocusIfEmpty: isColdStart
                        )
                        try Task.checkCancellation()
                        guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                              isCurrentLoad(generation, for: identity) else { return }
                    } else {
                        scheduleAdaptiveMainHomePublication(
                            key: key,
                            requestGeneration: requestGeneration,
                            loadGeneration: generation,
                            enqueueDeferredAfterCommit: false
                        )
                    }
                }
            } else {
                for try await update in mainCatalogRepository.homeCatalogsForViewport() {
                    try Task.checkCancellation()
                    guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                          isCurrentLoad(generation, for: identity) else { return }
                    receivedCatalogPublication = true
                    switch update {
                    case .catalogs(let catalogs):
                        hasSeenViewportCatalogs = true
                        let catalogSections = await TVHomeView.makeHomeCatalogSections(
                            from: catalogs,
                            repository: mainCatalogRepository
                        )
                        try Task.checkCancellation()
                        guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                              isCurrentLoad(generation, for: identity) else { return }
                        latestCatalogSections = catalogSections
                        receivedCatalogUpdate = receivedCatalogUpdate || !catalogSections.isEmpty
                        let loadedIDs = Set(catalogSections.map(\.id))
                        let retainedPrevious = previouslyLoadedCatalogSections.filter { !loadedIDs.contains($0.id) }
                        mainCatalogSections = catalogSections + retainedPrevious
                    case .addonRows(let rows):
                        receivedCatalogUpdate = receivedCatalogUpdate || !rows.isEmpty
                        acceptDeferredAddonRows(rows)
                    }
                    let hasPublishedCatalogContent = sections.contains {
                        !$0.isCollectionRow && !$0.isLoadingPlaceholder && !$0.items.isEmpty
                    }
                    if !hasPublishedCatalogContent || Date().timeIntervalSince(lastAdaptivePublicationAt) >= 0.45 {
                        pendingAdaptivePublicationTask?.cancel()
                        pendingAdaptivePublicationTask = nil
                        guard await waitForMainCatalogPublication(
                            key: key,
                            requestGeneration: requestGeneration,
                            loadGeneration: generation
                        ) else { return }
                        await publishCurrentMainHomeSectionsNowAsync()
                        try Task.checkCancellation()
                        guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                              isCurrentLoad(generation, for: identity) else { return }
                        enqueueInitialDeferredRowsFromPublishedOrder()
                    } else {
                        scheduleAdaptiveMainHomePublication(
                            key: key,
                            requestGeneration: requestGeneration,
                            loadGeneration: generation,
                            enqueueDeferredAfterCommit: true
                        )
                    }
                }
                try Task.checkCancellation()
                guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                      isCurrentLoad(generation, for: identity) else { return }
                pendingAdaptivePublicationTask?.cancel()
                pendingAdaptivePublicationTask = nil
                deferredDiscoveryComplete = true
                mainLoadingPlaceholders = []
                pruneUndiscoveredSnapshotPlaceholders()
                guard await waitForMainCatalogPublication(
                    key: key,
                    requestGeneration: requestGeneration,
                    loadGeneration: generation
                ) else { return }
                await publishCurrentMainHomeSectionsNowAsync()
                guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                      isCurrentLoad(generation, for: identity) else { return }
                enqueueInitialDeferredRowsFromPublishedOrder()
            }

            guard receivedCatalogPublication || !collectionSections.isEmpty || !plexCollectionSections.isEmpty else {
                throw URLError(.cannotLoadFromNetwork)
            }
            guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                  isCurrentLoad(generation, for: identity) else { return }
            pendingAdaptivePublicationTask?.cancel()
            pendingAdaptivePublicationTask = nil
            guard await waitForMainCatalogPublication(
                key: key,
                requestGeneration: requestGeneration,
                loadGeneration: generation
            ) else { return }

            mainLoadingPlaceholders = []
            if useEagerLoading {
                mainCatalogSections = receivedCatalogPublication ? latestCatalogSections : previouslyLoadedCatalogSections
                await publishMainHomeSectionsNowAsync(
                    catalogSections: mainCatalogSections,
                    collectionSections: collectionSections,
                    plexCollectionSections: mainPlexCollectionSections,
                    resetFocusIfEmpty: isColdStart
                )
            } else {
                await publishCurrentMainHomeSectionsNowAsync()
            }
            guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                  isCurrentLoad(generation, for: identity) else { return }
            if AniListSettings.isEnabled {
                AniListDiagnostics.noteHomeOnScreen(rows: sections.filter {
                    $0.addonId == AniListService.addonID && !$0.isLoadingPlaceholder && !$0.items.isEmpty
                }.count)
            }
            finishLoad(generation, for: identity, catalogInputSignature: key.catalogInputSignature)
            completedMainCatalogKey = key
            mainCatalogErrorMessage = nil
            mainCatalogIsLoading = false
        } catch is CancellationError {
            guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                  isCurrentLoad(generation, for: identity) else { return }
            cancelLoad(generation, for: identity)
            clearMainLoadingPlaceholders()
            mainCatalogIsLoading = false
        } catch {
            guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                  isCurrentLoad(generation, for: identity) else { return }
            clearMainLoadingPlaceholders()
            mainCatalogErrorMessage = error.localizedDescription
            if receivedCatalogUpdate || !collectionSections.isEmpty || !plexCollectionSections.isEmpty {
                finishLoad(generation, for: identity, catalogInputSignature: key.catalogInputSignature)
                completedMainCatalogKey = key
            } else {
                cancelLoad(generation, for: identity)
            }
            mainCatalogIsLoading = false
        }
    }

    @MainActor
    func prioritizeDeferredCatalogRow(sectionID: String) {
        guard !currentMainCatalogUsesEagerLoading,
              currentMainCatalogKey?.identity.collectionScope == nil else { return }
        rememberDeferredViewportDemand([sectionID], prioritizeFirst: true)
        enqueueDeferredCatalogRows([sectionID], prioritizeFirst: true)
    }

    @MainActor
    func enqueueDeferredCatalogRows(aroundSectionID sectionID: String, orderedSectionIDs: [String]) {
        guard !currentMainCatalogUsesEagerLoading,
              currentMainCatalogKey?.identity.collectionScope == nil,
              let index = orderedSectionIDs.firstIndex(of: sectionID) else { return }

        var candidates = [sectionID]
        for offset in 1...2 {
            let nextIndex = index + offset
            if orderedSectionIDs.indices.contains(nextIndex) {
                candidates.append(orderedSectionIDs[nextIndex])
            }
        }
        let previousIndex = index - 1
        if orderedSectionIDs.indices.contains(previousIndex) {
            candidates.append(orderedSectionIDs[previousIndex])
        }
        rememberDeferredViewportDemand(candidates, prioritizeFirst: true)
        enqueueDeferredCatalogRows(candidates, prioritizeFirst: true)
    }

    @MainActor
    private func acceptDeferredAddonRows(_ rows: [TVHomeSection]) {
        var nextOrder: [String] = []
        var seen = Set<String>()
        for row in rows where Self.isEligibleDeferredCatalogRow(row) {
            guard !deferredFailedIDs.contains(row.id) else { continue }
            if seen.insert(row.id).inserted {
                nextOrder.append(row.id)
            }
            deferredAddonRowsByID[row.id] = row
        }
        for existingID in deferredAddonRowOrder where !deferredFailedIDs.contains(existingID) && deferredAddonRowsByID[existingID] != nil {
            if seen.insert(existingID).inserted {
                nextOrder.append(existingID)
            }
        }
        deferredAddonRowOrder = nextOrder
        let pendingViewportRows = deferredViewportWantedOrder.filter { deferredAddonRowsByID[$0] != nil }
        enqueueDeferredCatalogRows(pendingViewportRows, prioritizeFirst: true)
    }

    @MainActor
    private func rememberDeferredViewportDemand(_ ids: [String], prioritizeFirst: Bool) {
        let newIDs = ids.filter { deferredViewportWantedIDs.insert($0).inserted }
        guard !newIDs.isEmpty else { return }
        if prioritizeFirst {
            deferredViewportWantedOrder.insert(contentsOf: newIDs, at: 0)
        } else {
            deferredViewportWantedOrder.append(contentsOf: newIDs)
        }
    }

    @MainActor
    private func enqueueInitialDeferredRowsFromPublishedOrder() {
        guard hasSeenViewportCatalogs || deferredDiscoveryComplete else { return }
        var initialRows: [String] = []
        var eligiblePosition = 0
        for section in sections where Self.isNetworkCatalogPosition(section) {
            guard eligiblePosition < Self.initialDeferredCatalogRequestCount else { break }
            eligiblePosition += 1
            guard deferredAddonRowsByID[section.id] != nil,
                  !initialDeferredIDs.contains(section.id) else { continue }
            initialDeferredIDs.insert(section.id)
            initialRows.append(section.id)
        }
        enqueueDeferredCatalogRows(initialRows, prioritizeFirst: false)
    }

    @MainActor
    private func enqueueDeferredCatalogRows(_ ids: [String], prioritizeFirst: Bool) {
        guard !currentMainCatalogUsesEagerLoading else { return }
        var candidates: [String] = []
        for id in ids {
            guard deferredAddonRowsByID[id] != nil,
                  deferredReadyRowsByID[id] == nil,
                  !deferredFailedIDs.contains(id),
                  activeDeferredRequestsByID[id] == nil else { continue }
            if queuedDeferredIDs.contains(id) {
                if prioritizeFirst {
                    deferredQueue.removeAll { $0 == id }
                    deferredQueue.insert(id, at: 0)
                }
                continue
            }
            candidates.append(id)
        }
        guard !candidates.isEmpty else {
            if prioritizeFirst { startDeferredCatalogWorkers() }
            return
        }
        if prioritizeFirst {
            deferredQueue.insert(contentsOf: candidates, at: 0)
        } else {
            deferredQueue.append(contentsOf: candidates)
        }
        queuedDeferredIDs.formUnion(candidates)
        startDeferredCatalogWorkers()
    }

    private static func isNetworkCatalogPosition(_ section: TVHomeSection) -> Bool {
        !section.isCollectionRow
            && section.id != TVHomeSection.continueWatchingId
            && section.id != TVHomeSection.upcomingId
            && section.id != TVHomeSection.calendarTodayId
            && section.contentType != nil
            && section.catalogId != nil
    }

    @MainActor
    private func startDeferredCatalogWorkers() {
        guard let key = currentMainCatalogKey,
              key.identity.collectionScope == nil else { return }

        while activeDeferredRequestsByID.count < Self.maximumConcurrentDeferredCatalogRequests {
            let viewportIndex = currentMainCatalogUsesEagerLoading ? nil : deferredQueue.firstIndex { id in
                guard let section = deferredAddonRowsByID[id] else { return false }
                return activeDeferredHosts[Self.deferredHost(for: section)] == nil
            }
            let queueIndex = viewportIndex ?? automaticRefreshQueue.firstIndex { id in
                guard let section = automaticRefreshSectionsByID[id] else { return false }
                return activeDeferredHosts[Self.deferredHost(for: section)] == nil
            }
            guard let queueIndex else { return }

            let sectionID: String
            let section: TVHomeSection
            let purpose: DeferredCatalogRequestPurpose
            if let viewportIndex {
                sectionID = deferredQueue.remove(at: viewportIndex)
                queuedDeferredIDs.remove(sectionID)
                guard let viewportSection = deferredAddonRowsByID[sectionID] else { continue }
                section = viewportSection
                purpose = .viewport
            } else {
                sectionID = automaticRefreshQueue.remove(at: queueIndex)
                automaticRefreshQueuedIDs.remove(sectionID)
                guard let refreshSection = automaticRefreshSectionsByID[sectionID] else { continue }
                section = refreshSection
                purpose = .automaticRefresh(generation: automaticRefreshGeneration)
            }
            let host = Self.deferredHost(for: section)
            let token = UUID()
            let request = DeferredCatalogRequest(section: section, host: host, token: token, purpose: purpose)
            let requestGeneration = mainCatalogRequestGeneration
            activeDeferredRequestsByID[sectionID] = request
            activeDeferredHosts[host] = token

            let repo = mainCatalogRepository
            let previous = mainCatalogSections.first(where: { $0.id == sectionID })
                ?? sections.first(where: { $0.id == sectionID })
            let previousPosterShape = section.posterShape
                ?? previous?.posterShape
                ?? previous.flatMap { $0.tileShape == .poster ? nil : $0.tileShape.rawValue }

            let task = Task.detached { [weak self] in
                let result = await Self.prepareDeferredCatalogRow(
                    request: request,
                    repository: repo,
                    previousPosterShape: previousPosterShape
                )
                await self?.finishDeferredCatalogWorker(
                    result: result,
                    request: request,
                    key: key,
                    requestGeneration: requestGeneration,
                    sectionID: sectionID,
                    host: host,
                    token: token
                )
            }
            activeDeferredTasksByID[sectionID] = task
        }
    }

    private static func prepareDeferredCatalogRow(
        request: DeferredCatalogRequest,
        repository: CatalogRepository,
        previousPosterShape: String?
    ) async -> DeferredCatalogPreparationResult {
        let section = request.section
        guard isNetworkCatalogPosition(section),
              let contentType = section.contentType,
              let catalogId = section.catalogId else { return .failure }
        do {
            let page = try await repository.browseCatalog(
                addonId: section.addonId,
                manifestURL: section.manifestURL,
                contentType: contentType,
                catalogId: catalogId,
                skip: 0,
                genre: section.catalogGenre
            )
            guard !page.items.isEmpty else {
                return .empty
            }
            guard isEligibleDeferredCatalogRow(section) else { return .failure }
            let posterShape = section.posterShape ?? previousPosterShape
            let preparedSection = TVHomeSection(
                id: section.id,
                title: section.title,
                items: page.items,
                contentType: contentType,
                catalogId: catalogId,
                addonId: section.addonId,
                addonName: section.addonName,
                catalogGenre: section.catalogGenre,
                manifestURL: section.manifestURL,
                manifestShowInHome: section.manifestShowInHome,
                posterShape: posterShape,
                nextSkip: page.nextSkip ?? page.items.count,
                hasMore: page.hasMore
            )
            return .success(page: page, section: preparedSection)
        } catch {
            return .failure
        }
    }

    @MainActor
    private func finishDeferredCatalogWorker(
        result: DeferredCatalogPreparationResult,
        request: DeferredCatalogRequest,
        key: TVHomeMainCatalogLoadKey,
        requestGeneration: UInt,
        sectionID: String,
        host: String,
        token: UUID
    ) async {
        await applyDeferredCatalogResult(
            result,
            for: request,
            key: key,
            requestGeneration: requestGeneration
        )
        finishDeferredCatalogRequest(sectionID: sectionID, host: host, token: token)
    }

    @MainActor
    private func applyDeferredCatalogResult(
        _ result: DeferredCatalogPreparationResult,
        for request: DeferredCatalogRequest,
        key: TVHomeMainCatalogLoadKey,
        requestGeneration: UInt
    ) async {
        guard isCurrentDeferredCatalogRequest(
            key: key,
            requestGeneration: requestGeneration,
            purpose: request.purpose
        ), activeDeferredRequestsByID[request.section.id]?.token == request.token else { return }

        guard await waitForDeferredCatalogRequest(
            request,
            key: key,
            requestGeneration: requestGeneration
        ) else { return }

        switch result {
        case .empty, .failure:
            switch request.purpose {
            case .viewport:
                failDeferredCatalogRow(request.section.id)
            case .automaticRefresh:
                break
            }
        case .success(let page, let preparedSection):
            switch request.purpose {
            case .viewport:
                deferredReadyRowsByID[request.section.id] = preparedSection
                mainLoadingPlaceholders.removeAll { $0.id == request.section.id }
                let isImmediate = sections.allSatisfy(\.isLoadingPlaceholder) || deferredViewportWantedIDs.contains(request.section.id)
                scheduleDeferredPublication(immediate: isImmediate)
            case .automaticRefresh(let generation):
                guard automaticRefreshKey == key, automaticRefreshGeneration == generation else { return }
                if applyAutomaticRefreshPage(
                    page,
                    to: request.section,
                    protectedSectionIDs: automaticRefreshProtectedIDs
                ) {
                    automaticRefreshDidPublish = true
                    scheduleDeferredPublication(immediate: false)
                }
            }
        }
    }

    @MainActor
    private func scheduleDeferredPublication(immediate: Bool = false) {
        if immediate {
            pendingDeferredPublicationTask?.cancel()
            pendingDeferredPublicationTask = nil
            publishCurrentMainHomeSectionsOffMain()
            return
        }
        guard pendingDeferredPublicationTask == nil else { return }
        let delayNanoseconds = Self.adaptiveBatchDelayNanoseconds(
            catalogSectionCount: mainCatalogSections.count,
            pendingDeferredReadyCount: deferredReadyRowsByID.count
        )
        pendingDeferredPublicationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            while self.suspendMainHomePublicationForFastScrolling {
                do {
                    try await Task.sleep(nanoseconds: 80_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
            }
            self.pendingDeferredPublicationTask = nil
            self.publishCurrentMainHomeSectionsOffMain()
        }
    }

    @MainActor
    private func waitForDeferredCatalogRequest(
        _ request: DeferredCatalogRequest,
        key: TVHomeMainCatalogLoadKey,
        requestGeneration: UInt
    ) async -> Bool {
        while suspendMainHomePublicationForFastScrolling {
            do {
                try await Task.sleep(nanoseconds: 80_000_000)
            } catch {
                return false
            }
            guard isCurrentDeferredCatalogRequest(
                key: key,
                requestGeneration: requestGeneration,
                purpose: request.purpose
            ), activeDeferredRequestsByID[request.section.id]?.token == request.token else { return false }
        }
        return isCurrentDeferredCatalogRequest(
            key: key,
            requestGeneration: requestGeneration,
            purpose: request.purpose
        ) && activeDeferredRequestsByID[request.section.id]?.token == request.token
    }

    static func automaticRefreshItemsMatchPrefix(
        current: [NuvioMeta],
        fresh: [NuvioMeta]
    ) -> Bool {
        guard fresh.count <= current.count else { return false }
        return zip(current.prefix(fresh.count), fresh).allSatisfy { cur, fr in
            guard cur.homeTitleIdentity == fr.homeTitleIdentity else { return false }
            if let freshPoster = fr.posterUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
               !freshPoster.isEmpty,
               freshPoster != cur.posterUrl?.trimmingCharacters(in: .whitespacesAndNewlines) {
                return false
            }
            if let freshLandscape = fr.landscapePosterUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
               !freshLandscape.isEmpty,
               freshLandscape != cur.landscapePosterUrl?.trimmingCharacters(in: .whitespacesAndNewlines) {
                return false
            }
            return true
        }
    }

    @MainActor
    private func applyAutomaticRefreshPage(
        _ page: CatalogPage,
        to requestedSection: TVHomeSection,
        protectedSectionIDs: Set<String>
    ) -> Bool {
        let sectionID = requestedSection.id
        guard !protectedSectionIDs.contains(sectionID),
              let index = sections.firstIndex(where: { $0.id == sectionID }) else { return false }
        let current = sections[index]
        guard !current.isLoadingPlaceholder,
              !current.items.isEmpty,
              !current.isLoadingMore,
              !protectedSectionIDs.contains(sectionID) else { return false }
        if let lastFocusedCardID,
           lastFocusedCardID.hasPrefix(sectionID + "\u{1}") { return false }

        let freshItems = TVHomeCardIdentity.uniqueTitles(page.items)
        guard !freshItems.isEmpty else { return false }
        let currentIDs = current.items.map(\.homeTitleIdentity)
        let freshIDs = freshItems.map(\.homeTitleIdentity)
        let requestIDs = requestedSection.items.map(\.homeTitleIdentity)
        let changedSinceRequest = currentIDs != requestIDs || current.nextSkip != requestedSection.nextSkip
        if Self.automaticRefreshItemsMatchPrefix(current: current.items, fresh: freshItems) {
            return false
        }

        var refreshed = current
        let existingShape = current.tileShape
        let currentIDSet = Set(currentIDs)
        if let oldHead = currentIDs.first,
           let overlapIndex = freshIDs.firstIndex(of: oldHead),
           overlapIndex > 0,
           Self.automaticRefreshItemsMatchPrefix(
               current: Array(current.items.prefix(freshItems.count - overlapIndex)),
               fresh: Array(freshItems.dropFirst(overlapIndex))
           ),
           Set(freshIDs.prefix(overlapIndex)).isDisjoint(with: currentIDSet) {
            let additions = Array(freshItems.prefix(overlapIndex))
            refreshed.items = additions + current.items
            refreshed.pendingItems = current.pendingItems
            refreshed.nextSkip = (current.nextSkip ?? current.items.count) + additions.count
            refreshed.hasMore = current.hasMore || page.hasMore
        } else {
            guard !changedSinceRequest else { return false }
            refreshed.items = freshItems
            refreshed.pendingItems = []
            refreshed.nextSkip = page.nextSkip ?? freshItems.count
            refreshed.hasMore = page.hasMore
        }
        if current.posterShape == nil, refreshed.tileShape != existingShape {
            refreshed.posterShape = existingShape.rawValue
        }

        sections[index] = refreshed
        if let baseIndex = mainCatalogSections.firstIndex(where: { $0.id == sectionID }) {
            mainCatalogSections[baseIndex] = refreshed
        }
        if deferredReadyRowsByID[sectionID] != nil {
            deferredReadyRowsByID[sectionID] = refreshed
        }
        return true
    }

    @MainActor
    private func failDeferredCatalogRow(_ sectionID: String) {
        deferredFailedIDs.insert(sectionID)
        deferredAddonRowsByID.removeValue(forKey: sectionID)
        deferredAddonRowOrder.removeAll { $0 == sectionID }
        deferredQueue.removeAll { $0 == sectionID }
        queuedDeferredIDs.remove(sectionID)
        mainLoadingPlaceholders.removeAll { $0.id == sectionID }
        scheduleDeferredPublication(immediate: deferredViewportWantedIDs.contains(sectionID))
    }

    @MainActor
    private func finishDeferredCatalogRequest(sectionID: String, host: String, token: UUID) {
        guard let request = activeDeferredRequestsByID[sectionID],
              request.token == token else { return }
        activeDeferredRequestsByID[sectionID] = nil
        activeDeferredTasksByID[sectionID] = nil
        if activeDeferredHosts[host] == token { activeDeferredHosts[host] = nil }
        if case .automaticRefresh(let generation) = request.purpose,
           generation == automaticRefreshGeneration,
           automaticRefreshKey == currentMainCatalogKey {
            automaticRefreshPendingIDs.remove(sectionID)
            automaticRefreshSectionsByID.removeValue(forKey: sectionID)
            if automaticRefreshPendingIDs.isEmpty {
                automaticRefreshKey = nil
                automaticRefreshProtectedIDs = []
                automaticRefreshQueue.removeAll()
                automaticRefreshQueuedIDs.removeAll()
                if automaticRefreshDidPublish { writeTopShelfFeed() }
                automaticRefreshDidPublish = false
            }
        }
        startDeferredCatalogWorkers()
    }

    @MainActor
    private func isCurrentDeferredCatalogRequest(
        key: TVHomeMainCatalogLoadKey,
        requestGeneration: UInt,
        purpose: DeferredCatalogRequestPurpose
    ) -> Bool {
        guard !Task.isCancelled,
              currentMainCatalogKey == key,
              mainCatalogRequestGeneration == requestGeneration else { return false }
        switch purpose {
        case .viewport:
            return !currentMainCatalogUsesEagerLoading
        case .automaticRefresh(let generation):
            return automaticRefreshKey == key && automaticRefreshGeneration == generation
        }
    }

    @MainActor
    private func waitForMainCatalogPublication(
        key: TVHomeMainCatalogLoadKey,
        requestGeneration: UInt,
        loadGeneration: UInt
    ) async -> Bool {
        while suspendMainHomePublicationForFastScrolling {
            do {
                try await Task.sleep(nanoseconds: 80_000_000)
            } catch {
                return false
            }
            guard isCurrentMainCatalogRequest(key: key, requestGeneration: requestGeneration),
                  isCurrentLoad(loadGeneration, for: key.identity) else { return false }
        }
        return true
    }

    @MainActor
    private func pruneUndiscoveredSnapshotPlaceholders() {
        let resolvedIDs = Set(mainCatalogSections.map(\.id)).union(deferredAddonRowsByID.keys)
        mainLoadingPlaceholders.removeAll { !resolvedIDs.contains($0.id) }
    }

    @MainActor
    private func cancelDeferredCatalogWork(clearState: Bool) {
        pendingDeferredPublicationTask?.cancel()
        pendingDeferredPublicationTask = nil
        pendingAdaptivePublicationTask?.cancel()
        pendingAdaptivePublicationTask = nil
        pendingMainPublicationTask?.cancel()
        pendingMainPublicationTask = nil
        mainPublicationGeneration &+= 1
        activeDeferredTasksByID.values.forEach { $0.cancel() }
        activeDeferredTasksByID.removeAll()
        activeDeferredRequestsByID.removeAll()
        activeDeferredHosts.removeAll()
        deferredQueue.removeAll()
        queuedDeferredIDs.removeAll()
        automaticRefreshQueue.removeAll()
        automaticRefreshQueuedIDs.removeAll()
        automaticRefreshSectionsByID.removeAll()
        automaticRefreshPendingIDs.removeAll()
        automaticRefreshKey = nil
        automaticRefreshProtectedIDs = []
        automaticRefreshGeneration &+= 1
        automaticRefreshDidPublish = false
        if clearState {
            deferredAddonRowsByID.removeAll()
            deferredAddonRowOrder.removeAll()
            deferredReadyRowsByID.removeAll()
            deferredFailedIDs.removeAll()
            initialDeferredIDs.removeAll()
            deferredViewportWantedOrder.removeAll()
            deferredViewportWantedIDs.removeAll()
            deferredDiscoveryComplete = false
            hasSeenViewportCatalogs = false
        }
    }

    private static func isEligibleDeferredCatalogRow(_ section: TVHomeSection) -> Bool {
        guard !section.isCollectionRow,
              section.id != TVHomeSection.continueWatchingId,
              section.id != TVHomeSection.upcomingId,
              section.id != TVHomeSection.calendarTodayId,
              let addonId = section.addonId, !addonId.isEmpty,
              let manifestURL = section.manifestURL, URL(string: manifestURL)?.host != nil,
              let contentType = section.contentType, !contentType.isEmpty,
              let catalogId = section.catalogId, !catalogId.isEmpty else { return false }
        return true
    }

    private static func deferredHost(for section: TVHomeSection) -> String {
        if let manifestURL = section.manifestURL,
           let host = URL(string: manifestURL)?.host?.lowercased(),
           !host.isEmpty {
            return host
        }
        return section.manifestURL?.lowercased()
            ?? section.addonId?.lowercased()
            ?? "builtin-catalogs"
    }

    @MainActor
    private func isCurrentMainCatalogRequest(
        key: TVHomeMainCatalogLoadKey,
        requestGeneration: UInt
    ) -> Bool {
        !Task.isCancelled
            && mainCatalogRequestGeneration == requestGeneration
            && activeMainCatalogKey == key
    }

    @MainActor
    private func clearMainLoadingPlaceholders() {
        pendingAdaptivePublicationTask?.cancel()
        pendingAdaptivePublicationTask = nil
        mainLoadingPlaceholders = []
        if currentMainCatalogUsesEagerLoading {
            guard sections.contains(where: \.isLoadingPlaceholder) else { return }
            sections = sections.filter { !$0.isLoadingPlaceholder }
            return
        }
        deferredDiscoveryComplete = true
        pruneUndiscoveredSnapshotPlaceholders()
        publishCurrentMainHomeSectionsOffMain()
    }

    static func adaptiveBatchDelayNanoseconds(
        catalogSectionCount: Int,
        pendingDeferredReadyCount: Int
    ) -> UInt64 {
        (catalogSectionCount + pendingDeferredReadyCount) >= 8 ? 180_000_000 : 120_000_000
    }

    nonisolated static func composeMainHomePublication(
        catalogSections: [TVHomeSection],
        collectionSections: [TVHomeSection],
        plexCollectionSections: [TVHomeSection] = [],
        aiInput: AIHomeCatalogStore.SectionsSnapshotInput?,
        deferredAddonRowOrder: [String],
        deferredAddonRowsByID: [String: TVHomeSection],
        deferredReadyRowsByID: [String: TVHomeSection],
        mainLoadingPlaceholders: [TVHomeSection],
        currentSections: [TVHomeSection],
        needsSnapshotRows: Bool = true
    ) -> MainHomePublicationResult {
        let pinned = collectionSections.filter(\.isPinnedCollection)
        let unpinned = collectionSections.filter { !$0.isPinnedCollection }
        let aiSections = AIHomeCatalogStore.sections(from: aiInput)
        let catalogRows = mergeDeferredRows(
            into: catalogSections,
            order: deferredAddonRowOrder,
            descriptorsByID: deferredAddonRowsByID,
            readyByID: deferredReadyRowsByID
        )
        let composed = aiSections + orderedMainHomeSections(pinned + catalogRows + unpinned + plexCollectionSections)
        let published = Set(composed.map(\.id))
        let skeletons = mainLoadingPlaceholders.filter { !published.contains($0.id) }
        guard !composed.isEmpty || !skeletons.isEmpty else {
            return MainHomePublicationResult(
                visibleSections: [],
                snapshotRows: nil,
                hero: nil,
                unchanged: false,
                wasEmpty: currentSections.allSatisfy(\.isLoadingPlaceholder),
                isEmptyResult: true
            )
        }

        let visible = skeletons.isEmpty ? composed : orderedMainHomeSections(composed + skeletons)
        let wasEmpty = currentSections.allSatisfy(\.isLoadingPlaceholder)
        let unchanged = currentSections.count == visible.count && zip(currentSections, visible).allSatisfy { old, new in
            old.id == new.id
                && old.title == new.title
                && old.items.count == new.items.count
                && old.isLoadingPlaceholder == new.isLoadingPlaceholder
                && zip(old.items, new.items).allSatisfy { $0.id == $1.id }
                && old.collectionFolders.count == new.collectionFolders.count
        }
        let snapshotRows = (!unchanged && needsSnapshotRows) ? TVHomeCatalogOrder.makeSnapshotRows(from: composed) : nil
        let candidateHero = composed.lazy.compactMap { $0.items.first }.first
        return MainHomePublicationResult(
            visibleSections: visible,
            snapshotRows: snapshotRows,
            hero: candidateHero,
            unchanged: unchanged,
            wasEmpty: wasEmpty,
            isEmptyResult: false
        )
    }

    @MainActor
    private func commitMainHomePublication(
        _ result: MainHomePublicationResult,
        resetFocusIfEmpty: Bool,
        snapshotProfileID: String?
    ) {
        if result.isEmptyResult {
            sections = []
            hero = nil
            mainHomePublicationNeedsFocusSeed = false
            mainHomePublicationRevision &+= 1
            lastAdaptivePublicationAt = Date()
            return
        }
        if !result.unchanged {
            sections = result.visibleSections
            if let snapshotRows = result.snapshotRows {
                TVHomeCatalogOrder.schedulePrecomputedSnapshotWrite(snapshotRows, profileID: snapshotProfileID)
            }
        }
        if let newHero = result.hero, hero?.id != newHero.id {
            hero = newHero
        }
        mainHomePublicationNeedsFocusSeed = result.wasEmpty && resetFocusIfEmpty
        mainHomePublicationRevision &+= 1
        lastAdaptivePublicationAt = Date()
    }

    @MainActor
    private func publishMainHomeSectionsNowAsync(
        catalogSections: [TVHomeSection],
        collectionSections: [TVHomeSection],
        plexCollectionSections: [TVHomeSection] = [],
        resetFocusIfEmpty: Bool
    ) async {
        pendingDeferredPublicationTask?.cancel()
        pendingDeferredPublicationTask = nil
        pendingMainPublicationTask?.cancel()
        pendingMainPublicationTask = nil
        mainPublicationGeneration &+= 1
        let generation = mainPublicationGeneration

        let aiInput = AIHomeCatalogStore.shared.sectionsSnapshotInput()
        let deferredOrder = deferredAddonRowOrder
        let deferredDescriptors = deferredAddonRowsByID
        let deferredReady = deferredReadyRowsByID
        let placeholders = mainLoadingPlaceholders
        let currentSections = sections
        let snapshotProfileID = ProfileSettings.activeProfileID

        let task = Task.detached(priority: .userInitiated) {
            Self.composeMainHomePublication(
                catalogSections: catalogSections,
                collectionSections: collectionSections,
                plexCollectionSections: plexCollectionSections,
                aiInput: aiInput,
                deferredAddonRowOrder: deferredOrder,
                deferredAddonRowsByID: deferredDescriptors,
                deferredReadyRowsByID: deferredReady,
                mainLoadingPlaceholders: placeholders,
                currentSections: currentSections
            )
        }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled, mainPublicationGeneration == generation else { return }
        commitMainHomePublication(
            result,
            resetFocusIfEmpty: resetFocusIfEmpty,
            snapshotProfileID: snapshotProfileID
        )
    }

    @MainActor
    private func publishCurrentMainHomeSectionsNowAsync() async {
        await publishMainHomeSectionsNowAsync(
            catalogSections: mainCatalogSections,
            collectionSections: mainCollectionSections,
            plexCollectionSections: mainPlexCollectionSections,
            resetFocusIfEmpty: mainCatalogWasColdStart
        )
    }

    @MainActor
    private func publishCurrentMainHomeSectionsOffMain(enqueueDeferredAfterCommit: Bool = false) {
        pendingDeferredPublicationTask?.cancel()
        pendingDeferredPublicationTask = nil
        pendingMainPublicationTask?.cancel()
        mainPublicationGeneration &+= 1
        let generation = mainPublicationGeneration

        let catalogSections = mainCatalogSections
        let collectionSections = mainCollectionSections
        let plexCollectionSections = mainPlexCollectionSections
        let resetFocusIfEmpty = mainCatalogWasColdStart
        let expectedCatalogKey = currentMainCatalogKey
        let aiInput = AIHomeCatalogStore.shared.sectionsSnapshotInput()
        let deferredOrder = deferredAddonRowOrder
        let deferredDescriptors = deferredAddonRowsByID
        let deferredReady = deferredReadyRowsByID
        let placeholders = mainLoadingPlaceholders
        let currentSections = sections
        let snapshotProfileID = ProfileSettings.activeProfileID

        pendingMainPublicationTask = Task.detached(priority: .userInitiated) {
            let result = Self.composeMainHomePublication(
                catalogSections: catalogSections,
                collectionSections: collectionSections,
                plexCollectionSections: plexCollectionSections,
                aiInput: aiInput,
                deferredAddonRowOrder: deferredOrder,
                deferredAddonRowsByID: deferredDescriptors,
                deferredReadyRowsByID: deferredReady,
                mainLoadingPlaceholders: placeholders,
                currentSections: currentSections
            )
            await MainActor.run {
                guard !Task.isCancelled,
                      self.mainPublicationGeneration == generation,
                      self.currentMainCatalogKey == expectedCatalogKey else { return }
                self.pendingMainPublicationTask = nil
                self.commitMainHomePublication(
                    result,
                    resetFocusIfEmpty: resetFocusIfEmpty,
                    snapshotProfileID: snapshotProfileID
                )
                if enqueueDeferredAfterCommit {
                    self.enqueueInitialDeferredRowsFromPublishedOrder()
                }
            }
        }
    }

    @MainActor
    private func scheduleAdaptiveMainHomePublication(
        key: TVHomeMainCatalogLoadKey,
        requestGeneration: UInt,
        loadGeneration: UInt,
        enqueueDeferredAfterCommit: Bool
    ) {
        guard pendingAdaptivePublicationTask == nil else { return }
        let delayNanoseconds = Self.adaptiveBatchDelayNanoseconds(
            catalogSectionCount: mainCatalogSections.count,
            pendingDeferredReadyCount: deferredReadyRowsByID.count
        )
        pendingAdaptivePublicationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.pendingAdaptivePublicationTask = nil
            guard await self.waitForMainCatalogPublication(
                key: key,
                requestGeneration: requestGeneration,
                loadGeneration: loadGeneration
            ) else { return }
            self.publishCurrentMainHomeSectionsOffMain(enqueueDeferredAfterCommit: enqueueDeferredAfterCommit)
        }
    }

    nonisolated private static func mergeDeferredRows(
        into catalogSections: [TVHomeSection],
        order deferredAddonRowOrder: [String],
        descriptorsByID deferredAddonRowsByID: [String: TVHomeSection],
        readyByID deferredReadyRowsByID: [String: TVHomeSection]
    ) -> [TVHomeSection] {
        var rows = catalogSections
        for id in deferredAddonRowOrder {
            guard let descriptor = deferredAddonRowsByID[id] else { continue }
            let replacement = deferredReadyRowsByID[id] ?? descriptor
            if let existingIndex = rows.firstIndex(where: { $0.id == id }) {
                let existing = rows[existingIndex]
                if let ready = deferredReadyRowsByID[id] {
                    rows[existingIndex] = ready
                } else if existing.items.isEmpty {
                    rows[existingIndex] = descriptor
                }
            } else {
                rows.append(replacement)
            }
        }
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id).inserted }
    }

    nonisolated private static func orderedMainHomeSections(_ sections: [TVHomeSection]) -> [TVHomeSection] {
        TVHomeCatalogOrder.applyKeepingPinnedCollectionsFirst(to: sections)
    }

    private static func isMainCatalogSectionFromEnabledSource(
        _ section: TVHomeSection,
        context: TVHomeCatalogOrder.HomeVisibilityContext
    ) -> Bool {
        TVHomeCatalogOrder.isRowEnabled(homeCatalogSnapshotRow(for: section), context: context)
    }

    private static func homeCatalogSnapshotRow(for section: TVHomeSection) -> TVHomeCatalogOrder.SnapshotRow {
        TVHomeCatalogOrder.SnapshotRow(
            id: section.id,
            title: section.title,
            addonName: section.addonName,
            addonId: section.addonId,
            contentType: section.contentType,
            catalogId: section.catalogId,
            manifestURL: section.manifestURL,
            manifestShowInHome: section.manifestShowInHome,
            settingsKey: section.catalogSettingsKey,
            posterShape: section.posterShape
        )
    }

    private static func homeSkeletonSections(excluding published: Set<String>) -> [TVHomeSection] {
        let visibility = TVHomeCatalogOrder.homeVisibilityContext()
        return TVHomeCatalogOrder.snapshotRows().compactMap { row in
            guard !published.contains(row.id),
                  !row.id.hasPrefix(TVHomeSection.collectionIdPrefix),
                  !row.id.hasPrefix(TVHomeSection.plexCollectionIdPrefix),
                  row.id != TVHomeSection.continueWatchingId,
                  row.id != TVHomeSection.upcomingId,
                  CinemetaCatalogRepository.isCinemetaEnabled
                    || !(row.settingsKey?.hasPrefix("\(CinemetaCatalogRepository.cinemetaAddonId)_") ?? false),
                  TVHomeCatalogOrder.isRowEnabled(row, context: visibility) else { return nil }
            return TVHomeSection(
                id: row.id,
                title: row.title,
                items: [],
                contentType: row.contentType,
                catalogId: row.catalogId,
                addonId: row.addonId,
                addonName: row.addonName,
                manifestURL: row.manifestURL,
                manifestShowInHome: row.manifestShowInHome,
                posterShape: row.posterShape,
                isLoadingPlaceholder: true
            )
        }
    }

    nonisolated static func loadCollectionSections() -> [TVHomeSection] {
        let disabledCollectionIDs = TVHomeCatalogOrder.disabledCollectionIds()
        return CollectionsStore.collections().compactMap { collection in
            guard !disabledCollectionIDs.contains(collection.id), !collection.folders.isEmpty else { return nil }
            let folders = collection.folders.map { folder in
                TVCollectionFolderItem(
                    collectionId: collection.id,
                    folder: folder,
                    sources: folder.resolvedSources,
                    viewMode: collection.viewMode,
                    showAllTab: collection.showAllTab,
                    showFocusedHero: collection.showFocusedHero
                )
            }
            return TVHomeSection(
                id: "\(TVHomeSection.collectionIdPrefix)\(collection.id)",
                title: collection.title,
                items: [],
                isPinnedCollection: collection.pinToTop,
                collectionFolders: folders
            )
        }
    }

    @MainActor
    func refreshPlexCollectionSections() {
        guard currentMainCatalogKey?.identity.collectionScope == nil else { return }
        let fresh = PlexCollectionStore.shared.homeSections()
        mainPlexCollectionSections = fresh
        guard hasLoaded || !sections.isEmpty || !fresh.isEmpty else { return }
        let nonPlex = sections.filter { !$0.isPlexCollectionRow }
        let ai = nonPlex.filter { AIHomeCatalogs.isSectionID($0.id) }
        let rest = nonPlex.filter { !AIHomeCatalogs.isSectionID($0.id) }
        let merged = ai + Self.orderedMainHomeSections(rest + fresh)
        let unchanged = sections.count == merged.count && zip(sections, merged).allSatisfy { old, new in
            old.id == new.id
                && old.title == new.title
                && old.items.count == new.items.count
                && old.isLoadingPlaceholder == new.isLoadingPlaceholder
                && zip(old.items, new.items).allSatisfy { $0.id == $1.id }
                && old.collectionFolders.count == new.collectionFolders.count
        }
        if !unchanged {
            sections = merged
            if hero == nil, let candidateHero = merged.lazy.compactMap({ $0.items.first }).first {
                hero = candidateHero
            }
            TVHomeCatalogOrder.scheduleSnapshotWrite(merged)
        }
    }

    func cancelLoad(
        _ generation: UInt,
        for identity: TVHomeContentIdentity
    ) {
        guard isCurrentLoad(generation, for: identity) else { return }
        loadingContentIdentity = nil
        hasLoaded = loadedContentIdentity != nil
    }

    @MainActor
    func reset() {
        activeMainCatalogTask?.cancel()
        activeMainCatalogTask = nil
        cancelDeferredCatalogWork(clearState: true)
        activeMainCatalogKey = nil
        currentMainCatalogKey = nil
        activeMainCatalogUsesEagerLoading = false
        currentMainCatalogUsesEagerLoading = false
        mainCatalogRequestGeneration &+= 1
        completedMainCatalogKey = nil
        mainCatalogIsLoading = false
        mainCatalogErrorMessage = nil
        mainLoadingPlaceholders = []
        mainHomePublicationNeedsFocusSeed = false
        mainPublicationGeneration &+= 1
        lastAdaptivePublicationAt = .distantPast
        suspendMainHomePublicationForFastScrolling = false
        loadGeneration &+= 1
        mainPlexCollectionSections = []
        sections = []
        hero = nil
        hasLoaded = false
        lastLoadedAt = nil
        lastFocusedCardID = nil
        loadedContentIdentity = nil
        loadingContentIdentity = nil
        loadedCatalogInputSignature = nil
    }
}

// MARK: - App Cache Manager

@MainActor
enum AppCacheManager {
    static let didClearCacheNotification = Notification.Name("nuvio.tv.appCacheCleared")

    /// Clears all temporary poster artwork, repository metadata, in-memory row trees,
    /// and catalog order overrides while preserving all user settings and accounts.
    /// Follows up with a full account re-pull from the server/website.
    static func clearCache() async {
        // 1. Wipe poster data (memory + disk + URLSession)
        await PosterArtworkCache.clearAllArtwork()
        BackdropImageCache.shared.purge()
        HomeHeroRatingsCache.shared.clear()
        await PersonProfileImageCache.shared.purge()

        // 2. Wipe catalog order & snapshots
        TVHomeCatalogOrder.clearOrder()
        AddonCatalogRemovalStore.clear(in: ProfileSettings.current)

        // 3. Wipe row data & repository caches
        CinemetaCatalogRepository.clearMetadataCache()
        AddonHTTPCache.shared?.clear()
        AddonRefreshTimes.shared?.clear()
        await StremioManifestDataCache.shared.clear()
        await StreamsRepository.clearManifestCache()
        await TmdbDetailsService.clearCache()
        await CalendarSnapshotStore.shared.clear()
        await CalendarTvmazeCache.shared.clear()

        // 4. Notify Home to reset loaded rows and reload
        NotificationCenter.default.post(name: didClearCacheNotification, object: nil)

        // 5. Followed by a new pull from the website / backend
        if let sync = NuvioSyncManager.current {
            sync.forcePull()
        }
    }
}

// Android triggers pagination from the last visible card, six cards from the
// end. tvOS triggers from the focused card instead, so include the roughly six
// cards already visible ahead of focus to give network requests the same runway.
let TVHomeRowPrefetchThreshold = 18

/// Hero header while a collection folder card is focused.
/// Full-screen backdrop is driven by `homeBackdropURL` (folder hero backdrop).
/// This view only draws the title area: optional title logo, else emoji + name.
///
/// Unlike `TVHeroView` (title + meta + multi-line description that fills the
/// block), folder heroes are a single short line. They must sit at the bottom
/// of the hero frame — where a poster description's last line ends — matching
/// Android Modern Home. A large top padding (copied from poster heroes) was
/// making this line sit too high.
struct TVCollectionFolderHeroView: View, Equatable {
    let folder: TVCollectionFolderItem
    var leadingPadding: CGFloat = TVLayout.rowLeading
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = "Modern"

    static func == (lhs: TVCollectionFolderHeroView, rhs: TVCollectionFolderHeroView) -> Bool {
        lhs.folder.id == rhs.folder.id &&
        lhs.folder.title == rhs.folder.title &&
        lhs.folder.coverEmoji == rhs.folder.coverEmoji &&
        lhs.folder.preferredTitleLogoURLString == rhs.folder.preferredTitleLogoURLString &&
        lhs.leadingPadding == rhs.leadingPadding
    }

    private var emoji: String? {
        let raw = folder.coverEmoji?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? nil : raw
    }

    private var displayTitle: String {
        folder.title.isEmpty ? "Folder" : folder.title
    }

    private var heroHeight: CGFloat {
        homeLayout == "Compact" ? 390 : 500
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Push the title line to the bottom of the fixed hero frame.
            Spacer(minLength: 0)

            Group {
                if let logoURL = folder.preferredTitleLogoURLString {
                    CachedHeroLogo(url: logoURL, title: displayTitle)
                } else {
                    HStack(alignment: .center, spacing: 18) {
                        if let emoji {
                            Text(emoji)
                                .font(.system(size: 52))
                        } else {
                            Image(systemName: "movieclapper")
                                .font(.system(size: 44, weight: .semibold))
                                .foregroundColor(.white.opacity(0.92))
                        }

                        Text(displayTitle)
                            .font(.appFont(size: 48, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                    }
                }
            }
            .padding(.leading, leadingPadding)
            // Match the gap under poster-hero descriptions so the first catalog
            // title sits the same distance below (Android-style).
            .padding(.bottom, TVHomeLayout.heroBottomPadding)
        }
        .foregroundColor(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: heroHeight, alignment: .bottomLeading)
    }
}

struct TVHeroView: View {
    let meta: NuvioMeta
    /// Continue Watching entry for this title, when one exists. Lets the hero
    /// say which episode is in progress, how much is left, and show the
    /// episode's own overview instead of the series blurb.
    var continueItem: ContinueWatchingItem? = nil
    /// Home supplies this only for a matched Continue Watching / Upcoming item.
    /// Calendar cards intentionally do not carry spoiler reveal evidence.
    var continueIsNextEpisodeSpoilerRevealable: Bool = false
    var leadingPadding: CGFloat = TVLayout.rowLeading
    let onSelect: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = "Modern"
    @AppStorage(SettingsKey.hideUnwatchedEpisodeDescriptions) private var hideUnwatchedEpisodeDescriptions = false
    @AppStorage(SettingsKey.hideUnwatchedEpisodeTitles) private var hideUnwatchedEpisodeTitles = false
    @AppStorage(SettingsKey.revealNextEpisodeSpoilers) private var revealNextEpisodeSpoilers = false

    private var heroHeight: CGFloat {
        homeLayout == "Compact" ? 390 : 500
    }

    private var isContinueItemCurrentlyWatching: Bool {
        guard let continueItem else { return false }
        return !continueItem.isUpNextEntry
    }

    private var isContinueItemWatched: Bool {
        guard let continueItem else { return false }
        if continueItem.isUpNextEntry { return false }
        if let numbers = continueItem.episodeNumbers {
            let key = "\(numbers.season):\(numbers.episode)"
            return WatchedStore.catalogWatchedEpisodeKeys(meta: continueItem.meta).contains(key)
                || WatchedStore.episodeWatchCount(meta: continueItem.meta, season: numbers.season, episode: numbers.episode) > 0
        }
        return false
    }

    /// True if the continue item represents an unstarted/unwatched episode that should have spoilers hidden.
    /// In-progress (currently watching) episodes and already watched episodes are never hidden.
    private var shouldHideSpoilersForContinueItem: Bool {
        guard continueItem != nil else { return false }
        if isContinueItemCurrentlyWatching || isContinueItemWatched {
            return false
        }
        return !(revealNextEpisodeSpoilers
            && continueItem?.isUpNextEntry == true
            && continueIsNextEpisodeSpoilerRevealable)
    }

    private var isHeroDescriptionSpoilerHidden: Bool {
        guard hideUnwatchedEpisodeDescriptions, continueItem != nil else { return false }
        return shouldHideSpoilersForContinueItem
    }

    var body: some View {
        // An AniList title's name under its logo: the logo shrinks and the description gives
        // up a line, so the name never has to be cut short in the hero's fixed height.
        let nameBelow = meta.logoUrl == nil ? nil : AniListMetaBuilder.nameUnderLogo(meta)
        VStack(alignment: .leading, spacing: 18) {
            if let logoUrl = meta.logoUrl {
                CachedHeroLogo(url: logoUrl, title: meta.name, nameBelow: nameBelow, logoMaxHeight: nameBelow == nil ? 136 : 100)
                    .layoutPriority(nameBelow == nil ? 0 : 1)
            } else {
                Text(meta.name)
                    .font(.appFont(size: 54, weight: .bold))
                    .lineLimit(2)
                    .foregroundColor(.white)
            }

            TVHeroMetaLine(meta: meta, episodeLine: episodeLine, continueItem: continueItem)

            if let continueItem {
                Text(continueItem.isUpNextEntry ? continueItem.upNextBadgeText : continueItem.remainingText.uppercased())
                    .font(.appFont(size: 22, weight: .semibold))
                    .foregroundColor(.white.opacity(contrast.secondaryTextOpacity(0.66)))
            }

            if let description = heroDescription {
                if isHeroDescriptionSpoilerHidden {
                    Text(description)
                        .font(.appFont(size: 24, weight: .regular))
                        .foregroundColor(.white.opacity(0.48))
                        .italic()
                        .lineSpacing(3)
                        .lineLimit(nameBelow == nil ? 4 : 3)
                        .frame(maxWidth: 900, alignment: .leading)
                        .padding(.top, 4)
                } else {
                    Text(description.wrappedEveryNWords(9))
                        .font(.appFont(size: 24, weight: .regular))
                        .foregroundColor(.white)
                        .lineSpacing(3)
                        .lineLimit(nameBelow == nil ? 4 : 3)
                        .frame(maxWidth: 900, alignment: .leading)
                        .padding(.top, 4)
                }
            }
        }
        .foregroundColor(.white)
        .padding(.leading, leadingPadding)
        .padding(.top, homeLayout == "Compact" ? 82 : 140)
        .padding(.bottom, TVHomeLayout.heroBottomPadding)
        .frame(height: heroHeight, alignment: .bottomLeading)
    }

    /// "S1 E3 · Title" for the episode in progress; nil for movies or when the
    /// entry predates episode tracking.
    private var episodeLine: String? {
        guard let continueItem else { return nil }
        if hideUnwatchedEpisodeTitles && shouldHideSpoilersForContinueItem {
            return continueItem.episodeLabel
        }
        return continueItem.episodeDisplayLine
    }

    /// Prefer the in-progress episode's overview; fall back to the series/movie
    /// description.
    private var heroDescription: String? {
        if hideUnwatchedEpisodeDescriptions && shouldHideSpoilersForContinueItem {
            return L10n.string("details_spoiler_hidden_description", fallback: "Description hidden to avoid spoilers.")
        }
        if let overview = continueItem?.episodeOverview, !overview.isEmpty {
            return overview
        }
        return meta.description
    }
}

extension TVHeroView: Equatable {
    static func == (lhs: TVHeroView, rhs: TVHeroView) -> Bool {
        lhs.meta.id == rhs.meta.id
            && lhs.meta.name == rhs.meta.name
            && lhs.meta.logoUrl == rhs.meta.logoUrl
            && lhs.meta.description == rhs.meta.description
            && lhs.meta.year == rhs.meta.year
            && lhs.meta.rating == rhs.meta.rating
            && lhs.meta.runtime == rhs.meta.runtime
            && lhs.meta.genres == rhs.meta.genres
            && lhs.meta.released == rhs.meta.released
            && lhs.meta.releaseInfo == rhs.meta.releaseInfo
            && lhs.meta.imdbId == rhs.meta.imdbId
            && lhs.meta.tmdbId == rhs.meta.tmdbId
            && lhs.meta.status == rhs.meta.status
            && lhs.leadingPadding == rhs.leadingPadding
            && lhs.continueItem?.meta.id == rhs.continueItem?.meta.id
            && lhs.continueItem?.episodeLabel == rhs.continueItem?.episodeLabel
            && lhs.continueItem?.remainingText == rhs.continueItem?.remainingText
            && lhs.continueItem?.episodeVideo?.rating == rhs.continueItem?.episodeVideo?.rating
            && lhs.continueItem?.season == rhs.continueItem?.season
            && lhs.continueItem?.episode == rhs.continueItem?.episode
            && lhs.continueItem?.episodeOverview == rhs.continueItem?.episodeOverview
            && lhs.continueItem?.isUpNext == rhs.continueItem?.isUpNext
            && lhs.continueIsNextEpisodeSpoilerRevealable == rhs.continueIsNextEpisodeSpoilerRevealable
            && lhs.revealNextEpisodeSpoilers == rhs.revealNextEpisodeSpoilers
            && lhs.hideUnwatchedEpisodeDescriptions == rhs.hideUnwatchedEpisodeDescriptions
            && lhs.hideUnwatchedEpisodeTitles == rhs.hideUnwatchedEpisodeTitles
    }
}

private enum GridHeroFocusTarget: Hashable {
    case leadingTrap
    case play
    case watchlist
    case info
    case next
    case trailingTrap
}

private final class GridHeroNativeFocusTracker {
    private(set) var currentTarget: GridHeroFocusTarget?
    private var updateGeneration = 0

    func update(target: GridHeroFocusTarget, isFocused: Bool) {
        if isFocused {
            updateGeneration &+= 1
            currentTarget = target
            return
        }
        guard currentTarget == target else { return }
        updateGeneration &+= 1
        let generation = updateGeneration

        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.updateGeneration == generation,
                  self.currentTarget == target else { return }
            self.currentTarget = nil
        }
    }
}

#if os(tvOS)
private enum GridHeroArrow: Equatable {
    case left
    case right
}

private final class GridHeroDirectionalPressTarget: NSObject {
    var onRecognized: ((UITapGestureRecognizer) -> Void)?

    @objc func recognized(_ recognizer: UITapGestureRecognizer) {
        onRecognized?(recognizer)
    }
}

private struct GridHeroActionFocusBoundary<Content: View>: UIViewControllerRepresentable {
    private let content: Content
    private let shouldConsumeArrow: (GridHeroArrow) -> Bool
    private let onArrowPress: (GridHeroArrow) -> Void

    init(
        shouldConsumeArrow: @escaping (GridHeroArrow) -> Bool,
        onArrowPress: @escaping (GridHeroArrow) -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.content = content()
        self.shouldConsumeArrow = shouldConsumeArrow
        self.onArrowPress = onArrowPress
    }

    func makeUIViewController(context: Context) -> GridHeroActionHostingController<Content> {
        GridHeroActionHostingController(
            rootView: content,
            shouldConsumeArrow: shouldConsumeArrow,
            onArrowPress: onArrowPress
        )
    }

    func updateUIViewController(
        _ controller: GridHeroActionHostingController<Content>,
        context: Context
    ) {
        controller.update(
            rootView: content,
            shouldConsumeArrow: shouldConsumeArrow,
            onArrowPress: onArrowPress
        )
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiViewController: GridHeroActionHostingController<Content>,
        context: Context
    ) -> CGSize? {
        uiViewController.sizeThatFits(in: CGSize(
            width: proposal.width ?? UIView.layoutFittingExpandedSize.width,
            height: proposal.height ?? UIView.layoutFittingExpandedSize.height
        ))
    }
}

private final class GridHeroActionHostingController<Content: View>: UIHostingController<Content>, UIGestureRecognizerDelegate {
    private var shouldConsumeArrow: (GridHeroArrow) -> Bool
    private var onArrowPress: (GridHeroArrow) -> Void
    private var consumingArrowPress: GridHeroArrow?
    private let directionalPressTarget = GridHeroDirectionalPressTarget()
    private var leftEdgePressRecognizer: UITapGestureRecognizer?
    private var rightEdgePressRecognizer: UITapGestureRecognizer?

    init(
        rootView: Content,
        shouldConsumeArrow: @escaping (GridHeroArrow) -> Bool,
        onArrowPress: @escaping (GridHeroArrow) -> Void
    ) {
        self.shouldConsumeArrow = shouldConsumeArrow
        self.onArrowPress = onArrowPress
        super.init(rootView: rootView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = false

        directionalPressTarget.onRecognized = { [weak self] recognizer in
            self?.handleRecognizedEdgePress(recognizer)
        }
        let leftRecognizer = makeEdgePressRecognizer(for: .left)
        let rightRecognizer = makeEdgePressRecognizer(for: .right)
        leftEdgePressRecognizer = leftRecognizer
        rightEdgePressRecognizer = rightRecognizer
        view.addGestureRecognizer(leftRecognizer)
        view.addGestureRecognizer(rightRecognizer)
    }

    func update(
        rootView: Content,
        shouldConsumeArrow: @escaping (GridHeroArrow) -> Bool,
        onArrowPress: @escaping (GridHeroArrow) -> Void
    ) {
        self.shouldConsumeArrow = shouldConsumeArrow
        self.onArrowPress = onArrowPress
        self.rootView = rootView
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        let previousIsHosted = isHostedFocusItem(context.previouslyFocusedItem)
            || context.previouslyFocusedView.map { isHostedView($0) } == true
        let nextIsHosted = isHostedFocusItem(context.nextFocusedItem)
            || context.nextFocusedView.map { isHostedView($0) } == true
        traceInput(
            "focus prev=\(focusItemType(context.previouslyFocusedItem)) next=\(focusItemType(context.nextFocusedItem)) " +
                "hosted=\(previousIsHosted)/\(nextIsHosted) heading=\(context.focusHeading.rawValue)"
        )
        let isLeftExit = context.focusHeading.contains(.left)
        let isRightExit = context.focusHeading.contains(.right) && shouldConsumeArrow(.right)
        if (isLeftExit || isRightExit), previousIsHosted, !nextIsHosted {
            return false
        }
        return super.shouldUpdateFocus(in: context)
    }

    // Consume remote and hardware-keyboard edge arrows before the sidebar can handle them.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let consumedArrow = presses
            .compactMap { arrowDirection(for: $0) }
            .first(where: shouldConsumeArrow)
        traceInput("responder began \(pressDescription(presses)) gate=\(consumedArrow != nil)")
        if let consumedArrow {
            consumingArrowPress = consumedArrow
            let otherPresses = excluding(consumedArrow, from: presses)
            if !otherPresses.isEmpty { super.pressesBegan(otherPresses, with: event) }
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        traceInput("responder changed \(pressDescription(presses)) consumed=\(String(describing: consumingArrowPress))")
        if let consumedArrow = consumingArrowPress,
           presses.contains(where: { arrowDirection(for: $0) == consumedArrow }) {
            let otherPresses = excluding(consumedArrow, from: presses)
            if !otherPresses.isEmpty { super.pressesChanged(otherPresses, with: event) }
            return
        }
        super.pressesChanged(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        traceInput("responder ended \(pressDescription(presses)) consumed=\(String(describing: consumingArrowPress))")
        if let consumedArrow = consumingArrowPress,
           presses.contains(where: { arrowDirection(for: $0) == consumedArrow }) {
            consumingArrowPress = nil
            onArrowPress(consumedArrow)
            let otherPresses = excluding(consumedArrow, from: presses)
            if !otherPresses.isEmpty { super.pressesEnded(otherPresses, with: event) }
            return
        }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        traceInput("responder cancelled \(pressDescription(presses)) consumed=\(String(describing: consumingArrowPress))")
        if let consumedArrow = consumingArrowPress,
           presses.contains(where: { arrowDirection(for: $0) == consumedArrow }) {
            consumingArrowPress = nil
            let otherPresses = excluding(consumedArrow, from: presses)
            if !otherPresses.isEmpty { super.pressesCancelled(otherPresses, with: event) }
            return
        }
        super.pressesCancelled(presses, with: event)
    }

    private func isHostedView(_ candidate: UIView) -> Bool {
        guard let hostedView = viewIfLoaded else { return false }
        return candidate === hostedView || candidate.isDescendant(of: hostedView)
    }

    private func isHostedFocusItem(_ candidate: UIFocusItem?) -> Bool {
        guard let candidate else { return false }
        var environment: any UIFocusEnvironment = candidate
        while true {
            if environment === self { return true }
            guard let parent = environment.parentFocusEnvironment else { return false }
            environment = parent
        }
    }

    private func excluding(_ arrow: GridHeroArrow, from presses: Set<UIPress>) -> Set<UIPress> {
        Set(presses.filter { arrowDirection(for: $0) != arrow })
    }

    private func arrowDirection(for press: UIPress) -> GridHeroArrow? {
        if press.type == .leftArrow || press.key?.keyCode == .keyboardLeftArrow { return .left }
        if press.type == .rightArrow || press.key?.keyCode == .keyboardRightArrow { return .right }
        return nil
    }

    private func makeEdgePressRecognizer(for arrow: GridHeroArrow) -> UITapGestureRecognizer {
        let recognizer = UITapGestureRecognizer(
            target: directionalPressTarget,
            action: #selector(GridHeroDirectionalPressTarget.recognized(_:))
        )
        let pressType: UIPress.PressType = arrow == .left ? .leftArrow : .rightArrow
        recognizer.allowedPressTypes = [NSNumber(value: pressType.rawValue)]
        recognizer.allowedTouchTypes = []
        recognizer.delaysTouchesBegan = true
        recognizer.delaysTouchesEnded = true
        recognizer.cancelsTouchesInView = true
        recognizer.delegate = self
        return recognizer
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        guard let arrow = edgeArrow(for: gestureRecognizer) else { return false }
        let allowed = arrowDirection(for: press) == arrow && shouldConsumeArrow(arrow)
        traceInput("gesture receive press=\(pressDescription(press)) arrow=\(arrow) gate=\(allowed)")
        return allowed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let arrow = edgeArrow(for: gestureRecognizer),
              !isEdgePressRecognizer(otherGestureRecognizer),
              shouldConsumeArrow(arrow) else { return false }
        return true
    }

    private func handleRecognizedEdgePress(_ recognizer: UITapGestureRecognizer) {
        guard let arrow = edgeArrow(for: recognizer) else { return }
        traceInput("gesture recognized arrow=\(arrow)")
        // Recognition cancels the delayed responder press; clear its fallback so it cannot advance twice.
        consumingArrowPress = nil
        onArrowPress(arrow)
    }

    private func edgeArrow(for recognizer: UIGestureRecognizer) -> GridHeroArrow? {
        if recognizer === leftEdgePressRecognizer { return .left }
        if recognizer === rightEdgePressRecognizer { return .right }
        return nil
    }

    private func isEdgePressRecognizer(_ recognizer: UIGestureRecognizer) -> Bool {
        recognizer === leftEdgePressRecognizer || recognizer === rightEdgePressRecognizer
    }

    private var isInputTraceEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("-TVGridHeroInputTrace")
    }

    private func traceInput(_ message: @autoclosure () -> String) {
        guard isInputTraceEnabled else { return }
        print("[GridHeroInput] \(message())")
    }

    private func pressDescription(_ press: UIPress) -> String {
        "type=\(press.type.rawValue) key=\(String(describing: press.key?.keyCode))"
    }

    private func pressDescription(_ presses: Set<UIPress>) -> String {
        presses.map { pressDescription($0) }.sorted().joined(separator: ",")
    }

    private func focusItemType(_ item: UIFocusItem?) -> String {
        guard let item else { return "nil" }
        return String(reflecting: type(of: item))
    }
}
#endif

private struct TvHeroActionButtonStyle: ButtonStyle {
    var onNativeFocusChange: ((Bool) -> Void)? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            #if os(tvOS)
            .background {
                if let onNativeFocusChange {
                    TVNativeFocusObserver(onFocusChange: onNativeFocusChange)
                }
            }
            #endif
            #if os(tvOS)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            #else
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            #endif
            .animation(.easeInOut(duration: 0.2), value: configuration.isPressed)
    }
}

/// Apple TV native page slider pill matching the tvOS system carousel indicator:
/// dark frosted capsule container with proportional dots and an elongated
/// active track with a bright white indicator.
private struct AppleTvPageSlider: View {
    let totalCount: Int
    let selectedIndex: Int
    var isFocused: Bool = false
    var progress: Double = 0

    var body: some View {
        let trackWidth: CGFloat = isFocused ? 46 : 40
        let clampedProgress = CGFloat(min(max(progress, 0), 1))
        let fillWidth = 14 + (trackWidth - 14) * clampedProgress

        HStack(spacing: 10) {
            ForEach(0..<totalCount, id: \.self) { dotIndex in
                if dotIndex == selectedIndex {
                    // Active indicator track with bright white sliding thumb
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.28))
                            .frame(width: trackWidth, height: 8)

                        Capsule()
                            .fill(Color.white)
                            .frame(width: fillWidth, height: 8)
                    }
                    .transition(.opacity)
                } else {
                    Circle()
                        .fill(Color.white.opacity(dotOpacity(for: dotIndex)))
                        .frame(width: dotSize(for: dotIndex), height: dotSize(for: dotIndex))
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.45))
        )
        .shadow(color: .black.opacity(0.45), radius: 10, y: 5)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: selectedIndex)
        .animation(.easeOut(duration: 0.15), value: isFocused)
        .animation(.linear(duration: 0.25), value: progress)
    }

    private func dotSize(for dotIndex: Int) -> CGFloat {
        let distance = abs(dotIndex - selectedIndex)
        if distance >= 3 {
            return 5.0
        } else if distance == 2 {
            return 6.5
        }
        return 7.5
    }

    private func dotOpacity(for dotIndex: Int) -> Double {
        let distance = abs(dotIndex - selectedIndex)
        if distance >= 3 {
            return 0.30
        } else if distance == 2 {
            return 0.40
        }
        return 0.55
    }
}

/// Grid View's featured carousel matching Apple TV's home page design:
/// full-width cinematic artwork, rich logo/typography, metadata badges,
/// prominent Play/Watch pill button, circular Watchlist/Info/Next buttons,
/// and native Apple TV page slider pill.
private struct TVGridHeroSlideshowView: View {
    let items: [NuvioMeta]
    let isPlaybackAllowed: Bool
    let repository: CatalogRepository
    let profileID: String
    let catalogRevision: UInt
    @Binding var selectedIndex: Int
    let focusRequestGeneration: Int
    let shouldRequestInitialFocus: Bool
    let onInitialFocusRequested: () -> Void
    let onPlay: (NuvioMeta) -> Void
    var backdropBleed: CGFloat = 0
    var onFocusChange: ((Bool) -> Void)? = nil
    let onSelect: (NuvioMeta) -> Void

    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.trailersEnabled) private var trailersEnabled = true
    @AppStorage(SettingsKey.trailerDelay) private var trailerDelay = 7
    @AppStorage(SettingsKey.trailerSound) private var trailerSound = false
    @AppStorage(SettingsKey.homeHeroRatingsEnabled) private var homeHeroRatingsEnabled = true
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focusedTarget: GridHeroFocusTarget?
    @State private var isInLibraryCache = false
    @State private var gridHeroRatings: [String: [NuvioExternalRating]] = [:]
    @State private var heroRatingConfigurationIdentity = AddonRatingsService.heroRatingsConfigurationIdentity()
    @State private var heroRatingConfigurationRevision = 0
    @State private var lastFocusChangeTime: CFTimeInterval = 0
    @State private var activeTrailerPreviewIdentity: String?
    @State private var finishedTrailerPreviewIdentity: String?
    @State private var unavailableTrailerPreviewIdentity: String?
    @State private var readyTrailerPreviewIdentity: String?
    @State private var trailerPlaybackProgress = 0.0
    @State private var fallbackCountdownProgress = 0.0
    @State private var nativeFocusTracker = GridHeroNativeFocusTracker()
    @State private var resolvedSeriesMetadata: NuvioMeta?
    @State private var resolvedSeriesMetadataIdentity: String?
    @State private var resolvedPlayTarget: TvDetailsPlayTarget?
    @State private var resolvedPlayTargetIdentity: String?

    private var index: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(selectedIndex, 0), items.count - 1)
    }

    private var activeItem: NuvioMeta? {
        items.indices.contains(index) ? items[index] : nil
    }

    private var activeHeroRatingsCacheKey: String {
        activeItem.map { AddonRatingsService.heroRatingsCacheKey(for: $0) } ?? ""
    }

    private var isAnyFocused: Bool {
        focusedTarget != nil
    }

    private var currentPlayTargetIdentity: String? {
        activeItem.map { playTargetIdentity(for: $0) }
    }

    private var playTargetTaskIdentity: String {
        "\(currentPlayTargetIdentity ?? "none")\u{1f}\(catalogRevision)\u{1f}\(isPlaybackAllowed && scenePhase == .active)"
    }

    private var currentPlayTarget: TvDetailsPlayTarget? {
        guard let identity = currentPlayTargetIdentity,
              resolvedPlayTargetIdentity == identity else { return nil }
        return resolvedPlayTarget
    }

    private func playTargetIdentity(for meta: NuvioMeta) -> String {
        "\(profileID)\u{1f}\(meta.type)\u{1f}\(meta.id)"
    }

    private var currentTrailerPreviewIdentity: String? {
        activeItem.map { "\(index)\u{1f}\(trailerPreviewIdentity(for: $0))" }
    }

    private var isTrailerPreviewEligible: Bool {
        isPlaybackAllowed && isAnyFocused && scenePhase == .active && trailersEnabled
            && activeItem?.supportsTrailerLookup == true
    }

    private var trailerPreviewTaskIdentity: String {
        "\(currentTrailerPreviewIdentity ?? "none")\u{1f}\(isTrailerPreviewEligible)\u{1f}\(max(0, trailerDelay))\u{1f}\(unavailableTrailerPreviewIdentity ?? "none")"
    }

    private var isFallbackCountdownEligible: Bool {
        isPlaybackAllowed && scenePhase == .active && items.count > 1
            && (!trailersEnabled || !isAnyFocused
                || unavailableTrailerPreviewIdentity == currentTrailerPreviewIdentity)
    }

    private var fallbackCountdownTaskIdentity: String {
        "\(index)\u{1f}\(currentTrailerPreviewIdentity ?? "none")\u{1f}\(isFallbackCountdownEligible)\u{1f}\(unavailableTrailerPreviewIdentity ?? "none")"
    }

    private var sliderProgress: Double {
        if isTrailerPreviewEligible, activeTrailerPreviewIdentity == currentTrailerPreviewIdentity {
            return trailerPlaybackProgress
        }
        if isFallbackCountdownEligible { return fallbackCountdownProgress }
        return 0
    }

    private func trailerPreviewIdentity(for item: NuvioMeta) -> String {
        let streams = item.trailerStreams?.map(\.url).joined(separator: ",") ?? ""
        return "\(item.type)\u{1f}\(item.id)\u{1f}\(item.trailerYtIds?.joined(separator: ",") ?? "")\u{1f}\(streams)\u{1f}\(TrailerSettings.resolutionIdentity())"
    }

    private func currentContinueWatchingItem(for meta: NuvioMeta) -> ContinueWatchingItem? {
        if RemoteTrackingState.isProgressSourceAuthenticated {
            return TraktProgressService.currentContinueWatchingItem(for: meta)
        }
        return ContinueWatchingStore.item(for: meta) ?? ContinueWatchingStore.item(for: meta.id)
    }

    private func refreshHeroPlayTargetFromCurrentData() {
        guard let item = activeItem else {
            resolvedSeriesMetadata = nil
            resolvedSeriesMetadataIdentity = nil
            resolvedPlayTarget = nil
            resolvedPlayTargetIdentity = nil
            return
        }

        let identity = playTargetIdentity(for: item)
        if resolvedPlayTargetIdentity != identity {
            resolvedSeriesMetadata = nil
            resolvedSeriesMetadataIdentity = nil
        }
        let targetMeta: NuvioMeta
        let episodes: [NuvioVideo]
        if item.isSeries,
           resolvedSeriesMetadataIdentity == identity,
           let resolvedSeriesMetadata {
            targetMeta = resolvedSeriesMetadata
            episodes = TvDetailsPlayTargetBuilder.orderedEpisodes(resolvedSeriesMetadata.videos ?? [])
        } else {
            targetMeta = item
            episodes = []
        }
        let watchedKeys = WatchedStore.currentSnapshot().watchedEpisodeKeys(meta: targetMeta)
        resolvedPlayTarget = TvDetailsPlayTargetBuilder.makePlayTarget(
            episodes: episodes,
            continueItem: currentContinueWatchingItem(for: targetMeta),
            watchedKeys: watchedKeys
        )
        resolvedPlayTargetIdentity = identity
    }

    @MainActor
    private func resolveCurrentHeroPlayTarget() async {
        refreshHeroPlayTargetFromCurrentData()
        guard isPlaybackAllowed,
              scenePhase == .active,
              let item = activeItem,
              item.supportsTrailerLookup,
              item.isSeries else { return }

        let requestedIdentity = playTargetIdentity(for: item)
        let requestedProfileID = profileID
        do {
            let fullMetadata = try await repository.getMetadata(id: item.id, type: item.type)
            guard !Task.isCancelled,
                  isPlaybackAllowed,
                  scenePhase == .active,
                  profileID == requestedProfileID,
                  currentPlayTargetIdentity == requestedIdentity,
                  fullMetadata.id == item.id,
                  fullMetadata.type == item.type else { return }
            resolvedSeriesMetadata = fullMetadata
            resolvedSeriesMetadataIdentity = requestedIdentity
            refreshHeroPlayTargetFromCurrentData()

            guard let tmdbEpisodes = await TmdbDetailsService.fetchEpisodes(for: fullMetadata),
                  !tmdbEpisodes.isEmpty else { return }
            guard !Task.isCancelled,
                  isPlaybackAllowed,
                  scenePhase == .active,
                  profileID == requestedProfileID,
                  currentPlayTargetIdentity == requestedIdentity,
                  fullMetadata.id == item.id,
                  fullMetadata.type == item.type else { return }
            let mergedEpisodes = DetailsViewModel.mergeEpisodes(
                existing: fullMetadata.videos,
                fromTmdb: tmdbEpisodes,
                parentId: fullMetadata.id
            )
            guard let mergedEpisodes, !mergedEpisodes.isEmpty else { return }
            resolvedSeriesMetadata = fullMetadata.withVideos(mergedEpisodes)
            resolvedSeriesMetadataIdentity = requestedIdentity
            refreshHeroPlayTargetFromCurrentData()
        } catch {
            // Keep the generic Play/Resume target when full series metadata is unavailable.
        }
    }

    @ViewBuilder
    private func artLayer(_ item: NuvioMeta) -> some View {
        let background = Color.nuvioBackground(amoled: amoled, body: bodyColor)

        ZStack {
            CrossfadingBackdrop(
                url: item.backgroundUrl ?? item.landscapePosterUrl ?? item.posterUrl,
                placeholder: background,
                alignment: .top
            )

            #if os(tvOS)
            let previewIdentity = currentTrailerPreviewIdentity ?? trailerPreviewIdentity(for: item)
            if isTrailerPreviewEligible,
               currentTrailerPreviewIdentity == previewIdentity,
               finishedTrailerPreviewIdentity != previewIdentity {
                TrailerPreviewPlayer(
                    meta: item,
                    isActive: activeTrailerPreviewIdentity == previewIdentity,
                    soundEnabled: $trailerSound,
                    onPlaybackReady: {
                        guard isTrailerPreviewEligible,
                              currentTrailerPreviewIdentity == previewIdentity,
                              activeTrailerPreviewIdentity == previewIdentity else { return }
                        readyTrailerPreviewIdentity = previewIdentity
                    },
                    onPlaybackFinished: {
                        guard isTrailerPreviewEligible,
                              currentTrailerPreviewIdentity == previewIdentity,
                              activeTrailerPreviewIdentity == previewIdentity else { return }
                        finishedTrailerPreviewIdentity = previewIdentity
                        activeTrailerPreviewIdentity = nil
                        readyTrailerPreviewIdentity = nil
                        trailerPlaybackProgress = 1
                        if items.count > 1 {
                            setIndex((index + 1) % items.count)
                        }
                    },
                    onPlaybackProgress: { elapsed, duration in
                        guard isTrailerPreviewEligible,
                              currentTrailerPreviewIdentity == previewIdentity,
                              activeTrailerPreviewIdentity == previewIdentity else { return }
                        trailerPlaybackProgress = min(max(elapsed / duration, 0), 1)
                    },
                    onPlaybackUnavailable: {
                        markTrailerPreviewUnavailable(previewIdentity)
                    }
                )
                .id(previewIdentity)
                .task(id: "\(previewIdentity)|\(activeTrailerPreviewIdentity == previewIdentity)|\(readyTrailerPreviewIdentity == previewIdentity)") {
                    await enforceTrailerRenderReadinessTimeout(for: previewIdentity)
                }
            }
            #endif

            // Leading horizontal gradient for text legibility (soft, focused behind text)
            LinearGradient(
                stops: [
                    .init(color: background.opacity(0.75), location: 0),
                    .init(color: background.opacity(0.45), location: 0.22),
                    .init(color: background.opacity(0.12), location: 0.40),
                    .init(color: .clear, location: 0.58)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

            // Bottom vertical gradient dissolving softly right at the continue watching shelf
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.70),
                    .init(color: background.opacity(0.35), location: 0.82),
                    .init(color: background.opacity(0.85), location: 0.93),
                    .init(color: background, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Subtle top vignette for status / navigation bar
            LinearGradient(
                stops: [
                    .init(color: background.opacity(0.30), location: 0),
                    .init(color: .clear, location: 0.14)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .padding(.horizontal, -backdropBleed)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let activeItem {
                gridHeroContent(activeItem)
            }

            // Apple TV native slider pill
            if items.count > 1 {
                AppleTvPageSlider(
                    totalCount: items.count,
                    selectedIndex: index,
                    isFocused: isAnyFocused,
                    progress: sliderProgress
                )
                .offset(y: 20)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 830)
        .background(alignment: .top) {
            if let activeItem {
                artLayer(activeItem)
                    .frame(height: 1080, alignment: .top)
            }
        }
        .onAppear {
            updateLibraryStatus()
            guard shouldRequestInitialFocus else { return }
            onInitialFocusRequested()
            DispatchQueue.main.async {
                focusedTarget = .play
                lastFocusChangeTime = CACurrentMediaTime()
            }
        }
        .onChange(of: focusRequestGeneration) { _, _ in
            focusedTarget = .play
            lastFocusChangeTime = CACurrentMediaTime()
        }
        .onChange(of: focusedTarget) { _, newFocus in
            if newFocus == .leadingTrap {
                if items.count > 1 {
                    let prevIndex = (index - 1 + items.count) % items.count
                    setIndex(prevIndex)
                }
                DispatchQueue.main.async {
                    focusedTarget = .play
                }
                return
            }

            if newFocus == .trailingTrap {
                if items.count > 1 {
                    let nextIndex = (index + 1) % items.count
                    setIndex(nextIndex)
                }
                DispatchQueue.main.async {
                    focusedTarget = .next
                }
                return
            }

            let isFocused = newFocus != nil
            onFocusChange?(isFocused)
        }
        .onChange(of: index) { _, _ in
            updateLibraryStatus()
            trailerPlaybackProgress = 0
            fallbackCountdownProgress = 0
        }
        .onReceive(NotificationCenter.default.publisher(for: LibraryStore.changedNotification)) { _ in
            updateLibraryStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: AddonRatingsService.ratingsConfigurationChangedNotification).receive(on: RunLoop.main)) { _ in
            refreshHeroRatingConfigurationIdentity()
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            refreshHeroRatingConfigurationIdentity()
        }
        .focusSection()
        .task(id: "\(activeItem?.id ?? "")-\(activeHeroRatingsCacheKey)-\(homeHeroRatingsEnabled)-\(profileID)-\(heroRatingConfigurationIdentity)-\(heroRatingConfigurationRevision)-\(items.count)") {
            guard homeHeroRatingsEnabled, let item = activeItem,
                  AddonRatingsService.heroNeedsFetchedRatings(source: AddonRatingsService.heroAllRatingsSource, meta: item) else { return }
            let expectedProfileID = profileID
            let cacheKey = AddonRatingsService.heroRatingsCacheKey(for: item)
            // The next slide's ratings, so the timer or Next shows them at once.
            if items.count > 1 {
                let next = items[(index + 1) % items.count]
                if AddonRatingsService.heroNeedsFetchedRatings(source: AddonRatingsService.heroAllRatingsSource, meta: next) {
                    AddonRatingsService.prefetchHeroRatings(for: [next])
                }
            }
            guard gridHeroRatings[cacheKey] == nil else { return }
            if let cached = AddonRatingsService.cachedHeroRatings(for: item) {
                // Keep them with the slide, so they survive the cache entry expiring.
                gridHeroRatings[cacheKey] = cached
                return
            }
            let ratings = await AddonRatingsService.fetchHeroRatings(for: item)
            guard !Task.isCancelled,
                  homeHeroRatingsEnabled,
                  ProfileSettings.activeProfileID == expectedProfileID,
                  AddonRatingsService.heroRatingsCacheKey(for: item) == cacheKey else { return }
            gridHeroRatings[cacheKey] = ratings
        }
        .task(id: playTargetTaskIdentity) {
            await resolveCurrentHeroPlayTarget()
        }
        .onReceive(NotificationCenter.default.publisher(for: WatchedStore.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshHeroPlayTargetFromCurrentData()
        }
        .onReceive(NotificationCenter.default.publisher(for: TraktAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshHeroPlayTargetFromCurrentData()
        }
        .onReceive(NotificationCenter.default.publisher(for: ContinueWatchingStore.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshHeroPlayTargetFromCurrentData()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: TraktSettingsStore.continueWatchingChangedNotification)
                .receive(on: RunLoop.main)
        ) { _ in
            refreshHeroPlayTargetFromCurrentData()
        }
        .onChange(of: currentTrailerPreviewIdentity) { _, _ in
            activeTrailerPreviewIdentity = nil
            finishedTrailerPreviewIdentity = nil
            unavailableTrailerPreviewIdentity = nil
            readyTrailerPreviewIdentity = nil
            trailerPlaybackProgress = 0
            fallbackCountdownProgress = 0
        }
        .onChange(of: isTrailerPreviewEligible) { _, eligible in
            guard !eligible else { return }
            activeTrailerPreviewIdentity = nil
            finishedTrailerPreviewIdentity = nil
            unavailableTrailerPreviewIdentity = nil
            readyTrailerPreviewIdentity = nil
            trailerPlaybackProgress = 0
            fallbackCountdownProgress = 0
        }
        .task(id: trailerPreviewTaskIdentity) {
            await activateTrailerPreviewAfterDelay()
        }
        .task(id: fallbackCountdownTaskIdentity) {
            await runFallbackCountdown()
        }
        .onChange(of: items.count) { _, count in
            if count == 0 { selectedIndex = 0 }
            else if selectedIndex >= count { selectedIndex = count - 1 }
            trailerPlaybackProgress = 0
            fallbackCountdownProgress = 0
        }
    }

    @MainActor
    private func activateTrailerPreviewAfterDelay() async {
        activeTrailerPreviewIdentity = nil
        guard let identity = currentTrailerPreviewIdentity,
              isTrailerPreviewEligible,
              finishedTrailerPreviewIdentity != identity,
              unavailableTrailerPreviewIdentity != identity else { return }

        let delay = min(15, max(0, trailerDelay))
        if delay > 0 {
            do {
                try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            } catch {
                return
            }
        }

        guard !Task.isCancelled,
              isTrailerPreviewEligible,
              currentTrailerPreviewIdentity == identity,
              finishedTrailerPreviewIdentity != identity,
              unavailableTrailerPreviewIdentity != identity else { return }
        activeTrailerPreviewIdentity = identity
    }

    @MainActor
    private func runFallbackCountdown() async {
        fallbackCountdownProgress = 0
        guard isFallbackCountdownEligible else { return }

        let startTime = CACurrentMediaTime()
        while !Task.isCancelled {
            let elapsed = max(0, CACurrentMediaTime() - startTime)
            fallbackCountdownProgress = min(elapsed / 10, 1)
            guard elapsed < 10 else {
                guard !Task.isCancelled, isFallbackCountdownEligible else { return }
                setIndex((index + 1) % items.count)
                return
            }

            do {
                try await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                return
            }
        }
    }

    @MainActor
    private func enforceTrailerRenderReadinessTimeout(for identity: String) async {
        guard readyTrailerPreviewIdentity != identity,
              activeTrailerPreviewIdentity == identity,
              isTrailerPreviewEligible else { return }

        do {
            try await Task.sleep(nanoseconds: 15_000_000_000)
        } catch {
            return
        }

        guard !Task.isCancelled,
              readyTrailerPreviewIdentity != identity,
              activeTrailerPreviewIdentity == identity,
              currentTrailerPreviewIdentity == identity,
              isTrailerPreviewEligible else { return }
        markTrailerPreviewUnavailable(identity)
    }

    private func markTrailerPreviewUnavailable(_ identity: String) {
        guard isTrailerPreviewEligible,
              currentTrailerPreviewIdentity == identity,
              activeTrailerPreviewIdentity == identity else { return }
        unavailableTrailerPreviewIdentity = identity
        finishedTrailerPreviewIdentity = identity
        readyTrailerPreviewIdentity = nil
        activeTrailerPreviewIdentity = nil
        trailerPlaybackProgress = 0
    }

    @ViewBuilder
    private func gridHeroContent(_ item: NuvioMeta) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // 1. Logo or Title
            Group {
                if let logoURL = item.logoUrl, !logoURL.isEmpty {
                    let nameBelow = AniListMetaBuilder.nameUnderLogo(item)
                    CachedHeroLogo(url: logoURL, title: item.name, nameBelow: nameBelow, logoMaxHeight: nameBelow == nil ? 110 : 84)
                        .frame(maxWidth: 540, maxHeight: nameBelow == nil ? 110 : nil, alignment: .bottomLeading)
                        .layoutPriority(nameBelow == nil ? 0 : 1)
                } else {
                    Text(item.name)
                        .font(.appFont(size: 48, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.6), radius: 6, y: 3)
                }
            }
            .id("hero-title-\(item.id)")
            .transition(.opacity)

            // 2. Metadata Row (Apple TV style: Type • Genres • Year • Badge)
            heroMetadataRow(item)
                .id("hero-meta-\(item.id)")
                .transition(.opacity)

            // 2b. "All" rating source: the Details ratings row with icons.
            if homeHeroRatingsEnabled {
                TvHeroRatingsRow(badges: gridRatingBadges(for: item), iconHeight: 22, fontSize: 19)
                    .shadow(color: .black.opacity(0.6), radius: 4, y: 2)
                    .id("hero-ratings-\(item.id)")
                    .transition(.opacity)
            }

            // 3. Description (2 lines, clean Apple TV typography)
            if let description = item.description, !description.isEmpty {
                Text(description)
                    .font(.appFont(size: 21, weight: .regular))
                    .foregroundColor(.white.opacity(0.82))
                    .lineLimit(2)
                    .lineSpacing(4)
                    .frame(maxWidth: 820, alignment: .leading)
                    .shadow(color: .black.opacity(0.7), radius: 4, y: 2)
                    .id("hero-desc-\(item.id)")
                    .transition(.opacity)
            }

            // 4. Apple TV Action Buttons Row (Mounted without dynamic ID so focus is preserved)
            #if os(tvOS)
            GridHeroActionFocusBoundary(
                shouldConsumeArrow: { arrow in
                    let target = nativeFocusTracker.currentTarget ?? focusedTarget
                    switch arrow {
                    case .left:
                        return target == .play
                            || target == .leadingTrap
                            || (target == .watchlist && currentPlayTarget?.isPlayable == false)
                    case .right:
                        return (target == .next || target == .trailingTrap) && items.count > 1
                    }
                },
                onArrowPress: { arrow in
                    switch arrow {
                    case .left:
                        if items.count > 1 {
                            setIndex((index - 1 + items.count) % items.count)
                        }
                        focusedTarget = items.count == 1 && currentPlayTarget?.isPlayable == false
                            ? .watchlist
                            : .play
                    case .right:
                        guard items.count > 1 else { return }
                        setIndex((index + 1) % items.count)
                        focusedTarget = .next
                    }
                }
            ) {
                heroActionButtons(item, playTarget: currentPlayTarget)
            }
                .padding(.top, 4)
            #else
            heroActionButtons(item, playTarget: currentPlayTarget)
                .padding(.top, 4)
            #endif

            // 5. Subtitle info under primary button
            if let subtitle = heroSubtitleText(item) {
                Text(subtitle)
                    .font(.appFont(size: 15, weight: .medium))
                    .foregroundColor(.white.opacity(0.58))
                    .padding(.top, 2)
                    .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                    .id("hero-sub-\(item.id)")
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.28), value: item.id)
        .frame(maxWidth: 960, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.leading, TVLayout.rowLeading)
        .padding(.trailing, TVLayout.rowLeading)
        .padding(.bottom, 64)
    }

    private func gridRatingBadges(for item: NuvioMeta) -> [TvRatingBadge] {
        let cacheKey = AddonRatingsService.heroRatingsCacheKey(for: item)
        return TvRatingBadge.badges(
            from: AddonRatingsService.heroDisplayRatings(
                for: item,
                fetched: gridHeroRatings[cacheKey] ?? AddonRatingsService.cachedHeroRatings(for: item)
            )
        )
    }

    private func refreshHeroRatingConfigurationIdentity() {
        let current = AddonRatingsService.heroRatingsConfigurationIdentity()
        guard current != heroRatingConfigurationIdentity else { return }
        heroRatingConfigurationIdentity = current
        heroRatingConfigurationRevision &+= 1
    }

    private func metadataStrings(for item: NuvioMeta) -> [String] {
        let typeLabel = item.isSeries
            ? L10n.string("type_series", fallback: "Series")
            : L10n.string("type_movie", fallback: "Movie")
        let genres = Array((item.genres ?? []).prefix(2))
        var list: [String] = [typeLabel]
        list.append(contentsOf: genres)
        if let year = item.year {
            list.append(String(year))
        } else if let runtime = NuvioRuntimeDisplay.formatted(item.runtime) {
            list.append(runtime)
        }
        return list
    }

    @ViewBuilder
    private func heroMetadataRow(_ item: NuvioMeta) -> some View {
        let metadataItems = metadataStrings(for: item)

        HStack(spacing: 8) {
            Image(systemName: item.isSeries ? "tv" : "film")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white.opacity(0.9))

            Text(metadataItems.joined(separator: "  •  "))
                .font(.appFont(size: 19, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))

            if let cert = item.certification, !cert.isEmpty {
                heroBadge(cert)
            } else if let badge = item.statusBadgeLabel, !badge.isEmpty {
                heroBadge(badge)
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 4, y: 2)
    }

    @ViewBuilder
    private func heroBadge(_ text: String) -> some View {
        Text(text)
            .font(.appFont(size: 13, weight: .bold))
            .foregroundColor(.white.opacity(0.95))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(Color.white.opacity(0.35), lineWidth: 1)
            )
    }

    @ViewBuilder
    private func heroActionButtons(_ item: NuvioMeta, playTarget: TvDetailsPlayTarget?) -> some View {
        HStack(spacing: 26) {
            // Primary Button (Watch Now / Play)
            Button {
                onPlay(item)
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 30, weight: .bold))
                        .accessibilityHidden(true)

                    Text(playTarget?.label ?? L10n.string("action_play", fallback: "Play"))
                        .font(.appFont(size: 32, weight: .medium))
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
                .foregroundColor(.black)
                .padding(.horizontal, 44)
                .frame(minWidth: 228, minHeight: 98)
                .frame(height: 98)
                .modifier(TvDetailsGlassBackground(filled: true, shape: Capsule()))
                .shadow(
                    color: .black.opacity(focusedTarget == .play ? 0.35 : 0.18),
                    radius: focusedTarget == .play ? 18 : 7,
                    y: 8
                )
            }
            .buttonStyle(TvHeroActionButtonStyle(onNativeFocusChange: { isFocused in
                nativeFocusTracker.update(target: .play, isFocused: isFocused)
            }))
            .disabled(playTarget?.isPlayable == false)
            .focused($focusedTarget, equals: .play)
            .focusEffectDisabledIfAvailable()
            .scaleEffect(focusedTarget == .play ? 1.08 : 1)
            .animation(.easeOut(duration: 0.14), value: focusedTarget == .play)
            .overlay(alignment: .leading) {
                // Invisible leading focus trap: catches Left press on Play to navigate to previous slide without shifting button layout
                if items.count > 1 {
                    Color.clear
                        .frame(width: 2, height: 98)
                        .offset(x: -16)
                        .focusable()
                        .focused($focusedTarget, equals: .leadingTrap)
                        .focusEffectDisabledIfAvailable()
                        .accessibilityHidden(true)
                }
            }

            // Watchlist / Library Button (+)
            Button {
                toggleLibraryAction(for: item)
            } label: {
                Image(systemName: isInLibraryCache ? "checkmark" : "plus")
                    .font(.system(size: 36, weight: .bold))
                    .foregroundColor(focusedTarget == .watchlist ? .black : .white)
                    .frame(width: 98, height: 98)
                    .modifier(TvDetailsGlassBackground(filled: focusedTarget == .watchlist, shape: Capsule()))
                    .shadow(
                        color: .black.opacity(focusedTarget == .watchlist ? 0.35 : 0.18),
                        radius: focusedTarget == .watchlist ? 18 : 7,
                        y: 8
                    )
            }
            .buttonStyle(TvHeroActionButtonStyle(onNativeFocusChange: { isFocused in
                nativeFocusTracker.update(target: .watchlist, isFocused: isFocused)
            }))
            .focused($focusedTarget, equals: .watchlist)
            .focusEffectDisabledIfAvailable()
            .scaleEffect(focusedTarget == .watchlist ? 1.08 : 1)
            .animation(.easeOut(duration: 0.14), value: focusedTarget == .watchlist)

            // Details / Info Button (ℹ)
            Button {
                onSelect(item)
            } label: {
                Image(systemName: "info")
                    .font(.system(size: 36, weight: .bold))
                    .foregroundColor(focusedTarget == .info ? .black : .white)
                    .frame(width: 98, height: 98)
                    .modifier(TvDetailsGlassBackground(filled: focusedTarget == .info, shape: Capsule()))
                    .shadow(
                        color: .black.opacity(focusedTarget == .info ? 0.35 : 0.18),
                        radius: focusedTarget == .info ? 18 : 7,
                        y: 8
                    )
            }
            .buttonStyle(TvHeroActionButtonStyle(onNativeFocusChange: { isFocused in
                nativeFocusTracker.update(target: .info, isFocused: isFocused)
            }))
            .focused($focusedTarget, equals: .info)
            .focusEffectDisabledIfAvailable()
            .scaleEffect(focusedTarget == .info ? 1.08 : 1)
            .animation(.easeOut(duration: 0.14), value: focusedTarget == .info)

            // Next Slide Button (>)
            if items.count > 1 {
                Button {
                    setIndex((index + 1) % items.count)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundColor(focusedTarget == .next ? .black : .white)
                        .frame(width: 98, height: 98)
                        .modifier(TvDetailsGlassBackground(filled: focusedTarget == .next, shape: Capsule()))
                        .shadow(
                            color: .black.opacity(focusedTarget == .next ? 0.35 : 0.18),
                            radius: focusedTarget == .next ? 18 : 7,
                            y: 8
                        )
                }
                .buttonStyle(TvHeroActionButtonStyle(onNativeFocusChange: { isFocused in
                    nativeFocusTracker.update(target: .next, isFocused: isFocused)
                }))
                .focused($focusedTarget, equals: .next)
                .focusEffectDisabledIfAvailable()
                .scaleEffect(focusedTarget == .next ? 1.08 : 1)
                .animation(.easeOut(duration: 0.14), value: focusedTarget == .next)
                .overlay(alignment: .trailing) {
                    // Invisible trailing focus trap: catches Right press on Next button to advance slide
                    Color.clear
                        .frame(width: 2, height: 98)
                        .offset(x: 16)
                        .focusable()
                        .focused($focusedTarget, equals: .trailingTrap)
                        .focusEffectDisabledIfAvailable()
                        .accessibilityHidden(true)
                }
            }
        }
        .focusSection()
    }

    private func heroSubtitleText(_ item: NuvioMeta) -> String? {
        if isInLibraryCache {
            return L10n.string("details_in_library", fallback: "In your library")
        }
        return "4K Ultra HD • HDR • Dolby Atmos"
    }

    private func updateLibraryStatus() {
        guard let item = activeItem else {
            isInLibraryCache = false
            return
        }
        isInLibraryCache = SelectedLibraryService.isInLibrary(meta: item)
    }

    private func toggleLibraryAction(for item: NuvioMeta) {
        let currentlyInLibrary = SelectedLibraryService.isInLibrary(meta: item)
        if TraktSettingsStore.librarySourceMode != .local && SelectedLibraryService.isSelectedAndAuthenticated {
            // Captured now: the write and its report belong to this profile and account.
            guard let context = SelectedLibraryMutationContext() else { return }
            let desiredMembership = !currentlyInLibrary
            TrackingAddonLibraryChanges.perform(
                desiredMembership,
                meta: item,
                owner: .init(context: context),
                mutation: { await SelectedLibraryService.setWatchlist(item, isInWatchlist: desiredMembership, context: context) },
                completion: { _ in updateLibraryStatus() }
            )
        } else {
            let isInLibrary = LibraryStore.toggle(meta: item)
            TrackingAddonService.sendLibraryMembership(isInLibrary, meta: item)
            updateLibraryStatus()
        }
    }

    private func setIndex(_ newIndex: Int) {
        withAnimation(.easeInOut(duration: 0.30)) {
            selectedIndex = newIndex
        }
    }
}

struct CachedHeroLogo: View {
    let url: String
    let title: String
    /// The title's whole name under its logo: AniList's logo is the series', so a second
    /// season would otherwise look like its first.
    var nameBelow: String? = nil
    var logoMaxHeight: CGFloat = 136

    @State private var image: UIImage?
    /// The part of `image` that is logo, without its transparent margins.
    @State private var visibleRect: CGRect?
    @State private var outgoingVisibleRect: CGRect?
    @State private var loadedURL: String?
    @State private var outgoingImage: UIImage?
    @State private var outgoingOpacity = 0.0
    @State private var imageOpacity = 1.0

    private var showsLogoImage: Bool {
        image != nil || outgoingImage != nil
    }

    private static let logoMaxWidth: CGFloat = 520

    /// `image` offset so that its `visible` part fills a frame of the size HeroLogoLayout
    /// gives that shape.
    @ViewBuilder
    private func logo(_ image: UIImage, visible: CGRect?) -> some View {
        let whole = CGRect(origin: .zero, size: image.size)
        let shown = visible.flatMap { $0.isEmpty ? nil : $0 } ?? whole
        if shown.width > 0, shown.height > 0 {
            let size = HeroLogoLayout.size(
                aspect: shown.width / shown.height,
                maxWidth: Self.logoMaxWidth,
                maxHeight: logoMaxHeight
            )
            let scale = size.width / shown.width
            Image(uiImage: image)
                .resizable()
                .frame(width: whole.width * scale, height: whole.height * scale)
                .offset(x: -shown.minX * scale, y: -shown.minY * scale)
                // No clip needed: the image outside the visible part is transparent.
                .frame(width: size.width, height: size.height, alignment: .topLeading)
        } else {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
        }
    }

    var body: some View {
        // Each logo is trimmed of its transparent margins and drawn at the same visual
        // area within 520×logoMaxHeight (HeroLogoLayout), so logos from different
        // sources match in size and share one baseline and left edge. The frame is the
        // logo's own size, so a short wordmark leaves no dead band under the title
        // before the first catalog row; text fallback must not reserve that slot either.
        Group {
            if showsLogoImage {
                VStack(alignment: .leading, spacing: 10) {
                    ZStack(alignment: .bottomLeading) {
                        if let outgoingImage {
                            logo(outgoingImage, visible: outgoingVisibleRect)
                                .opacity(outgoingOpacity)
                        }
                        if let image {
                            logo(image, visible: visibleRect)
                                .opacity(imageOpacity)
                                .id(loadedURL)
                        }
                    }
                    .frame(maxWidth: Self.logoMaxWidth, maxHeight: logoMaxHeight, alignment: .bottomLeading)

                    if let nameBelow, !nameBelow.isEmpty {
                        // Whole, on up to two lines; a very long name gets a smaller font
                        // rather than an ellipsis.
                        Text(nameBelow)
                            .font(.appFont(size: 28, weight: .semibold))
                            .foregroundColor(.white.opacity(0.92))
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                            .fixedSize(horizontal: false, vertical: true)
                            .shadow(color: .black.opacity(0.6), radius: 6, y: 3)
                            .frame(maxWidth: 620, alignment: .leading)
                    }
                }
            } else {
                Text(title)
                    .font(.appFont(size: 54, weight: .bold))
                    .lineLimit(2)
                    .foregroundColor(.white)
            }
        }
        .task(id: url) {
            guard url != loadedURL, let imageURL = URL(string: url) else {
                outgoingImage = nil
                outgoingOpacity = 0
                return
            }
            guard let loaded = await BackdropImageCache.shared.image(for: imageURL) else {
                guard !Task.isCancelled else { return }
                image = nil
                loadedURL = nil
                outgoingImage = nil
                outgoingOpacity = 0
                return
            }
            let visible = await HeroLogoLayout.visibleRect(of: loaded, for: url)
            guard !Task.isCancelled else { return }
            let previousImage = image
            if previousImage != nil {
                outgoingImage = previousImage
                outgoingVisibleRect = visibleRect
                outgoingOpacity = 1
            }
            image = loaded
            visibleRect = visible
            loadedURL = url
            imageOpacity = previousImage == nil ? 1 : 0

            withAnimation(.easeInOut(duration: 0.14)) {
                imageOpacity = 1
                outgoingOpacity = 0
            }

            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled, loadedURL == url else { return }
            outgoingImage = nil
            outgoingOpacity = 0
        }
    }
}

struct TVHeroMetaLine: View {
    let meta: NuvioMeta
    /// "S1 E3 · Title" for a series in progress; replaces the type/runtime
    /// items so the line reads "S1 E3 · Title • Crime • 2026–".
    var episodeLine: String? = nil
    var continueItem: ContinueWatchingItem? = nil
    @AppStorage(SettingsKey.showFullDates) private var showFullDates = true
    @AppStorage(SettingsKey.homeHeroRatingsEnabled) private var homeHeroRatingsEnabled = true
    @AppStorage(SettingsKey.continueWatchingEpisodeRatings) private var continueWatchingEpisodeRatings = AddonRatingsService.defaultEpisodeRatingsOption
    @State private var fetchedRatings: [NuvioExternalRating]?
    /// Which profile/settings/title `fetchedRatings` belong to, so a reused view never
    /// shows the previous title's scores.
    @State private var fetchedRatingsKey: String?
    @State private var fetchedTitleFallbackRatings: [NuvioExternalRating]?
    @State private var fetchedTitleFallbackRatingsKey: String?
    @State private var heroRatingConfigurationIdentity = AddonRatingsService.heroRatingsConfigurationIdentity()
    @State private var heroRatingConfigurationRevision = 0
    @Environment(\.colorSchemeContrast) private var contrast

    private var isEpisodeRatingsEnabled: Bool {
        AddonRatingsService.episodeRatingsChoice() != "None"
    }

    private var targetEpisodeVideo: NuvioVideo? {
        guard isEpisodeRatingsEnabled, meta.isSeries, let continueItem else { return nil }
        if let video = continueItem.episodeVideo, video.rating != nil {
            return video
        }
        if let numbers = continueItem.episodeNumbers {
            if let video = meta.videos?.first(where: { $0.season == numbers.season && $0.episode == numbers.episode }) {
                return video
            }
        }
        return continueItem.episodeVideo
    }

    private var episodeRatingsIdentifier: String? {
        guard isEpisodeRatingsEnabled, meta.isSeries, let continueItem,
              let numbers = continueItem.episodeNumbers else { return nil }
        if let video = targetEpisodeVideo {
            return meta.canonicalEpisodeStreamId(for: video)
        }
        let baseId = NuvioMeta.canonicalImdbID(from: meta.imdbId ?? meta.id) ?? meta.streamId
        return "\(baseId):\(numbers.season):\(numbers.episode)"
    }

    var body: some View {
        let values = [
            episodeLine ?? meta.localizedTypeLabel,
            meta.genres?.first,
            episodeLine == nil ? formattedRuntime : nil,
            episodeLine == nil ? releaseDate : (meta.releaseInfo ?? meta.year.map(String.init))
        ].compactMap { $0 }.filter { !$0.isEmpty }

        let badge = meta.statusBadgeLabel
        let isEpisodeMode = episodeRatingsIdentifier != nil
        let episodeId = episodeRatingsIdentifier
        // Include the active profile and rating settings: catalog enrichment can add IDs, and
        // provider/order changes must not reuse a fetch made under the previous configuration.
        let ratingsKey = isEpisodeMode
            ? AddonRatingsService.heroEpisodeRatingsCacheKey(for: episodeId!)
            : AddonRatingsService.heroRatingsCacheKey(for: meta)
        let titleRatingsKey = AddonRatingsService.heroRatingsCacheKey(for: meta)
        let fetched = fetchedRatingsKey == ratingsKey ? fetchedRatings : nil
        let fetchedTitleFallback = fetchedTitleFallbackRatingsKey == titleRatingsKey ? fetchedTitleFallbackRatings : nil
        let cached: [NuvioExternalRating]? = {
            guard homeHeroRatingsEnabled else { return nil }
            if isEpisodeMode {
                return HomeHeroRatingsCache.shared.cachedRatings(for: ratingsKey)
            }
            return AddonRatingsService.cachedHeroRatings(for: meta)
        }()
        let cachedTitleFallback = homeHeroRatingsEnabled ? AddonRatingsService.cachedHeroRatings(for: meta) : nil
        let ratingBadges: [TvRatingBadge] = {
            guard homeHeroRatingsEnabled else { return [] }
            if isEpisodeMode {
                return TvRatingBadge.badges(from: AddonRatingsService.heroEpisodeDisplayRatings(
                    for: meta,
                    video: targetEpisodeVideo,
                    fetched: fetched ?? cached,
                    fallbackRatings: fetchedTitleFallback ?? cachedTitleFallback
                ))
            } else {
                return TvRatingBadge.badges(from: AddonRatingsService.heroDisplayRatings(for: meta, fetched: fetched ?? cached))
            }
        }()
        let ratingsPending = homeHeroRatingsEnabled && fetched == nil && cached == nil
        let primaryValues = values
        let showSecondLine = badge != nil || !ratingBadges.isEmpty || ratingsPending
        // An empty `Text("")` still consumes a full line height and, with the
        // hero VStack spacing, opens a dead gap between the title and the first
        // catalog row (e.g. "The Chi" → "gg"). Collapse entirely when blank.
        let hasPrimary = !primaryValues.isEmpty

        Group {
            if hasPrimary || showSecondLine {
                VStack(alignment: .leading, spacing: 10) {
                    if hasPrimary {
                        Text(primaryValues.joined(separator: "  •  "))
                            .font(.appFont(size: 22, weight: .semibold))
                            .foregroundColor(.white.opacity(contrast.secondaryTextOpacity(0.66)))
                            .lineLimit(1)
                    }

                    // Status metadata stays visible when ratings are disabled.
                    if showSecondLine {
                        HStack(spacing: 14) {
                            if let badge {
                                Text(badge)
                                    .font(.appFont(size: 17, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.88))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .stroke(Color.white.opacity(0.45), lineWidth: 1.5)
                                    )
                            }

                            if homeHeroRatingsEnabled {
                                TvHeroRatingsRow(badges: ratingBadges, iconHeight: 26, fontSize: 22)
                            }
                        }
                        .frame(minHeight: homeHeroRatingsEnabled ? 34 : nil, alignment: .leading)
                    }
                }
            }
        }
        .task(id: "\(ratingsKey)-\(titleRatingsKey)-\(homeHeroRatingsEnabled)-\(heroRatingConfigurationIdentity)-\(heroRatingConfigurationRevision)") {
            guard homeHeroRatingsEnabled else { return }
            let expectedProfileID = ProfileSettings.activeProfileID
            let expectedRatingsKey = ratingsKey
            if isEpisodeMode, let episodeId {
                let episodeRatings: [NuvioExternalRating]
                if let cached = HomeHeroRatingsCache.shared.cachedRatings(for: expectedRatingsKey) {
                    episodeRatings = cached
                } else {
                    if let tmdbId = meta.tmdbId {
                        await SeriesGraphRatingsService.shared.registerTmdbId(tmdbId, forImdbId: meta.id)
                        if let imdb = meta.imdbId {
                            await SeriesGraphRatingsService.shared.registerTmdbId(tmdbId, forImdbId: imdb)
                        }
                    }
                    episodeRatings = await AddonRatingsService.fetchRatingsForEpisode(episodeId: episodeId)
                    guard !Task.isCancelled,
                          homeHeroRatingsEnabled,
                          ProfileSettings.activeProfileID == expectedProfileID,
                          AddonRatingsService.heroEpisodeRatingsCacheKey(for: episodeId) == expectedRatingsKey else { return }
                    HomeHeroRatingsCache.shared.setRatings(episodeRatings, for: expectedRatingsKey)
                }
                guard !Task.isCancelled,
                      homeHeroRatingsEnabled,
                      ProfileSettings.activeProfileID == expectedProfileID,
                      AddonRatingsService.heroEpisodeRatingsCacheKey(for: episodeId) == expectedRatingsKey else { return }
                fetchedRatings = episodeRatings
                fetchedRatingsKey = expectedRatingsKey

                if !AddonRatingsService.heroHasEnabledEpisodeRatings(video: targetEpisodeVideo, fetched: episodeRatings) {
                    if let titleRatings = AddonRatingsService.cachedHeroRatings(for: meta) {
                        fetchedTitleFallbackRatings = titleRatings
                        fetchedTitleFallbackRatingsKey = titleRatingsKey
                    } else {
                        let titleRatings = await AddonRatingsService.fetchHeroRatings(for: meta)
                        guard !Task.isCancelled,
                              homeHeroRatingsEnabled,
                              ProfileSettings.activeProfileID == expectedProfileID,
                              AddonRatingsService.heroRatingsCacheKey(for: meta) == titleRatingsKey else { return }
                        fetchedTitleFallbackRatings = titleRatings
                        fetchedTitleFallbackRatingsKey = titleRatingsKey
                    }
                }
            } else {
                guard AddonRatingsService.heroNeedsFetchedRatings(source: AddonRatingsService.heroAllRatingsSource, meta: meta) else { return }
                if let cached = AddonRatingsService.cachedHeroRatings(for: meta) {
                    // Keep them here too, so the row survives the cache entry expiring.
                    fetchedRatings = cached
                    fetchedRatingsKey = expectedRatingsKey
                    return
                }
                let ratings = await AddonRatingsService.fetchHeroRatings(for: meta)
                guard !Task.isCancelled,
                      homeHeroRatingsEnabled,
                      ProfileSettings.activeProfileID == expectedProfileID,
                      AddonRatingsService.heroRatingsCacheKey(for: meta) == expectedRatingsKey else { return }
                fetchedRatings = ratings
                fetchedRatingsKey = expectedRatingsKey
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AddonRatingsService.ratingsConfigurationChangedNotification).receive(on: RunLoop.main)) { _ in
            refreshHeroRatingConfigurationIdentity()
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            refreshHeroRatingConfigurationIdentity()
        }
    }

    private func refreshHeroRatingConfigurationIdentity() {
        let current = AddonRatingsService.heroRatingsConfigurationIdentity()
        guard current != heroRatingConfigurationIdentity else { return }
        heroRatingConfigurationIdentity = current
        heroRatingConfigurationRevision &+= 1
    }

    private var formattedRuntime: String? {
        NuvioRuntimeDisplay.formatted(meta.runtime)
    }

    private var releaseDate: String? {
        if showFullDates, let released = meta.released, !released.isEmpty {
            return NuvioDateDisplay.formattedDate(released)
        }
        return meta.year.map(String.init)
    }
}


private struct TVLoadingView: View {
    @AppStorage(SettingsKey.theme) private var theme = SettingsAccent.white.rawValue

    var body: some View {
        ProgressView()
            .progressViewStyle(.circular)
            .tint(SettingsAccent.color(for: theme))
            .scaleEffect(1.8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .focusable(true)
    }
}

private struct TVErrorView: View {
    let message: String
    let onRetry: () -> Void
    @FocusState private var retryFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.string("catalog_load_failed", fallback: "Catalog failed"))
                .font(.largeTitle.bold())
            Text(message)
                .font(.title3)
                .foregroundColor(.white.opacity(0.68))
            Button(L10n.string("action_retry", fallback: "Retry"), action: onRetry)
                .buttonStyle(.borderedProminent)
                .focused($retryFocused)
        }
        .foregroundColor(.white)
        .padding(.leading, TVLayout.contentLeading)
        .frame(maxWidth: .infinity, minHeight: 560, alignment: .leading)
        // Make the retry button the focus target. Without an explicit focus
        // section + default focus the engine has nowhere to land in a driven
        // context (e.g. a collection tab after all catalogs fail), so Retry
        // stayed unreachable.
        .focusSection()
        .defaultFocusIfAvailable($retryFocused, enabled: true, priority: .userInitiated)
        .onAppear { retryFocused = true }
    }
}

extension Color {
    static let tvBackground = Color(red: 0.015, green: 0.015, blue: 0.018)
    static let tvCard = Color(red: 0.105, green: 0.108, blue: 0.115)
    static let tvAccent = Color(red: 0.94, green: 0.13, blue: 0.13)

    /// App body background. AMOLED forces pure black; otherwise the selected
    /// background tint (Settings → Appearance → App Background) is used.
    static func nuvioBackground(amoled: Bool, body: String = SettingsBackground.charcoal.rawValue) -> Color {
        amoled ? .black : SettingsBackground.color(for: body)
    }

    /// Builds a color from a `#RRGGBB` (or `RRGGBB`) hex string. Falls back to
    /// white for malformed input. Used by the subtitle styling swatches/preview.
    init(hex: String) {
        let raw = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        var value: UInt64 = 0xFFFFFF
        Scanner(string: String(raw.prefix(6))).scanHexInt64(&value)
        self.init(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }
}

extension String {
    /// Inserts a hard line break after every `n` whitespace-separated words, so
    /// long descriptions wrap at a fixed word count (hero + details on tvOS).
    func wrappedEveryNWords(_ n: Int) -> String {
        guard n > 0 else { return self }
        let words = split(whereSeparator: { $0.isWhitespace })
        guard words.count > n else { return self }

        var lines: [String] = []
        var index = 0
        while index < words.count {
            let end = Swift.min(index + n, words.count)
            lines.append(words[index..<end].joined(separator: " "))
            index += n
        }
        return lines.joined(separator: "\n")
    }
}
