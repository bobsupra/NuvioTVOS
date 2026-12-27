//
//  NuvioSyncService.swift
//  NuvioTV
//
//  Nuvio API profile, settings, library, watched, and progress sync for tvOS.
//  Mirrors the Android TV app's account contract over URLSession.
//

import Combine
import CoreFoundation
import Foundation
import UIKit

enum NuvioDeviceRegistrationCapability {
    private static let unsupportedClientMessage = "Unsupported Nuvio client"

    static var clientVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    static func accountVersionKey(accountId: String, clientVersion: String) -> String {
        "\(accountId)|\(clientVersion)"
    }

    static func isExplicitlyUnsupported(_ error: Error) -> Bool {
        guard let authError = error as? AuthError else { return false }
        return authError.message.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(unsupportedClientMessage, options: .caseInsensitive) == .orderedSame
    }
}

/// Lossless snapshots for UserDefaults settings observed by the sync manager.
/// UserDefaults accepts property-list values, including Data whose description
/// may omit bytes from the middle of a large value.
enum ProfileSettingsSnapshot {
    static func capture(for profileId: String?) -> [String: Any] {
        let defaults = profileId.map { ProfileSettings.store(for: $0) } ?? ProfileSettings.current
        var snapshot: [String: Any] = [:]
        for key in SettingsKey.all {
            guard key != SettingsKey.accountSyncWatchState,
                  !SettingsKey.deviceLocal.contains(key),
                  !SettingsKey.syncedViaAddonRPC.contains(key),
                  key != SettingsKey.streamBadgeRules else { continue }
            if let value = defaults.object(forKey: key) {
                snapshot[key] = value
            }
        }
        // Usenet keeps its keys apart from SettingsKey; it syncs only when the
        // profile opts in, which the export decides.
        for key in UsenetSettings.syncObservedKeys {
            if let value = defaults.object(forKey: key) {
                snapshot[key] = value
            }
        }
        // Plugin settings, the same way (PluginSettingsSync).
        for key in PluginSettingsSync.syncObservedKeys {
            if let value = defaults.object(forKey: key) {
                snapshot[key] = value
            }
        }
        // AIOStreams in Nuvio: the Apple TV's own keys; synced only when
        // chosen, which the export decides (AIOSettingsSync).
        for (key, value) in AIOSettingsSync.observedValues() {
            snapshot[key] = value
        }
        return snapshot
    }

    static func areEqual(_ lhs: [String: Any], _ rhs: [String: Any]) -> Bool {
        guard lhs.keys.count == rhs.keys.count else { return false }
        return lhs.allSatisfy { key, value in
            guard let other = rhs[key] else { return false }
            return valuesAreEqual(value, other)
        }
    }

    private static func valuesAreEqual(_ lhs: Any, _ rhs: Any) -> Bool {
        if let left = lhs as? Data {
            guard let right = rhs as? Data else { return false }
            return left == right
        }
        if let left = lhs as? [Any] {
            guard let right = rhs as? [Any], left.count == right.count else { return false }
            return zip(left, right).allSatisfy { valuesAreEqual($0.0, $0.1) }
        }
        if let left = lhs as? [String: Any] {
            guard let right = rhs as? [String: Any] else { return false }
            return areEqual(left, right)
        }
        if let left = lhs as? String {
            guard let right = rhs as? String else { return false }
            return left == right
        }
        if let left = lhs as? Date {
            guard let right = rhs as? Date else { return false }
            return left == right
        }
        if let left = lhs as? NSNumber, let right = rhs as? NSNumber {
            let leftIsBoolean = CFGetTypeID(left) == CFBooleanGetTypeID()
            let rightIsBoolean = CFGetTypeID(right) == CFBooleanGetTypeID()
            return leftIsBoolean == rightIsBoolean && left == right
        }
        if let left = lhs as? NSObject, let right = rhs as? NSObject {
            return type(of: left) == type(of: right) && left.isEqual(right)
        }
        return false
    }
}

/// Starts the account pull an idle refresh asks for, or holds it until the player closes.
@MainActor
final class IdleAccountRefresh {
    private let player: FullScreenPlayback
    private var playerClosed: AnyCancellable?

    init(player: FullScreenPlayback = .shared) {
        self.player = player
    }

    func request(isDue: @escaping (_ isPlayerOpen: Bool) -> Bool, pull: @escaping () -> Void) {
        if isDue(player.isOpen) {
            pull()
        } else if isDue(false) {
            // Asked again then: the account may have been pulled or changed meanwhile.
            playerClosed = player.$isOpen.first { !$0 }.sink { _ in
                if isDue(false) { pull() }
            }
        }
    }
}

/// A flag one thread sets and another clears, for coalescing work that is queued across threads.
final class PendingSettingsChangeCheck: @unchecked Sendable {
    private let lock = NSLock()
    private var isPending = false

    /// True when the caller should queue the work; false when one is queued already.
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isPending else { return false }
        isPending = true
        return true
    }

    func release() {
        lock.lock()
        isPending = false
        lock.unlock()
    }
}

/// What a push asks of `UIApplication` to keep running once the app has left the front.
protocol BackgroundTaskHost: AnyObject {
    func beginBackgroundTask(
        withName taskName: String?,
        expirationHandler handler: (@MainActor @Sendable () -> Void)?
    ) -> UIBackgroundTaskIdentifier
    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier)
}

extension UIApplication: BackgroundTaskHost {}

/// One background task, ended once: by the push it covers or by the system, whichever comes first.
@MainActor
private final class PushBackgroundTask {
    private let host: BackgroundTaskHost
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(host: BackgroundTaskHost) {
        self.host = host
        identifier = host.beginBackgroundTask(withName: "NuvioSync.push") { self.end() }
    }

    func end() {
        guard identifier != .invalid else { return }
        host.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

@MainActor
final class NuvioSyncManager: ObservableObject {
    /// Posted by the Settings add-on list after an order/enabled-state change.
    /// The object is `[StreamAddonPreference]`, with `[String]` accepted for the
    /// old reorder-only path. Producers must include the profile that was edited.
    nonisolated static let addonOrderChangedNotification = Notification.Name("nuvio.tv.addons.orderChanged")
    nonisolated static let addonEditedProfileIdUserInfoKey = "profileId"
    /// Posted after an account pull has applied every profile-scoped Home input.
    /// Revision counters publish individual changes, while this completion
    /// signal guarantees one final catalog rebuild on slower physical devices.
    static let homeContentSyncedNotification = Notification.Name("nuvio.tv.homeContentSynced")
    /// Short, non-sensitive status strings shown only when Home content is
    /// missing on a physical Apple TV.
    static private(set) var addonSyncDiagnostic = "not pulled"
    static private(set) var progressSyncDiagnostic = "not pulled"
    static private(set) var catalogSettingsSyncDiagnostic = "not pulled"
    static private(set) var accountSyncDiagnostic = "not started"

    nonisolated static func mergeHomeCatalogItems(
        local: [[String: Any]],
        remote: [[String: Any]]
    ) -> [[String: Any]] {
        NuvioAPIClient.mergeHomeCatalogItems(local: local, remote: remote)
    }

    @discardableResult
    nonisolated static func applyHomeCatalogSettings(
        _ payload: HomeCatalogSyncPayload,
        localProfileId: String
    ) -> Bool {
        NuvioAPIClient().applyHomeCatalogSettings(payload, localProfileId: localProfileId)
    }

    /// True from sign-in until the first profile pull has been applied (or the
    /// pull fails), so the who's-watching screen can wait for real profile
    /// names instead of rendering local stubs.
    @Published private(set) var isPullingAccountProfiles = false
    @Published private(set) var profileSyncError: String?
    /// Persistent Home input versions. Unlike a one-shot notification, the
    /// latest values are still visible when Home mounts after account sync.
    @Published private(set) var homeCatalogRevision: UInt = 0
    @Published private(set) var homeCollectionsRevision: UInt = 0

    private let client = NuvioAPIClient()

    /// Full remote addon rows from the last pull — including disabled add-ons
    /// and custom names that tvOS doesn't render. `sync_push_addons` replaces
    /// the whole set, so a reorder must round-trip these untouched.
    private var lastPulledAddonRows: [RemoteAddon] = []
    private var providerCredentialPushTask: Task<Void, Never>?

    // These are lifetime dependencies, not callbacks. Retaining them guarantees
    // that a delayed sync always sees the same live profile storage attached by
    // the SwiftUI root. The root owns all three objects, and neither dependency
    // points back to this manager, so this creates no retain cycle.
    private var authManager: AuthManager?
    private var profileViewModel: ProfileViewModel?
    struct SyncPushScope: OptionSet, Sendable {
        let rawValue: Int
        static let settings = SyncPushScope(rawValue: 1 << 0)
        static let library  = SyncPushScope(rawValue: 1 << 1)
        static let watched  = SyncPushScope(rawValue: 1 << 2)
        static let progress = SyncPushScope(rawValue: 1 << 3)
        static let all: SyncPushScope = [.settings, .library, .watched, .progress]
    }

    /// What each account+profile was asked to push and has not sent. It outlives
    /// `pendingPushScopes`, which a push empties before it succeeds and a profile switch drops.
    struct UnsentPushes {
        private var scopes: [String: SyncPushScope] = [:]

        mutating func add(_ scope: SyncPushScope, for key: String) {
            scopes[key, default: []].formUnion(scope)
        }

        /// A part `queued` again during its upload stays unsent.
        mutating func markSent(_ scope: SyncPushScope, for key: String, queued: SyncPushScope) {
            scopes[key]?.subtract(scope.subtracting(queued))
        }

        /// What a complete pull leaves to push: everything the first time, then only what is unsent.
        func scopesToPush(afterPullFor key: String, isFirst: Bool) -> SyncPushScope {
            isFirst ? .all : scopes[key] ?? []
        }
    }

    static let defaultPushDelay: TimeInterval = 1.5
    static let progressHeartbeatInterval: TimeInterval = 30.0

    var pendingPushScopes: SyncPushScope = []
    private var unsentPushes = UnsentPushes()
    /// How many times a profile switch dropped `pendingPushScopes`.
    private var droppedQueueCount = 0
    var isPushExecuting = false
    lazy var backgroundTasks: BackgroundTaskHost = UIApplication.shared
    private var observers: [NSObjectProtocol] = []
    private var pullTask: Task<Void, Never>?
    private var pushTask: Task<Void, Never>?
    private var pushTaskDeadline: Date?
    private var homeCatalogPushTask: Task<Void, Never>?
    private var profileEditSyncEpoch: UInt = 0
    private var profileSelectionRefreshTask: Task<Void, Never>?
    private var profileSelectionRefreshGeneration: UInt = 0
    var completedInitialPullKeys: Set<String> = []
    /// Tracks `(userId:remoteProfileId)` keys whose `pullAddons` + `applyAddons`
    /// completed in this session. Full-replace `sync_push_addons` writes are
    /// gated on this so an edit before the initial add-on pull lands can never
    /// overwrite the server's add-on list with an empty or incomplete local set.
    var completedAddonPullKeys: Set<String> = []
    /// When each account+profile last finished a pull, so a screen re-entry can
    /// tell "the user came back" from "the data is old".
    var lastCompletedPullAt: [String: Date] = [:]
    /// Mirrors the Android client's force-resync floor. Short enough that a
    /// change made on a phone shows up on the next screen change, long enough
    /// that walking between tabs costs nothing.
    private static let minimumRefreshInterval: TimeInterval = 30
    /// Which account+profile the in-flight pull belongs to, so a request for the
    /// same one can queue while a request for a different one still preempts it.
    private var activePullKey: String?
    /// A refresh that arrived while a pull was running, replayed on completion.
    private var pendingResyncRequested = false
    private let idleRefresh = IdleAccountRefresh()
    /// Explicit force requests must replay without the passive refresh floor.
    private var pendingForcedResyncKey: String?
    private var automaticAccountPullRetryCount = 0
    /// The backend uses this heartbeat to show the Apple TV under the account's
    /// linked devices. Keep it well below the server's stale-device window,
    /// without adding a request to every foreground refresh.
    private var lastDeviceRegistrationAt: Date?
    private var unsupportedDeviceRegistrationKey: String?
    private static let deviceRegistrationInterval: TimeInterval = 15 * 60
    /// Identifies the pull that currently owns `pullTask` and the post-login
    /// loading gate. A cancelled pull can unwind after its replacement starts;
    /// without an ownership token, that stale task can reveal the local Guest
    /// while the replacement is still downloading the account.
    private var pullGeneration: UInt = 0
    private var observedAuthUserId: String?
    private var observedActiveProfileId: String?
    var isApplyingRemote = false
    /// Profile-list application can publish `activeProfile` synchronously. Keep
    /// that internal refresh distinct from a real user switch while the rest of
    /// a (potentially long) remote-data pull is in progress.
    private var isApplyingRemoteProfiles = false
    private var didAttach = false
    private var lastKnownSettingsSnapshot: [String: Any] = [:]
    /// Whether a settings-change check is already queued for the main actor. Claimed on whichever
    /// thread wrote the defaults, released by the queued check.
    private let settingsChangeCheck = PendingSettingsChangeCheck()
    private var lastObservedNuvioWatchedGeneration = WatchedStore.nuvioSyncChangeGeneration

    /// Off by default under XCTest (see `attach`). A test of the pull turns on the pull and
    /// the upload of local snapshots; the other uploads stay off there.
    private let isEnabled: Bool
    private let bootstrapRetryDelays: [UInt64]

    init(
        isEnabled: Bool = NSClassFromString("XCTestCase") == nil,
        bootstrapRetryDelays: [UInt64] = [0, 1, 2, 3, 4, 5]
    ) {
        self.isEnabled = isEnabled
        self.bootstrapRetryDelays = bootstrapRetryDelays
    }

    private func snapshotSettingsKeys(for profileId: String?) -> [String: Any] {
        ProfileSettingsSnapshot.capture(for: profileId)
    }

    deinit {
        pullTask?.cancel()
        pushTask?.cancel()
        homeCatalogPushTask?.cancel()
        profileSelectionRefreshTask?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// The attached manager, for the few callers that need to reach sync from
    /// outside the view tree. Weak so the root owning it stays authoritative.
    @MainActor static private(set) weak var current: NuvioSyncManager?

    func attach(authManager: AuthManager, profileViewModel: ProfileViewModel) {
        // Never attach the live app's sync manager to a signed-in account during
        // XCTest runs, where unit tests mutate UserDefaults / ProfileSettings on
        // the active profile in the same test-host process.
        guard isEnabled else { return }
        // `onAppear` may run again after SwiftUI rebuilds the root. Refresh the
        // dependencies even though notification observers only attach once.
        self.authManager = authManager
        self.profileViewModel = profileViewModel
        Self.current = self
        profileViewModel.configureRemotePinVerifier { [weak self] profileId, pin in
            guard let self else {
                throw AuthError(message: "PIN verification is unavailable.")
            }
            return try await self.verifyRemoteProfilePin(profileId: profileId, pin: pin)
        }
        guard !didAttach else { return }
        didAttach = true

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: ProfileManager.profilesChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.schedulePush(scope: .settings) }
        })
        observers.append(center.addObserver(
            forName: LibraryStore.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.schedulePush(scope: .library) }
        })
        observers.append(center.addObserver(
            forName: WatchedStore.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let generation = WatchedStore.nuvioSyncChangeGeneration
            Task { @MainActor in
                guard let self,
                      generation != self.lastObservedNuvioWatchedGeneration else { return }
                self.lastObservedNuvioWatchedGeneration = generation
                self.schedulePush(scope: .watched)
            }
        })
        observers.append(center.addObserver(
            forName: ContinueWatchingStore.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.schedulePush(scope: .progress, delay: Self.progressHeartbeatInterval) }
        })
        observers.append(center.addObserver(
            forName: ContinueWatchingDismissStore.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.schedulePush(scope: .settings, delay: 1.5) }
        })
        observers.append(center.addObserver(
            forName: ProfileSettings.settingsChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.schedulePush(scope: .settings) }
        })
        observers.append(center.addObserver(
            forName: StreamBadgeSettingsStore.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.schedulePush(scope: .settings) }
        })
        // UserDefaults writes can hold a store lock; this Task hops to MainActor without blocking the posting thread.
        observers.append(center.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self, settingsChangeCheck] _ in
            // One check for a burst of writes. Every write used to queue its own main-actor task,
            // and each task read about 300 keys and deep-compared them with the last snapshot.
            // The check that is already queued sees every write made before it runs.
            guard settingsChangeCheck.claim() else { return }
            Task { @MainActor [weak self] in
                // Released before the snapshot is read, so a write that lands after it asks again.
                settingsChangeCheck.release()
                guard let self, !self.isApplyingRemote else { return }
                let currentSnapshot = self.snapshotSettingsKeys(for: self.observedActiveProfileId)
                guard !ProfileSettingsSnapshot.areEqual(currentSnapshot, self.lastKnownSettingsSnapshot) else { return }
                self.lastKnownSettingsSnapshot = currentSnapshot
                self.schedulePush(scope: .settings)
            }
        })
        observers.append(center.addObserver(
            forName: Self.addonOrderChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let profileId = notification.userInfo?[Self.addonEditedProfileIdUserInfoKey] as? String else { return }
            let preferences: [StreamAddonPreference]
            if let postedPreferences = notification.object as? [StreamAddonPreference] {
                preferences = postedPreferences
            } else {
                let urls = notification.object as? [String] ?? []
                preferences = urls.map { StreamAddonPreference(url: $0, enabled: true) }
            }
            Task { @MainActor [weak self] in
                guard let self,
                      self.profileViewModel?.activeProfile?.id == profileId,
                      ProfileSettings.activeProfileID == profileId else { return }
                self.homeCatalogRevision &+= 1
                self.pushAddonPreferences(preferences, originatingProfileId: profileId)
                self.scheduleHomeCatalogPush()
            }
        })
        observers.append(center.addObserver(
            forName: PluginStore.repositoriesChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let profileId = notification.userInfo?[PluginStore.profileIdUserInfoKey] as? String else { return }
            Task { @MainActor [weak self] in
                guard let self,
                      self.profileViewModel?.activeProfile?.id == profileId,
                      ProfileSettings.activeProfileID == profileId else { return }
                self.pushPluginRepositories(originatingProfileId: profileId)
            }
        })
        observers.append(center.addObserver(
            forName: CollectionsStore.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.homeCollectionsRevision &+= 1
            }
        })
        // The AIOStreams addon comes and goes with AIOStreams
        // (it starts after Nuvio). Home loads its catalogs again; nothing is
        // pushed, as the addon exists on this Apple TV only.
        observers.append(center.addObserver(
            forName: AIOStreamsHost.addonChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.homeCatalogRevision &+= 1
            }
        })
        observers.append(center.addObserver(
            forName: CollectionsStore.locallyEditedNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let raw = notification.object as? [[String: Any]] ?? []
            guard let profileId = notification.userInfo?[CollectionsStore.editedProfileIdUserInfoKey] as? String else { return }
            Task { @MainActor in
                self?.pushCollectionsEdit(raw, originatingProfileId: profileId)
            }
        })

        // `AuthManager` restores its persisted session synchronously in init.
        // SwiftUI can therefore deliver the current auth/profile publishers
        // before this manager's `onAppear` attachment runs. Reconcile their
        // snapshots now so a restored account cannot miss its only startup
        // pull and leave Home showing local defaults until auth changes again.
        observedActiveProfileId = profileViewModel.activeProfile?.id
        lastKnownSettingsSnapshot = snapshotSettingsKeys(for: observedActiveProfileId)
        authStateChanged(authManager.authState)
    }

    /// Bumps the Home catalog input version after a local change to which rows
    /// Home shows (Settings → Home Catalogs). Home keys its load on this
    /// revision, so a hidden row disappears — and a restored one is fetched
    /// again — without waiting for an account pull to publish the same change.
    func noteHomeCatalogSettingsChangedLocally() {
        homeCatalogRevision &+= 1
        scheduleHomeCatalogPush()
    }

    /// Marks Show Catalog Type as changed on this Apple TV, so the next
    /// catalog push sends it.
    static let showCatalogTypePendingKey = "nuvio.tv.sync.showCatalogTypePending"

    func noteShowCatalogTypeChangedLocally() {
        ProfileSettings.current.set(true, forKey: Self.showCatalogTypePendingKey)
        noteHomeCatalogSettingsChangedLocally()
    }

    /// Debounces Home layout edits so moving a row several times only sends the
    /// final order. The initial account pull must finish first; otherwise a
    /// local snapshot could replace remote settings that tvOS has not loaded.
    private func scheduleHomeCatalogPush() {
        guard !isApplyingRemote,
              AuthConfig.isConfigured,
              authManager?.isAuthenticated == true,
              let key = currentSyncKey(),
              completedInitialPullKeys.contains(key) else { return }

        homeCatalogPushTask?.cancel()
        homeCatalogPushTask = Task(priority: .utility) { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  let key = self.currentSyncKey(),
                  self.completedInitialPullKeys.contains(key) else { return }
            guard !self.isApplyingRemote else { return }
            await self.pushHomeCatalogSettings()
        }
    }

    private func pushHomeCatalogSettings() async {
        guard NSClassFromString("XCTestCase") == nil else { return }
        guard !isApplyingRemote else { return }
        guard let target = await currentSyncTarget(),
              let key = currentSyncKey(),
              completedInitialPullKeys.contains(key) else { return }
        let items = TVHomeCatalogOrder.syncItems()
        // Sent only after the row was changed on this Apple TV. Any other
        // catalog push leaves the account's value alone, so it cannot put
        // back a value another device has since changed.
        let settings = ProfileSettings.current
        let showCatalogTypePending = settings.bool(forKey: Self.showCatalogTypePendingKey)
        let showCatalogType = showCatalogTypePending
            ? settings.object(forKey: SettingsKey.homeCatalogShowType) as? Bool
            : nil
        do {
            try ensureStillSyncing()
            try await client.pushHomeCatalogSettings(
                session: target.session,
                remoteProfileId: target.remoteProfileId,
                items: items,
                showCatalogType: showCatalogType
            )
            if showCatalogTypePending { settings.removeObject(forKey: Self.showCatalogTypePendingKey) }
            Self.catalogSettingsSyncDiagnostic = "pushed \(items.count) item(s)"
        } catch is CancellationError {
            return
        } catch {
            print("Nuvio home catalog settings push failed: \(error.localizedDescription)")
        }
    }

    func authStateChanged(_ state: AuthState) {
        switch state {
        case let .fullAccount(userId, _):
            // `AuthManager` republishes the same account after refreshing its
            // token. Treating that as a new login force-cancelled the bootstrap
            // request which caused the refresh. Only a genuinely different
            // account should replace an in-flight pull.
            let isSameAccount = userId == observedAuthUserId
            if isSameAccount {
                // A token refresh republishes the same account. Keep an active
                // bootstrap intact, and do not repeat one that already landed.
                if pullTask != nil { return }
                // Once owned recovery has exhausted its retries, leave the
                // visible error stable. Only the user's Retry action should
                // re-arm the gate and start another full bootstrap.
                if profileSyncError != nil { return }
                if let key = currentSyncKey(), completedInitialPullKeys.contains(key) {
                    return
                }
            }
            observedAuthUserId = userId
            if !isSameAccount {
                ContinueWatchingBuilder.cancelScheduledRebuild()
                lastDeviceRegistrationAt = nil
                unsupportedDeviceRegistrationKey = nil
                profileSelectionRefreshTask?.cancel()
                profileSelectionRefreshGeneration &+= 1
                profileSelectionRefreshTask = nil
            }
            Self.accountSyncDiagnostic = "scheduled"
            if AuthConfig.isConfigured {
                isPullingAccountProfiles = true
            }
            // If the publisher fired before `attach`, no task was created. The
            // snapshot reconciliation in `attach` reaches this branch again and
            // starts the missing pull without cancelling any valid same-user work.
            schedulePull(force: !isSameAccount)
        case .signedOut:
            profileEditSyncEpoch &+= 1
            Self.accountSyncDiagnostic = "signed out"
            ContinueWatchingBuilder.cancelScheduledRebuild()
            pullGeneration &+= 1
            pullTask?.cancel()
            pullTask = nil
            pushTask?.cancel()
            pushTask = nil
            pendingPushScopes = []
            isPushExecuting = false
            homeCatalogPushTask?.cancel()
            profileSelectionRefreshTask?.cancel()
            profileSelectionRefreshGeneration &+= 1
            profileSelectionRefreshTask = nil
            completedInitialPullKeys.removeAll()
            completedAddonPullKeys.removeAll()
            lastCompletedPullAt.removeAll()
            activePullKey = nil
            pendingResyncRequested = false
            pendingForcedResyncKey = nil
            observedAuthUserId = nil
            observedActiveProfileId = nil
            lastDeviceRegistrationAt = nil
            unsupportedDeviceRegistrationKey = nil
            isPullingAccountProfiles = false
            profileSyncError = nil
        case .loading:
            break
        }
    }

    /// Called by the successful-login continuation. Auth-state observation is
    /// still the primary trigger, but this explicit hand-off closes the SwiftUI
    /// lifecycle gap where the publisher can be delivered before attachment.
    /// It never restarts an in-flight or already-completed bootstrap.
    func beginPostLoginSync() {
        guard AuthConfig.isConfigured, authManager?.isAuthenticated == true else { return }
        if let key = currentSyncKey(), completedInitialPullKeys.contains(key) { return }

        profileSyncError = nil
        isPullingAccountProfiles = true
        schedulePull()
    }

    /// Re-reads the account so changes made on another device land here.
    ///
    /// Called when tvOS returns to the foreground, and whenever Home re-reads
    /// Continue Watching. Home renders that row straight from the local ledger
    /// when Nuvio Sync owns progress — unlike Trakt and Simkl, which re-fetch
    /// from the provider on every refresh — so without this the row showed
    /// whatever the last pull left behind, and a title deleted elsewhere stayed
    /// until the app was backgrounded or the profile switched.
    ///
    /// Startup already owns its initial pull, so an account/profile whose bootstrap
    /// has not completed is refreshed only once that pull has failed. While the account's
    /// profiles have never loaded, a visible error is left to its own Retry. Never replace
    /// an in-flight pull.
    ///
    /// Under the player, a refresh that comes due waits until it closes: playback must
    /// not compete with a sync nobody sees.
    ///
    /// Rate-limited per account+profile, matching the Android client's
    /// `FORCE_RESYNC_MIN_INTERVAL_MS`. Returning to Home is a hint that the row
    /// may be stale, not an instruction to re-download the account: every
    /// landing used to pull profiles, settings, library, watched and progress
    /// again, which is seconds of work for data that had not changed. Inside the
    /// window the row keeps rendering from the local ledger, which a local edit
    /// updates immediately anyway.
    func refreshAccountIfIdle() {
        idleRefresh.request(isDue: { [weak self] isPlayerOpen in
            guard let self, let key = self.currentSyncKey() else { return false }
            return Self.shouldRefreshIdleAccount(
                completedInitialPull: self.completedInitialPullKeys.contains(key),
                // The profile picker's own recovery holds the gate without a `pullTask`.
                isPulling: self.pullTask != nil || self.isPullingAccountProfiles,
                hasVisibleError: self.profileSyncError != nil,
                hasAccountProfiles: self.profileViewModel?.profiles.allSatisfy(Self.isPlaceholderProfile) == false,
                isPlayerOpen: isPlayerOpen,
                lastPulledAt: self.lastCompletedPullAt[key],
                now: Date()
            )
        }, pull: { [weak self] in
            self?.schedulePull(force: true)
        })
    }

    nonisolated static func shouldRefreshIdleAccount(
        completedInitialPull: Bool,
        isPulling: Bool,
        hasVisibleError: Bool,
        hasAccountProfiles: Bool,
        isPlayerOpen: Bool,
        lastPulledAt: Date?,
        now: Date
    ) -> Bool {
        guard !isPulling else { return false }
        // With real profiles the viewer can be on Home, where neither the error nor its Retry shows.
        if !completedInitialPull, hasVisibleError, !hasAccountProfiles { return false }
        // A failed first pull is retried even then: a film must not leave the account unsynced.
        if completedInitialPull, isPlayerOpen { return false }
        guard let lastPulledAt else { return completedInitialPull }
        return now.timeIntervalSince(lastPulledAt) >= minimumRefreshInterval
    }

    /// Retries the complete account bootstrap, not just the profile list. This
    /// is the same operation a profile switch used to trigger accidentally.
    func retryInitialAccountPull() {
        guard AuthConfig.isConfigured, authManager?.isAuthenticated == true else { return }
        profileSyncError = nil
        isPullingAccountProfiles = true
        schedulePull(force: true)
    }

    /// Forces an immediate pull from the backend/website, bypassing the minimum
    /// refresh interval floor (used by Clear Cache).
    func forcePull() {
        guard AuthConfig.isConfigured, authManager?.isAuthenticated == true else { return }
        if let key = currentSyncKey() {
            lastCompletedPullAt.removeValue(forKey: key)
            if pullTask != nil, activePullKey == key {
                pendingForcedResyncKey = key
            }
        }
        schedulePull(force: true)
    }

    /// Matches Android TV's `AddonManagementAccess.isReadOnly`: secondary profiles
    /// inheriting the primary profile's add-ons cannot edit the add-on list.
    static func isAddonsReadOnly(profile: Profile?, remoteProfileId: Int) -> Bool {
        guard let profile else { return false }
        return !profile.isAdmin && remoteProfileId != 1 && profile.usesPrimaryAddons
    }

    var isActiveProfileAddonsReadOnly: Bool {
        guard let profileViewModel,
              let activeProfile = profileViewModel.activeProfile ?? profileViewModel.profiles.first else {
            return false
        }
        let remoteProfileId = ProfileSyncIndexStore.remoteId(
            for: activeProfile,
            in: profileViewModel.profiles
        )
        return Self.isAddonsReadOnly(profile: activeProfile, remoteProfileId: remoteProfileId)
    }

    /// Re-pulls the active profile's add-on list from the account and clears
    /// manifest caches without wiping posters, metadata, or catalog layout.
    @discardableResult
    func refreshAddonsNow() async -> Bool {
        guard NSClassFromString("XCTestCase") == nil else { return false }
        guard AuthConfig.isConfigured,
              let authManager,
              authManager.isAuthenticated,
              let profileViewModel,
              let activeProfile = profileViewModel.activeProfile ?? profileViewModel.profiles.first,
              let session = await authManager.validSessionForSync() else {
            return false
        }

        let remoteProfileId = ProfileSyncIndexStore.remoteId(
            for: activeProfile,
            in: profileViewModel.profiles
        )
        let addonProfileId = (activeProfile.usesPrimaryAddons && remoteProfileId != 1)
            ? 1
            : remoteProfileId

        do {
            try ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
            let remoteAddons = try await client.pullAddons(
                session: session,
                remoteProfileId: addonProfileId
            )
            try ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
            let profileDefaults = ProfileSettings.store(for: activeProfile.id)
            if !remoteAddons.isEmpty || CinemetaCatalogRepository.configuredStreamAddonPreferences(in: profileDefaults).isEmpty {
                lastPulledAddonRows = remoteAddons
            }
            let (appliedCount, didChange) = try client.applyAddons(remoteAddons, localProfileId: activeProfile.id)
            if let key = currentSyncKey() {
                completedAddonPullKeys.insert(key)
            }
            await StremioManifestDataCache.shared.clear()
            await StreamsRepository.clearManifestCache()
            if didChange {
                homeCatalogRevision &+= 1
            }
            Self.addonSyncDiagnostic = "remote \(remoteAddons.count), enabled \(appliedCount)"
            NotificationCenter.default.post(name: Self.homeContentSyncedNotification, object: nil)
            print("Nuvio manual add-on sync pulled \(appliedCount) enabled add-on(s).")
            return true
        } catch is CancellationError {
            return false
        } catch {
            Self.addonSyncDiagnostic = "failed: \(error.localizedDescription)"
            print("Nuvio manual add-on sync failed: \(error.localizedDescription)")
            return false
        }
    }

    func activeProfileChanged(_ profile: Profile?) {
        let profileId = profile?.id
        guard profileId != observedActiveProfileId else { return }
        observedActiveProfileId = profileId
        lastKnownSettingsSnapshot = snapshotSettingsKeys(for: profileId)
        guard profile != nil, !isApplyingRemoteProfiles else { return }
        ContinueWatchingBuilder.cancelScheduledRebuild()
        // A delayed snapshot captured the previous profile and must not resume
        // by reading the newly-active profile's global stores.
        pushTask?.cancel()
        pendingPushScopes = []
        droppedQueueCount += 1
        isPushExecuting = false
        homeCatalogPushTask?.cancel()

        // A profile the account has already pulled this session has all its data
        // on disk, so switching to it is a local operation — the Android client
        // does no network work on a switch at all. Only a profile this session
        // has never seen needs its snapshot before it can render; everything
        // else refreshes on the ordinary schedule, off the critical path.
        if let key = currentSyncKey(), completedInitialPullKeys.contains(key) {
            refreshAccountIfIdle()
            return
        }
        schedulePull(force: true)
    }

    private func verifyRemoteProfilePin(profileId: String, pin: String) async throws -> ProfilePinCheck {
        guard let authManager,
              let profileViewModel,
              let profile = profileViewModel.profiles.first(where: { $0.id == profileId }),
              let session = await authManager.validSessionForSync() else {
            throw AuthError(message: "The account session is unavailable.")
        }

        let remoteProfileId = ProfileSyncIndexStore.remoteId(
            for: profile,
            in: profileViewModel.profiles
        )
        let result = try await client.verifyProfilePin(
            session: session,
            remoteProfileId: remoteProfileId,
            pin: pin
        )
        return result.check
    }

    func verifyProfilePin(profileId: String, pin: String) async -> Bool {
        do {
            return try await verifyRemoteProfilePin(profileId: profileId, pin: pin) == .unlocked
        } catch {
            print("Remote profile PIN verification failed: \(error.localizedDescription)")
            return false
        }
    }

    func updateProfilePin(
        profileId: String,
        pin: String?,
        currentPin: String?
    ) async -> Bool {
        guard let authManager,
              let profileViewModel,
              let profile = profileViewModel.profiles.first(where: { $0.id == profileId }),
              let session = await authManager.validSessionForSync() else {
            return false
        }

        let remoteProfileId = ProfileSyncIndexStore.remoteId(
            for: profile,
            in: profileViewModel.profiles
        )

        do {
            if let pin {
                try await client.setProfilePin(
                    session: session,
                    remoteProfileId: remoteProfileId,
                    pin: pin,
                    currentPin: currentPin
                )
            } else {
                try await client.clearProfilePin(
                    session: session,
                    remoteProfileId: remoteProfileId,
                    currentPin: currentPin
                )
            }
            return profileViewModel.setProfilePinProtection(
                id: profileId,
                isProtected: pin != nil
            )
        } catch {
            print("Remote profile PIN update failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Mirrors Android's profile-save path: a user edit replaces the complete
    /// account profile set, then reads it back so the picker reflects exactly
    /// what the server accepted. This intentionally does not use the delayed
    /// general snapshot queue.
    func syncProfilesAfterLocalEdit() {
        guard NSClassFromString("XCTestCase") == nil else { return }
        guard AuthConfig.isConfigured, authManager?.isAuthenticated == true else { return }
        guard let profileViewModel else { return }
        let profiles = profileViewModel.profiles
        guard !profiles.isEmpty else { return }
        guard let syncKey = currentSyncKey(), completedInitialPullKeys.contains(syncKey) else {
            profileSyncError = "Finish loading the account before saving profile changes."
            retryInitialAccountPull()
            return
        }
        guard !profiles.contains(where: Self.isPlaceholderProfile) else {
            profileSyncError = "Account profiles have not finished loading yet."
            retryInitialAccountPull()
            return
        }

        let editEpoch = profileEditSyncEpoch
        Task { @MainActor [weak self] in
            guard let self,
                  let authManager = self.authManager,
                  let session = await authManager.validSessionForSync(),
                  authManager.isAuthenticated,
                  self.profileEditSyncEpoch == editEpoch,
                  self.currentSyncKey() == syncKey else { return }
            do {
                try self.ensureStillSyncing(accountId: session.userId)
                try await self.client.pushProfiles(session: session, profiles: profiles)
                guard self.profileEditSyncEpoch == editEpoch,
                      self.currentSyncKey() == syncKey else { return }
                try self.ensureStillSyncing(accountId: session.userId)
                let remoteProfiles = try await self.client.pullProfiles(session: session)
                guard self.profileEditSyncEpoch == editEpoch,
                      self.currentSyncKey() == syncKey else { return }
                try self.ensureStillSyncing(accountId: session.userId)
                guard !remoteProfiles.isEmpty else {
                    throw AuthError(message: "The server did not return the saved profiles.")
                }
                guard Self.remoteProfiles(remoteProfiles, confirm: profiles) else {
                    // Never erase a newly created local profile because a
                    // delayed or broken server read returned only the old
                    // default row. The user can still select it immediately;
                    // a later retry will reconcile once Nuvio confirms it.
                    self.profileSyncError = "Profile saved on this Apple TV, but Nuvio has not confirmed it yet."
                    print("Nuvio profile save was not yet confirmed; keeping the local profile list.")
                    return
                }
                let merged = ProfileSyncIndexStore.localProfiles(
                    from: remoteProfiles,
                    preserving: profiles
                )
                self.isApplyingRemote = true
                self.isApplyingRemoteProfiles = true
                let applied = self.profileViewModel?.applyRemoteProfiles(merged) == true
                self.isApplyingRemoteProfiles = false
                self.isApplyingRemote = false
                guard applied else {
                    throw AuthError(message: "The saved profiles could not be applied on this Apple TV.")
                }
                self.profileSyncError = nil
                print("Nuvio sync saved and confirmed \(remoteProfiles.count) profile(s).")
            } catch is CancellationError {
                guard self.profileEditSyncEpoch == editEpoch,
                      self.currentSyncKey() == syncKey else { return }
                self.isApplyingRemoteProfiles = false
                self.isApplyingRemote = false
            } catch {
                guard self.profileEditSyncEpoch == editEpoch,
                      self.currentSyncKey() == syncKey else { return }
                self.isApplyingRemoteProfiles = false
                self.isApplyingRemote = false
                self.profileSyncError = "Couldn't save profiles: \(error.localizedDescription)"
                print("Nuvio profile sync failed: \(error.localizedDescription)")
            }
        }
    }

    private static func remoteProfiles(_ remoteProfiles: [RemoteProfile], confirm localProfiles: [Profile]) -> Bool {
        localProfiles.allSatisfy { local in
            let remoteId = ProfileSyncIndexStore.remoteId(for: local, in: localProfiles)
            guard let remote = remoteProfiles.first(where: { $0.profileIndex == remoteId }) else {
                return false
            }
            let remoteName = remote.name.isEmpty ? "Nuvio User" : remote.name
            return remoteName == local.name
                && remote.effectiveAvatarValue == local.avatarId
                && remote.usesPrimaryAddons == local.usesPrimaryAddons
                && remote.usesPrimaryPlugins == local.usesPrimaryPlugins
                && remote.profileBackgroundId == local.profileBackgroundId
                && remote.profileBackgroundUrl == local.profileBackgroundUrl
        }
    }

    /// Performs a profiles-only account refresh when the profile picker has no
    /// real local profiles. This is deliberately independent of startup sync:
    /// entering the picker must always provide a fresh opportunity to recover
    /// from a missed auth-state event, an expired JWT, or a transient empty RPC.
    func refreshProfilesForSelectionIfNeeded(force: Bool = false) {
        guard AuthConfig.isConfigured, authManager?.isAuthenticated == true else { return }
        guard let profileViewModel else { return }
        guard force || profileViewModel.profiles.allSatisfy(Self.isPlaceholderProfile) else {
            profileSyncError = nil
            return
        }
        guard profileSelectionRefreshTask == nil else { return }
        // Let the full startup pull finish first. If it succeeds, the picker is
        // updated by ProfileManager's notification; if not, its completion
        // reveals the picker and this method runs again from `onAppear`.
        guard !isPullingAccountProfiles else { return }

        profileSyncError = nil
        isPullingAccountProfiles = true
        profileSelectionRefreshGeneration &+= 1
        let generation = profileSelectionRefreshGeneration
        profileSelectionRefreshTask = Task(priority: .utility) { @MainActor [weak self] in
            await self?.refreshProfilesForSelection(generation: generation)
        }
    }

    private func refreshProfilesForSelection(generation: UInt) async {
        var shouldPullFullAccount = false
        defer {
            if generation == profileSelectionRefreshGeneration {
                isPullingAccountProfiles = false
                profileSelectionRefreshTask = nil
                if shouldPullFullAccount {
                    retryInitialAccountPull()
                }
            }
        }
        guard let authManager, let profileViewModel else { return }
        guard case let .fullAccount(recoveryAccountId, _) = authManager.authState else { return }

        var lastError: Error?
        let delays: [UInt64] = [0, 1, 2, 4]
        for (attempt, delay) in delays.enumerated() {
            if delay > 0 {
                do {
                    try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                } catch {
                    return
                }
            }
            guard profileRecoveryIsCurrent(generation: generation, accountId: recoveryAccountId) else { return }

            guard let session = await authManager.validSessionForSync(validateWithServer: true) else {
                lastError = AuthError(message: "Your account session could not be restored.")
                continue
            }
            guard profileRecoveryIsCurrent(generation: generation, accountId: recoveryAccountId),
                  session.userId == recoveryAccountId else { return }
            do {
                var remoteProfiles = try await client.pullProfiles(session: session)
                guard profileRecoveryIsCurrent(generation: generation, accountId: recoveryAccountId) else { return }
                if remoteProfiles.isEmpty {
                    if attempt == 0 {
                        lastError = nil
                        continue
                    }
                    let initialProfiles = defaultInitialProfiles()
                    try await client.pushProfiles(session: session, profiles: initialProfiles)
                    guard profileRecoveryIsCurrent(generation: generation, accountId: recoveryAccountId) else { return }
                    remoteProfiles = try await client.pullProfiles(session: session)
                    guard profileRecoveryIsCurrent(generation: generation, accountId: recoveryAccountId) else { return }
                    guard !remoteProfiles.isEmpty else {
                        lastError = nil
                        continue
                    }
                }
                let merged = ProfileSyncIndexStore.localProfiles(
                    from: remoteProfiles,
                    preserving: profileViewModel.profiles
                )
                isApplyingRemote = true
                isApplyingRemoteProfiles = true
                let applied = profileViewModel.applyRemoteProfiles(merged)
                observedActiveProfileId = profileViewModel.activeProfile?.id
                isApplyingRemoteProfiles = false
                isApplyingRemote = false
                guard applied else {
                    lastError = AuthError(message: "The downloaded profiles could not be applied.")
                    continue
                }
                profileSyncError = nil
                // A profiles-only recovery must always be followed by the
                // complete Home/account pull. Do not depend on the timing of
                // SwiftUI's `$activeProfile` delivery to start it.
                shouldPullFullAccount = true
                print("Nuvio profile picker refreshed \(remoteProfiles.count) account profile(s).")
                return
            } catch {
                guard profileRecoveryIsCurrent(generation: generation, accountId: recoveryAccountId) else { return }
                lastError = error
                // Match the Android client: if the first authenticated request
                // is rejected, refresh the JWT before retrying the RPC.
                if attempt == 0 {
                    _ = await authManager.refreshSessionForSync()
                    guard profileRecoveryIsCurrent(generation: generation, accountId: recoveryAccountId) else { return }
                }
            }
        }

        guard profileRecoveryIsCurrent(generation: generation, accountId: recoveryAccountId) else { return }
        isApplyingRemoteProfiles = false
        isApplyingRemote = false
        if let lastError {
            profileSyncError = "Couldn't load account profiles: \(lastError.localizedDescription)"
        } else {
            profileSyncError = "No synced profiles were returned for this account."
        }
    }

    private func profileRecoveryIsCurrent(generation: UInt, accountId: String) -> Bool {
        guard generation == profileSelectionRefreshGeneration else { return false }
        return (try? ensureStillSyncing(accountId: accountId)) != nil
    }

    private func schedulePull(force: Bool = false) {
        guard isEnabled else { return }
        guard AuthConfig.isConfigured else {
            Self.accountSyncDiagnostic = "backend not configured"
            return
        }
        guard authManager?.isAuthenticated == true else {
            Self.accountSyncDiagnostic = "not authenticated"
            return
        }
        if !force, pullTask != nil { return }

        // A forced pull for the account+profile already being pulled queues
        // instead of replacing it, mirroring the Android client. Cancelling
        // mid-pull tears down a sync that may be between a network read and its
        // local apply, and the replacement then re-downloads what the cancelled
        // one had already fetched. A pull for a *different* key still cancels:
        // that data belongs to a profile the user has left.
        if force, pullTask != nil, activePullKey == currentSyncKey() {
            pendingResyncRequested = true
            return
        }

        pendingResyncRequested = false
        pendingForcedResyncKey = nil
        pullGeneration &+= 1
        let generation = pullGeneration
        automaticAccountPullRetryCount = 0
        pullTask?.cancel()
        activePullKey = currentSyncKey()
        pullTask = Task(priority: .utility) { @MainActor [weak self] in
            if !force {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard !Task.isCancelled else {
                self?.finishPull(generation: generation)
                return
            }
            await self?.pullThenPush(generation: generation)
        }
    }

    private func releasePostLoginGate(generation: UInt) {
        guard generation == pullGeneration else { return }
        isPullingAccountProfiles = false
    }

    private func finishPull(generation: UInt) {
        guard generation == pullGeneration else { return }
        isApplyingRemote = false
        isApplyingRemoteProfiles = false
        let shouldForceResync = pendingForcedResyncKey != nil
            && pendingForcedResyncKey == currentSyncKey()
        pendingForcedResyncKey = nil
        pullTask = nil
        activePullKey = nil
        isPullingAccountProfiles = false
        // A request that arrived mid-pull was deferred rather than dropped.
        // Explicit force intent bypasses the refresh floor; passive refreshes
        // still use it so repeated screen changes collapse into one pull.
        if pendingResyncRequested {
            pendingResyncRequested = false
            if shouldForceResync {
                forcePull()
            } else {
                refreshAccountIfIdle()
            }
        }
        resumeQueuedPushesIfIdle()
    }

    func resumeQueuedPushesIfIdle() {
        guard !isApplyingRemote, !pendingPushScopes.isEmpty else { return }
        schedulePush(scope: pendingPushScopes, delay: 0)
    }

    /// Session and remote profile id for a one-off account write, or nil when the
    /// account is not in a state to accept one.
    private func currentSyncTarget(for targetProfileId: String? = nil) async -> (session: AuthSession, remoteProfileId: Int)? {
        guard AuthConfig.isConfigured,
              let authManager,
              let profileViewModel,
              let session = await authManager.validSessionForSync() else {
            return nil
        }
        let profile: Profile?
        if let targetProfileId {
            profile = profileViewModel.profiles.first { $0.id == targetProfileId }
        } else {
            profile = profileViewModel.activeProfile ?? profileViewModel.profiles.first
        }
        guard let resolvedProfile = profile else { return nil }
        return (
            session,
            ProfileSyncIndexStore.remoteId(for: resolvedProfile, in: profileViewModel.profiles)
        )
    }

    /// Uploads pending watch progress now instead of waiting for the debounced
    /// push. Returns whether the upload completed.
    @discardableResult
    func pushWatchProgressNow(profileId: String? = nil) async -> Bool {
        let resolvedProfileId = profileId ?? profileViewModel?.activeProfile?.id
        // This path bypasses the debounced push gates, so require a resolved
        // profile that still owns the local watch-state stores and honors both
        // the master switch and selected-owner/mirror policy.
        guard let resolvedProfileId,
              WatchedStore.activeProfileId == resolvedProfileId,
              Self.watchStateSyncEnabled(for: resolvedProfileId),
              Self.ownsWatchState(for: resolvedProfileId),
              let target = await currentSyncTarget(for: resolvedProfileId) else { return false }
        do {
            try await client.pushWatchProgress(
                session: target.session,
                remoteProfileId: target.remoteProfileId,
                profileId: resolvedProfileId
            )
            return true
        } catch {
            print("Nuvio watch progress push failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Reads a short-lived account snapshot for a Top Shelf resume. This does
    /// not reconcile or mutate the local ledger; the caller selects the newest
    /// matching item-local, ledger, or account checkpoint.
    func pullTopShelfResumeWatchProgress(profileId: String) async -> [WatchProgressRecord]? {
        guard canReadTopShelfResumeWatchProgress(profileId: profileId) else { return nil }

        do {
            return try await withThrowingTaskGroup(of: [WatchProgressRecord]?.self) { group in
                group.addTask {
                    try await self.fetchTopShelfResumeWatchProgress(profileId: profileId)
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    return nil
                }

                let result = try await group.next() ?? nil
                group.cancelAll()
                return result
            }
        } catch {
            return nil
        }
    }

    private func fetchTopShelfResumeWatchProgress(profileId: String) async throws -> [WatchProgressRecord]? {
        guard canReadTopShelfResumeWatchProgress(profileId: profileId),
              let target = await currentSyncTarget(for: profileId) else { return nil }

        try ensureStillSyncing(profileId: profileId, accountId: target.session.userId)
        guard canReadTopShelfResumeWatchProgress(profileId: profileId) else { return nil }

        let records = try await client.pullWatchProgress(
            session: target.session,
            remoteProfileId: target.remoteProfileId
        )

        try ensureStillSyncing(profileId: profileId, accountId: target.session.userId)
        guard canReadTopShelfResumeWatchProgress(profileId: profileId) else { return nil }
        return records
    }

    private func canReadTopShelfResumeWatchProgress(profileId: String) -> Bool {
        guard WatchedStore.activeProfileId == profileId,
              ProfileSettings.activeProfileID == profileId,
              Self.watchStateSyncEnabled(for: profileId),
              TraktSettingsStore.watchProgressSource(in: ProfileSettings.store(for: profileId)) == .nuvioSync else {
            return false
        }
        return true
    }

    /// Retires specific progress rows on the account.
    ///
    /// Deleting locally is not enough once rows have been uploaded — the next
    /// pull would simply restore them, so anything that removes synced progress
    /// has to retire it server-side too.
    @discardableResult
    func deleteRemoteWatchProgress(keys: [String], profileId: String? = nil) async -> Bool {
        guard !keys.isEmpty else { return true }
        guard let target = await currentSyncTarget(for: profileId) else { return false }
        do {
            try await client.deleteWatchProgress(
                session: target.session,
                remoteProfileId: target.remoteProfileId,
                keys: keys
            )
            return true
        } catch {
            print("Nuvio watch progress delete failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Archives and retires only the known synthetic regression fixtures before
    /// treating the remaining rows as the authoritative remote snapshot.
    /// Delete failures stay in the profile-scoped retry queue and do not block
    /// account sync; the Continue Watching builder independently excludes these
    /// exact IDs so they cannot trigger metadata requests while cleanup retries.
    static func removeKnownRegressionFixturesFromSnapshot(
        _ remoteProgress: [WatchProgressRecord],
        profileId: String?,
        isCurrentPull: () -> Bool = { true },
        deleteRemote: ([String], String?) async -> Bool
    ) async -> [WatchProgressRecord]? {
        let remoteFixtures = remoteProgress.filter {
            WatchProgressLedger.isKnownRegressionFixture(contentId: $0.contentId)
        }
        let localFixtures = WatchProgressLedger.records(profileId: profileId).filter {
            WatchProgressLedger.isKnownRegressionFixture(contentId: $0.contentId)
        }
        let remoteFixtureKeys = Set(remoteFixtures.map(\.progressKey))
        guard WatchProgressLedger.backupKnownRegressionFixtures(
            remoteFixtures + localFixtures,
            pendingKeys: remoteFixtureKeys,
            profileId: profileId
        ) else {
            print("[NuvioSync] known fixture cleanup deferred: profile backup could not be verified")
            return nil
        }

        if !localFixtures.isEmpty {
            let localKeys = localFixtures.map(\.progressKey)
            if !WatchProgressLedger.remove(keys: localKeys, profileId: profileId) {
                print("[NuvioSync] known fixture cleanup: local ledger removal failed for \(localKeys.count) row(s)")
            }
        }
        if ContinueWatchingStore.activeProfileId == profileId {
            let fixtureContentIds = Set((remoteFixtures + localFixtures).map(\.contentId))
            for contentId in fixtureContentIds {
                ContinueWatchingStore.remove(metaId: contentId, retainingLedger: true)
            }
        }

        let pendingKeys = WatchProgressLedger.pendingKnownRegressionFixtureCleanupKeys(profileId: profileId)
        if !pendingKeys.isEmpty {
            if await deleteRemote(pendingKeys, profileId) {
                guard isCurrentPull() else {
                    print("[NuvioSync] known fixture delete completed for a stale pull; retry marker remains")
                    return remoteProgress.filter {
                        !WatchProgressLedger.isKnownRegressionFixture(contentId: $0.contentId)
                    }
                }
                if WatchProgressLedger.completeKnownRegressionFixtureCleanup(keys: pendingKeys, profileId: profileId) {
                    print("[NuvioSync] known fixture cleanup completed for \(pendingKeys.count) remote progress row(s)")
                } else {
                    print("[NuvioSync] known fixture cleanup delete succeeded; retry marker remains for recovery")
                }
            } else {
                print("[NuvioSync] known fixture cleanup delete failed; retrying on the next pull for this profile")
            }
        }

        return remoteProgress.filter {
            !WatchProgressLedger.isKnownRegressionFixture(contentId: $0.contentId)
        }
    }

    func schedulePush(scope: SyncPushScope = .all, delay: TimeInterval = 1.5) {
        guard AuthConfig.isConfigured else { return }
        guard authManager?.isAuthenticated == true else { return }
        guard let key = currentSyncKey(), completedInitialPullKeys.contains(key) else { return }

        pendingPushScopes.insert(scope)
        unsentPushes.add(scope, for: key)
        guard !isApplyingRemote else { return }
        guard !isPushExecuting else {
            // An upload is already in flight. Do not cancel active URLSession tasks.
            // When it finishes, executePendingPushes will pick up pendingPushScopes.
            return
        }

        let targetDeadline = Date().addingTimeInterval(delay)
        if let currentDeadline = pushTaskDeadline, pushTask != nil {
            if targetDeadline < currentDeadline {
                // Accelerate schedule because a shorter-delay / higher-priority scope arrived
                pushTask?.cancel()
            } else {
                // Keep the current scheduled countdown running so recurring progress heartbeats fire every interval
                return
            }
        }

        pushTaskDeadline = targetDeadline
        pushTask = Task(priority: .utility) { @MainActor [weak self] in
            do {
                if delay > 0 {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  let key = self.currentSyncKey(),
                  self.completedInitialPullKeys.contains(key) else { return }
            self.pushTaskDeadline = nil
            self.pushTask = nil
            guard !self.isApplyingRemote else { return }
            await self.executePendingPushes()
        }
    }

    /// Flushes any debounced push tasks immediately (settings, home catalogs, watch state).
    func flushPendingPushes() {
        guard !isApplyingRemote else { return }
        // Once the app has left the front, tvOS may suspend it while the push is still under way.
        let backgroundTask = PushBackgroundTask(host: backgroundTasks)
        Task { @MainActor in
            await self.flushPendingPushesNow()
            backgroundTask.end()
        }
    }

    /// Awaits flushing of any debounced push tasks immediately.
    func flushPendingPushesNow() async {
        guard !isApplyingRemote, !Task.isCancelled else { return }
        while !Task.isCancelled {
            guard !isApplyingRemote else { return }
            if homeCatalogPushTask != nil {
                homeCatalogPushTask?.cancel()
                homeCatalogPushTask = nil
                await pushHomeCatalogSettings()
                guard !isApplyingRemote, !Task.isCancelled else { return }
            }
            pushTask?.cancel()
            pushTask = nil
            pushTaskDeadline = nil
            while isPushExecuting {
                guard !isApplyingRemote, !Task.isCancelled else { return }
                do {
                    try await Task.sleep(nanoseconds: 50_000_000) // 50ms
                } catch {
                    return
                }
                guard !isApplyingRemote, !Task.isCancelled else { return }
            }
            guard !isApplyingRemote, !Task.isCancelled else { return }
            guard !pendingPushScopes.isEmpty else {
                if homeCatalogPushTask == nil {
                    break
                }
                continue
            }
            await executePendingPushes()
        }
    }

    func executePendingPushes() async {
        guard !isPushExecuting, !isApplyingRemote else { return }
        let scopesToPush = pendingPushScopes
        guard !scopesToPush.isEmpty else { return }
        pendingPushScopes = []
        isPushExecuting = true
        defer {
            isPushExecuting = false
            if !pendingPushScopes.isEmpty {
                schedulePush(scope: pendingPushScopes, delay: 1.5)
            }
        }
        await pushLocalSnapshots(scopes: scopesToPush)
    }

    /// What the stores themselves keep until the account has taken it: removed marks until a pull
    /// confirms them, marks put off after a failure, progress saved without an announcement, and
    /// titles resumed here that the account still lists as removed from Continue Watching.
    private static func scopesKeptByStores(profileId: String, accountID: String) -> SyncPushScope {
        var scopes: SyncPushScope = []
        if !WatchedStore.tombstones(profileId: profileId).isEmpty
            || WatchedStore.pendingLibraryMutations(provider: .nuvioSync, profileId: profileId)
                .contains(where: { $0.accountID == accountID }) {
            scopes.insert(.watched)
        }
        if WatchProgressLedger.records(profileId: profileId).contains(where: \.isPendingPush) {
            scopes.insert(.progress)
        }
        if ContinueWatchingDismissStore.hasResumedTitles(profileId: profileId) {
            scopes.insert(.settings)
        }
        return scopes
    }

    private func markSent(_ scope: SyncPushScope, for key: String, droppedQueueCount: Int) {
        // The queue was dropped during the upload, maybe with a newer change of the same part.
        guard droppedQueueCount == self.droppedQueueCount else { return }
        unsentPushes.markSent(scope, for: key, queued: pendingPushScopes)
    }

    /// Task cancellation is cooperative, so a pull that is mid-flight when the
    /// user signs out would otherwise finish and pour account data back into
    /// the freshly wiped local stores. Call between every network step and the
    /// local apply that follows it; throws once auth flips or the task is
    /// cancelled so the sync dies before it can touch local state.
    private func ensureStillSyncing(profileId: String? = nil, accountId: String? = nil) throws {
        try Task.checkCancellation()
        guard authManager?.isAuthenticated == true else { throw CancellationError() }
        if let accountId {
            guard let authManager,
                  case let .fullAccount(currentUserId, _) = authManager.authState,
                  currentUserId == accountId else {
                throw CancellationError()
            }
        }
        guard let profileId else { return }
        guard profileViewModel?.activeProfile?.id == profileId,
              ProfileSettings.activeProfileID == profileId,
              ContinueWatchingStore.activeProfileId == profileId,
              LibraryStore.activeProfileId == profileId,
              WatchedStore.activeProfileId == profileId,
              CollectionsStore.activeProfileId == profileId else {
            throw CancellationError()
        }
    }

    /// Returns the default profile payload to initialize on a new or empty account.
    /// Preserves existing local non-placeholder profiles if available, or seeds
    /// the primary "Nuvio User" profile.
    private func defaultInitialProfiles() -> [Profile] {
        if let profiles = profileViewModel?.profiles {
            let nonPlaceholders = profiles.filter { !Self.isPlaceholderProfile($0) }
            if !nonPlaceholders.isEmpty {
                var result = nonPlaceholders
                result[0].isAdmin = true
                return result
            }
        }
        return [
            Profile(
                id: "1",
                name: "Nuvio User",
                isPinProtected: false,
                isAdmin: true,
                avatarId: "",
                usesPrimaryAddons: false,
                usesPrimaryPlugins: false
            )
        ]
    }

    /// A freshly exchanged TV token can become visible to Auth before the sync
    /// RPCs can read the account rows. Retry session validation and the profile
    /// RPC as one bootstrap operation, reacquiring the session every time. The
    /// old code retried one stale token and converted every RPC error to an
    /// empty profile list, which exposed the local Guest and ended the pull.
    private func bootstrapAccount(
        authManager: AuthManager
    ) async throws -> (session: AuthSession, profiles: [RemoteProfile]) {
        let delays = bootstrapRetryDelays
        var lastError: Error = AuthError(message: "The account session is not ready yet.")
        var attemptedDeviceRegistration = false

        for (attempt, delay) in delays.enumerated() {
            if delay > 0 {
                try await Task.sleep(nanoseconds: delay * 1_000_000_000)
            }
            try ensureStillSyncing()
            Self.accountSyncDiagnostic = "connecting account (\(attempt + 1)/\(delays.count))"

            guard let session = await authManager.validSessionForSync(validateWithServer: true) else {
                lastError = AuthError(message: "The account session could not be restored.")
                // Retrying a session the server has already refused only spends
                // the backoff and ends on the same failure.
                if authManager.sessionNeedsReauthentication { break }
                continue
            }

            // Newer Nuvio backends keep a separate linked-device record. Older
            // tvOS builds never registered it, which left this Apple TV absent
            // from the account page even when authentication succeeded. The
            // registration is deliberately best-effort so an older backend
            // remains usable.
            let registrationKey = NuvioDeviceRegistrationCapability.accountVersionKey(
                accountId: session.userId,
                clientVersion: NuvioDeviceRegistrationCapability.clientVersion
            )
            let shouldRegisterDevice = unsupportedDeviceRegistrationKey != registrationKey
                && !attemptedDeviceRegistration && (
                lastDeviceRegistrationAt == nil
                    || Date().timeIntervalSince(lastDeviceRegistrationAt ?? .distantPast)
                        >= Self.deviceRegistrationInterval
            )
            if shouldRegisterDevice {
                attemptedDeviceRegistration = true
                do {
                    try ensureStillSyncing(accountId: session.userId)
                    try await client.registerCurrentDevice(session: session)
                    try ensureStillSyncing(accountId: session.userId)
                    lastDeviceRegistrationAt = Date()
                    print("Nuvio sync registered this Apple TV as a linked device.")
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try ensureStillSyncing(accountId: session.userId)
                    if NuvioDeviceRegistrationCapability.isExplicitlyUnsupported(error) {
                        unsupportedDeviceRegistrationKey = registrationKey
                        print("Nuvio device registration unsupported by server for Nuvio tvOS.")
                    } else {
                        print("Nuvio device registration skipped: \(error.localizedDescription)")
                    }
                }
            }

            do {
                let profiles = try await client.pullProfiles(session: session)
                try ensureStillSyncing()
                if !profiles.isEmpty {
                    return (session, profiles)
                }

                // If profiles are empty on the first immediate read, retry once
                // with delay in case a newly issued token is racing replica
                // visibility of an existing account.
                if attempt == 0 {
                    lastError = AuthError(message: "Nuvio has not returned the account profiles yet.")
                    continue
                }

                // If remote profiles are still empty, this is a new or empty account
                // (e.g. created on Apple TV or web without a server profile row).
                // Create and push the default primary profile so account sync and
                // subsequent mutations are unblocked.
                print("Nuvio sync: account has no remote profiles; creating default primary profile.")
                let initialProfiles = defaultInitialProfiles()
                try await client.pushProfiles(session: session, profiles: initialProfiles)
                try ensureStillSyncing()
                let createdProfiles = try await client.pullProfiles(session: session)
                try ensureStillSyncing()
                if !createdProfiles.isEmpty {
                    return (session, createdProfiles)
                }
                lastError = AuthError(message: "Could not initialize default account profile.")
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as AuthError {
                lastError = error
                if error.statusCode == 401 || error.statusCode == 403 {
                    _ = await authManager.refreshSessionForSync()
                    if authManager.sessionNeedsReauthentication { break }
                }
            } catch {
                lastError = error
            }
        }

        if authManager.sessionNeedsReauthentication {
            throw AuthError(message: Self.reauthenticationMessage)
        }
        throw lastError
    }

    /// One wording for the state where the account is still configured on this
    /// Apple TV but its session can no longer be renewed.
    nonisolated static let reauthenticationMessage =
        "Your Nuvio session expired. Sign in again to resume syncing."

    private func pullThenPush(generation: UInt) async {
        // Release the who's-watching sync gate on every exit path; the happy
        // path clears it only after profile-scoped Home inputs are persisted.
        defer {
            finishPull(generation: generation)
        }

        guard let authManager, let profileViewModel else {
            Self.accountSyncDiagnostic = "manager not attached"
            return
        }

        do {
            let bootstrap = try await bootstrapAccount(authManager: authManager)
            let session = bootstrap.session
            let remoteProfiles = bootstrap.profiles
            Self.accountSyncDiagnostic = "applying profiles"
            let profilesApplied = TVHomeDebugTrace.measure("home.account.applyProfiles") {
                let merged = ProfileSyncIndexStore.localProfiles(
                    from: remoteProfiles,
                    preserving: profileViewModel.profiles
                )
                isApplyingRemote = true
                isApplyingRemoteProfiles = true
                let applied = profileViewModel.applyRemoteProfiles(merged)
                // `$activeProfile` can be delivered by SwiftUI after this
                // synchronous apply returns. Record the imported selection before
                // clearing the guard so it cannot cancel this same account pull.
                observedActiveProfileId = profileViewModel.activeProfile?.id
                isApplyingRemoteProfiles = false
                isApplyingRemote = false
                return applied
            }
            guard profilesApplied else {
                throw AuthError(message: "The downloaded profiles could not be applied on this Apple TV.")
            }
            print("Nuvio sync pulled \(remoteProfiles.count) account profile(s).")

            guard let activeProfile = profileViewModel.activeProfile ?? profileViewModel.profiles.first else {
                return
            }

            let remoteProfileId = ProfileSyncIndexStore.remoteId(
                for: activeProfile,
                in: profileViewModel.profiles
            )
            try ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
            WatchedStore.setNuvioSyncAccountBinding(
                "\(session.userId):\(remoteProfileId)",
                profileId: activeProfile.id
            )
            let addonProfileId = activeProfile.usesPrimaryAddons && remoteProfileId != 1
                ? 1
                : remoteProfileId

            // Flush any pending outbound local changes first so pulling remote state
            // does not overwrite local modifications that were queued but not yet sent.
            await flushPendingPushesNow()

            var profileSettingsReconciled = true
            var pullFailures = 0
            Self.accountSyncDiagnostic = "pulling account data"
            let accountDataPullStartedAt = DispatchTime.now().uptimeNanoseconds
            do {
                try ensureStillSyncing(profileId: activeProfile.id)
                isApplyingRemote = true
                let settingsApplied = try await client.pullProfileSettings(
                    session: session,
                    remoteProfileId: remoteProfileId,
                    localProfileId: activeProfile.id
                )
                try ensureStillSyncing(profileId: activeProfile.id)
                await pullProviderCredentials(
                    session: session,
                    remoteProfileId: remoteProfileId,
                    localProfileId: activeProfile.id
                )
                try ensureStillSyncing(profileId: activeProfile.id)
                if !settingsApplied {
                    try await client.pushProfileSettings(
                        session: session,
                        remoteProfileId: remoteProfileId,
                        localProfileId: activeProfile.id
                    )
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Profile settings are independent of Home inputs. Keep pulling
                // add-ons, catalog layout, and progress, but do not enable the
                // later snapshot push after this partial reconciliation.
                profileSettingsReconciled = false
                print("Nuvio profile settings sync failed: \(error.localizedDescription)")
            }

            // These reads are independent. Fetch them together, then apply their
            // snapshots below in a stable order on the main actor.
            // Capture before launch so rows written in flight are not treated as
            // remote deletions when this authoritative snapshot is reconciled.
            let progressPullStartedAt = Date()
            async let remoteAddonsRequest = client.pullAddons(
                session: session,
                remoteProfileId: addonProfileId
            )
            async let collectionsRequest = client.pullCollections(
                session: session,
                remoteProfileId: remoteProfileId
            )
            async let catalogSettingsRequest = client.pullHomeCatalogSettings(
                session: session,
                remoteProfileId: remoteProfileId
            )
            let libraryPullContext = LibraryStore.capturePullContext(profileId: activeProfile.id)
            async let libraryRequest = client.pullLibrary(
                session: session,
                remoteProfileId: remoteProfileId
            )
            async let watchedRequest = client.pullWatched(
                session: session,
                remoteProfileId: remoteProfileId
            )
            async let progressRequest = client.pullWatchProgress(
                session: session,
                remoteProfileId: remoteProfileId
            )

            do {
                let remoteAddons = try await remoteAddonsRequest
                try ensureStillSyncing(profileId: activeProfile.id)
                let profileDefaults = ProfileSettings.store(for: activeProfile.id)
                if !remoteAddons.isEmpty || CinemetaCatalogRepository.configuredStreamAddonPreferences(in: profileDefaults).isEmpty {
                    lastPulledAddonRows = remoteAddons
                }
                let (appliedCount, didChange) = try client.applyAddons(remoteAddons, localProfileId: activeProfile.id)
                if let key = currentSyncKey() {
                    completedAddonPullKeys.insert(key)
                }
                if didChange {
                    homeCatalogRevision &+= 1
                }
                if AddonCatalogRemovalStore.hasPendingRemoval(in: profileDefaults) {
                    pushAddonPreferences(
                        CinemetaCatalogRepository.configuredStreamAddonPreferences(in: profileDefaults),
                        originatingProfileId: activeProfile.id
                    )
                }
                Self.addonSyncDiagnostic = "remote \(remoteAddons.count), enabled \(appliedCount)"
                print("Nuvio sync pulled \(appliedCount) enabled add-on(s).")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                pullFailures += 1
                Self.addonSyncDiagnostic = "failed: \(error.localizedDescription)"
                print("Nuvio add-on sync failed: \(error.localizedDescription)")
            }

            do {
                let collectionsBlob = try await collectionsRequest
                try ensureStillSyncing(profileId: activeProfile.id)
                if let collectionsBlob {
                    let count = await Task.detached(priority: .utility) { () -> Int in
                        CollectionsStore.applyRemote(collectionsBlob)
                        return CollectionsStore.collections().count
                    }.value
                    try ensureStillSyncing(profileId: activeProfile.id)
                    print("Nuvio sync pulled collections (\(collectionsBlob.count) bytes, \(count) collection(s)).")
                } else {
                    print("Nuvio sync pulled collections: server returned none.")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                pullFailures += 1
                print("Nuvio collections sync failed: \(error.localizedDescription)")
            }

            do {
                let catalogSettings = try await catalogSettingsRequest
                try ensureStillSyncing(profileId: activeProfile.id)
                if let catalogSettings {
                    let didChange = TVHomeDebugTrace.measure("home.account.applyCatalogSettings") {
                        client.applyHomeCatalogSettings(catalogSettings, localProfileId: activeProfile.id)
                    }
                    if didChange {
                        homeCatalogRevision &+= 1
                    }
                    Self.catalogSettingsSyncDiagnostic = "pulled \(catalogSettings.items.count) item(s)"
                    print("Nuvio sync pulled home catalog settings (\(catalogSettings.items.count) item(s)).")
                } else {
                    Self.catalogSettingsSyncDiagnostic = "server returned none"
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                pullFailures += 1
                Self.catalogSettingsSyncDiagnostic = "failed: \(error.localizedDescription)"
                print("Nuvio home catalog sync failed: \(error.localizedDescription)")
            }

            // Pull each watch-state collection independently so one failing
            // request (or one undecodable payload) can't abort the others.
            let watchStateUploadsEnabled = Self.watchStateSyncEnabled(for: activeProfile.id)
            // Always pull account state. The local switch may stop this Apple
            // TV from uploading edits, but it must not make an authenticated
            // account look empty after reinstalling the app.
            do {
                let remoteLibrary = try await libraryRequest
                try ensureStillSyncing(profileId: activeProfile.id)
                let librarySaved = await Task.detached(priority: .utility) {
                    LibraryStore.reconcileRemote(remoteLibrary, context: libraryPullContext)
                }.value
                try ensureStillSyncing(profileId: activeProfile.id)
                if !librarySaved {
                    pullFailures += 1
                    print("Nuvio library sync failed: the reconciled snapshot could not be saved.")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                pullFailures += 1
                print("Nuvio library sync failed: \(error.localizedDescription)")
            }

            do {
                let remoteWatched = try await watchedRequest
                try ensureStillSyncing(profileId: activeProfile.id)
                // These rows are what the Nuvio account itself holds, so they
                // are attributed to Nuvio Sync — not to whichever tracker
                // happens to be selected right now. Remote deletions on Nuvio
                // account are reconciled so deleted items don't resurrect.
                _ = await Task.detached(priority: .utility) {
                    WatchedStore.reconcileNuvioSnapshot(
                        remoteWatched,
                        syncStartedAt: progressPullStartedAt,
                        profileId: activeProfile.id,
                        currentAccountID: "\(session.userId):\(remoteProfileId)"
                    )
                }.value
                try ensureStillSyncing(profileId: activeProfile.id)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                pullFailures += 1
                print("Nuvio watched sync failed: \(error.localizedDescription)")
            }

            var didSaveWatchProgress = false
            do {
                let fetchedProgress = try await progressRequest
                try ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
                guard let remoteProgress = await Self.removeKnownRegressionFixturesFromSnapshot(
                    fetchedProgress,
                    profileId: activeProfile.id,
                    isCurrentPull: {
                        (try? self.ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)) != nil
                    },
                    deleteRemote: { keys, profileId in
                        guard profileId == activeProfile.id else { return false }
                        do {
                            try self.ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
                            try await self.client.deleteWatchProgress(
                                session: session,
                                remoteProfileId: remoteProfileId,
                                keys: keys
                            )
                            try self.ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
                            return true
                        } catch is CancellationError {
                            return false
                        } catch {
                            print("[NuvioSync] known fixture remote delete failed for \(keys.count) row(s)")
                            return false
                        }
                    }
                ) else {
                    try ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
                    throw AuthError(message: "Known fixture backup could not be verified; watch progress reconcile deferred.")
                }
                print("[NuvioSync] pullWatchProgress: received \(fetchedProgress.count) row(s), keeping \(remoteProgress.count) after known-fixture cleanup for profile \(remoteProfileId)")
                try ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
                // Authoritative, deletions included. The account is this
                // backend's source of truth, and a row deleted on another
                // device reaches us only as an absence from the snapshot.
                let progressReconcile = await Task.detached(priority: .utility) {
                    WatchProgressLedger.reconcileRemote(
                        remoteProgress,
                        syncStartedAt: progressPullStartedAt,
                        profileId: activeProfile.id
                    )
                }.value
                try ensureStillSyncing(profileId: activeProfile.id)
                print("[NuvioSync] pullWatchProgress reconcile result: saved=\(progressReconcile.saved), removed=\(progressReconcile.removedKeys.count) (\(progressReconcile.removedKeys)), didChange=\(progressReconcile.didChange)")
                guard progressReconcile.saved else {
                    throw AuthError(message: "Watch progress could not be saved on this Apple TV.")
                }
                didSaveWatchProgress = true
                if !progressReconcile.removedKeys.isEmpty,
                   WatchProgressLedger.records(profileId: activeProfile.id).isEmpty {
                    // The rebuild below returns early on an empty ledger without
                    // replacing the derived rows, which would leave the card for
                    // the title that was just deleted on screen.
                    print("[NuvioSync] pullWatchProgress: ledger is now empty after removing keys -> clearing ContinueWatchingStore")
                    if self.profileViewModel?.activeProfile?.id == activeProfile.id {
                        ContinueWatchingStore.replaceAll([])
                    }
                }
                // Watched marks, source visibility, and metadata may have changed
                // even when the raw progress snapshot did not. Rebuild the
                // derived row asynchronously after raw stores are persisted.
                let uploadStatus = watchStateUploadsEnabled ? "uploads on" : "uploads off"
                Self.progressSyncDiagnostic = "profile \(activeProfile.id), remote \(remoteProgress.count), "
                    + "\(uploadStatus); metadata rebuild scheduled; "
                    + ContinueWatchingStore.persistenceDiagnostic
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                pullFailures += 1
                Self.progressSyncDiagnostic = "failed: \(error.localizedDescription)"
                print("Nuvio watch progress sync failed: \(error.localizedDescription)")
            }
            isApplyingRemote = false
            let settingsSnapshot = self.snapshotSettingsKeys(for: activeProfile.id)
            // A setting edited while the pull was applied is not observed: any difference counts.
            if let key = currentSyncKey(),
               !ProfileSettingsSnapshot.areEqual(settingsSnapshot, self.lastKnownSettingsSnapshot) {
                unsentPushes.add(.settings, for: key)
            }
            self.lastKnownSettingsSnapshot = settingsSnapshot

            // Keep a successful progress snapshot's derived row rebuild even
            // when a later retry fails; a subsequent success coalesces it.
            if didSaveWatchProgress {
                ContinueWatchingBuilder.scheduleRebuild(reason: "account pull")
            }

            let pullWasIncomplete = pullFailures > 0 || !profileSettingsReconciled
            if pullWasIncomplete, automaticAccountPullRetryCount < 2 {
                automaticAccountPullRetryCount += 1
                Self.accountSyncDiagnostic = "retrying account data (\(automaticAccountPullRetryCount)/2)"
                try await Task.sleep(
                    nanoseconds: UInt64(automaticAccountPullRetryCount) * 1_000_000_000
                )
                try ensureStillSyncing(profileId: activeProfile.id)
                await pullThenPush(generation: generation)
                return
            }

            if pullWasIncomplete {
                profileSyncError = "Some account data couldn't be loaded. Retry the account sync."
                Self.accountSyncDiagnostic = "account data partially loaded"
            } else {
                automaticAccountPullRetryCount = 0
                // Not before the end: during a passive retry the picker keeps its message and focus.
                profileSyncError = nil
            }

            // Home can already be loading from an earlier revision while the
            // add-on and catalog settings above are still landing. Always
            // request one final rebuild from the complete synced snapshot.
            NotificationCenter.default.post(name: Self.homeContentSyncedNotification, object: nil)
            if !pullWasIncomplete {
                Self.accountSyncDiagnostic = "home inputs pulled"
            }
            // The post-login screen represents the complete initial sync. Do
            // not reveal the picker while progress/add-ons are still being
            // written under the newly imported profile.
            let rawInputsElapsedMs = Double(
                DispatchTime.now().uptimeNanoseconds - accountDataPullStartedAt
            ) / 1_000_000
            print("[NuvioSync] raw account inputs ready in \(String(format: "%.0f", rawInputsElapsedMs))ms")
            releasePostLoginGate(generation: generation)
            // Plugin repositories install in the background; Home doesn't wait.
            Task { @MainActor [weak self] in
                await self?.pullPluginRepositories(
                    session: session,
                    activeProfile: activeProfile,
                    remoteProfileId: remoteProfileId
                )
            }

            // Record the pull time so background passive refreshes (refreshAccountIfIdle)
            // respect the minimum refresh interval floor and do not hammer the server in a tight loop.
            if let key = currentSyncKey() {
                lastCompletedPullAt[key] = Date()
                if !pullWasIncomplete {
                    unsentPushes.add(Self.scopesKeptByStores(profileId: activeProfile.id, accountID: key), for: key)
                    let isFirst = completedInitialPullKeys.insert(key).inserted
                    let scopes = unsentPushes.scopesToPush(afterPullFor: key, isFirst: isFirst)
                    pendingPushScopes.formUnion(scopes)
                    unsentPushes.add(scopes, for: key)
                }
            }

            // Enable pushes only after a complete pull; pushing a snapshot built
            // from a partial pull could overwrite remote state we never saw.
            guard !pullWasIncomplete else { return }
            // Collection visibility can be edited while isApplyingRemote blocks
            // scheduling, or before the first Home snapshot/initial pull exists.
            let configuredCollectionIds = Set(CollectionsStore.collections().map(\.id))
            if TVHomeCatalogOrder.pendingCollectionVisibility().keys.contains(where: { configuredCollectionIds.contains($0) }) {
                scheduleHomeCatalogPush()
            }
            await flushPendingPushesNow()
        } catch is CancellationError {
            guard generation == pullGeneration else { return }
            isApplyingRemoteProfiles = false
            isApplyingRemote = false
            Self.accountSyncDiagnostic = "cancelled; retry pending"
        } catch {
            guard generation == pullGeneration else { return }
            isApplyingRemoteProfiles = false
            isApplyingRemote = false
            if let key = currentSyncKey() {
                lastCompletedPullAt[key] = Date()
            }
            // "JWT expired" on every request is not a sync failure to retry —
            // it is a session the user has to renew, and saying so is the only
            // way an account that syncs nothing stops looking like an empty one.
            if authManager.sessionNeedsReauthentication {
                Self.accountSyncDiagnostic = "session expired — sign in again"
                print("Nuvio sync stopped: \(Self.reauthenticationMessage)")
                return
            }
            Self.accountSyncDiagnostic = "failed: \(error.localizedDescription)"
            print("Nuvio sync failed: \(error.localizedDescription)")
            // Keep profile recovery inside this same login-owned task. Running
            // it as detached background work used to lower the gate here and
            // expose Guest while recovery was still actively pulling.
            if profileViewModel.profiles.allSatisfy(Self.isPlaceholderProfile) {
                profileSyncError = "Couldn't load the account yet: \(error.localizedDescription)"
                if await backfillAccountProfiles() {
                    await pullThenPush(generation: generation)
                }
            }
        }
    }

    /// Re-pulls account profiles a few times after the initial post-login pull
    /// came back empty. That first read often races a just-issued token and
    /// returns nothing even though the account has profiles; the who's-watching
    /// screen would then be left showing the local "Nuvio Guest" placeholder
    /// until the user picks a profile (which triggers a fresh pull) and returns.
    /// This stays awaited by the post-login bootstrap so the placeholder cannot
    /// be selected while a recoverable account read is still in progress.
    private func backfillAccountProfiles() async -> Bool {
        print("Nuvio sync starting profile backfill (post-login read yielded no profiles).")
        // Backoff between attempts (seconds); spans ~55s so a slow backend
        // that only makes a fresh account's profiles readable well after the
        // token is issued still gets caught.
        let delays: [UInt64] = [2, 3, 4, 6, 8, 10, 10, 12]
        for seconds in delays {
            do {
                try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                try ensureStillSyncing()
            } catch {
                return false
            }
            guard let authManager, let profileViewModel else { return false }
            guard let session = await authManager.validSessionForSync(validateWithServer: true) else {
                continue
            }
            guard (try? ensureStillSyncing()) != nil else { return false }
            let remote: [RemoteProfile]
            do {
                var pulled = try await client.pullProfiles(session: session)
                if pulled.isEmpty {
                    let initialProfiles = defaultInitialProfiles()
                    try await client.pushProfiles(session: session, profiles: initialProfiles)
                    pulled = try await client.pullProfiles(session: session)
                }
                remote = pulled
            } catch let error as AuthError where error.statusCode == 401 {
                _ = await authManager.refreshSessionForSync()
                continue
            } catch {
                continue
            }
            guard !remote.isEmpty else {
                print("Nuvio sync profile backfill attempt still empty.")
                continue
            }
            let merged = ProfileSyncIndexStore.localProfiles(
                from: remote,
                preserving: profileViewModel.profiles
            )
            isApplyingRemote = true
            let applied = profileViewModel.applyRemoteProfiles(merged)
            observedActiveProfileId = profileViewModel.activeProfile?.id
            isApplyingRemote = false
            guard applied else {
                print("Nuvio sync could not apply backfilled profiles; retrying.")
                continue
            }
            profileSyncError = nil
            print("Nuvio sync backfilled \(remote.count) profile(s) before profile selection.")
            return true
        }
        print("Nuvio sync profile backfill gave up after \(delays.count) attempts.")
        return false
    }

    /// Pushes a locally edited collections blob to the account (same
    /// `sync_push_collections` contract as Android).
    ///
    /// Always pull-merges first: a Settings edit on this Apple TV must not
    /// wipe collections that only exist on Android (created after the last
    /// full pull, or never decoded locally). Intentional deletes of ids that
    /// were present in the last pull still go through.
    private func pushCollectionsEdit(_ raw: [[String: Any]], originatingProfileId: String) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        guard AuthConfig.isConfigured else { return }
        guard let authManager, authManager.isAuthenticated else { return }
        guard let profileViewModel,
              let activeProfile = profileViewModel.activeProfile ?? profileViewModel.profiles.first else { return }

        guard activeProfile.id == originatingProfileId,
              CollectionsStore.activeProfileId == originatingProfileId,
              let editSyncKey = currentSyncKey() else { return }

        let remoteProfileId = ProfileSyncIndexStore.remoteId(
            for: activeProfile,
            in: profileViewModel.profiles
        )
        let previouslyPulledIds = CollectionsStore.lastPulledCollectionIds()

        Task { @MainActor [weak self] in
            guard let self, let session = await authManager.validSessionForSync() else { return }
            do {
                guard self.currentSyncKey() == editSyncKey else { return }
                try self.ensureStillSyncing(profileId: originatingProfileId, accountId: session.userId)
                var payload = raw
                if let remoteBlob = try await self.client.pullCollections(
                    session: session,
                    remoteProfileId: remoteProfileId
                ),
                   let remoteRows = Self.collectionsArray(from: remoteBlob) {
                    guard self.currentSyncKey() == editSyncKey else { return }
                    try self.ensureStillSyncing(profileId: originatingProfileId, accountId: session.userId)
                    payload = CollectionsStore.mergeLocalEdit(
                        local: raw,
                        remote: remoteRows,
                        previouslyPulledIds: previouslyPulledIds
                    )
                }

                guard self.currentSyncKey() == editSyncKey else { return }
                try self.ensureStillSyncing(profileId: originatingProfileId, accountId: session.userId)
                try await self.client.pushCollections(
                    session: session,
                    remoteProfileId: remoteProfileId,
                    rawCollections: payload
                )
                guard self.currentSyncKey() == editSyncKey else { return }
                try self.ensureStillSyncing(profileId: originatingProfileId, accountId: session.userId)
                // Keep local cache aligned with what we uploaded (includes
                // remote-only rows we preserved).
                if let data = try? JSONSerialization.data(withJSONObject: payload) {
                    CollectionsStore.applyRemote(data)
                }
                print("Nuvio sync pushed \(payload.count) collection(s).")
            } catch {
                print("Nuvio collections push failed: \(error.localizedDescription)")
            }
        }
    }

    private static func collectionsArray(from data: Data) -> [[String: Any]]? {
        let object = try? JSONSerialization.jsonObject(with: data)
        if let array = object as? [[String: Any]] { return array }
        if let text = object as? String,
           let inner = text.data(using: .utf8),
           let array = (try? JSONSerialization.jsonObject(with: inner)) as? [[String: Any]] {
            return array
        }
        return nil
    }

    /// Applies the account's provider credentials (MDBList, TMDB, debrid,
    /// Trakt app, and Simkl app — non-empty values only).
    /// A failure leaves the stored values as they are.
    private func pullProviderCredentials(session: AuthSession, remoteProfileId: Int, localProfileId: String) async {
        do {
            let rows = try await client.pullProviderCredentials(session: session, remoteProfileId: remoteProfileId)
            let changed = ProviderCredentialSync.apply(
                rows: rows,
                to: ProfileSettings.store(for: localProfileId),
                profileScope: localProfileId
            )
            if !changed.isEmpty {
                print("Nuvio sync applied provider credentials: \(changed.map(\.rawValue).joined(separator: ", "))")
            }
        } catch is CancellationError {
            return
        } catch {
            print("Nuvio provider credential pull failed: \(error.localizedDescription)")
        }
    }

    /// Sends a key saved on this Apple TV to the account, merged into the
    /// rows the account already has.
    func pushProviderCredential(_ provider: ProviderCredentialSync.Provider) {
        pushProviderCredentials([provider])
    }

    /// Sends one or more provider credentials saved on this Apple TV in a
    /// single serialized pull-merge-push so concurrent or multi-field saves
    /// never overwrite each other.
    func pushProviderCredentials(_ providers: [ProviderCredentialSync.Provider]) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        let pushable = providers.filter(\.isPushed)
        guard !pushable.isEmpty else { return }
        let previousTask = providerCredentialPushTask
        let task = Task { @MainActor in
            await previousTask?.value
            guard let authManager, let profileViewModel,
                  let key = currentSyncKey(), completedInitialPullKeys.contains(key),
                  let session = await authManager.validSessionForSync(),
                  let activeProfile = profileViewModel.activeProfile ?? profileViewModel.profiles.first else { return }
            let remoteProfileId = ProfileSyncIndexStore.remoteId(for: activeProfile, in: profileViewModel.profiles)
            let store = ProfileSettings.store(for: activeProfile.id)
            var valuesToPush: [ProviderCredentialSync.Provider: String] = [:]
            for provider in pushable {
                let value = ProviderCredentialSync.localValue(
                    for: provider,
                    in: store,
                    profileScope: activeProfile.id
                )
                // An empty field never clears the account's key: leaving the field
                // without typing commits it too.
                guard !value.isEmpty else { continue }
                valuesToPush[provider] = value
            }
            guard !valuesToPush.isEmpty else { return }
            do {
                try ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
                let rows = try await client.pullProviderCredentials(session: session, remoteProfileId: remoteProfileId)
                let remoteKeys = ProviderCredentialSync.remoteKeys(in: rows)
                let changed = valuesToPush.filter { remoteKeys[$0.key] != $0.value }
                guard !changed.isEmpty else { return }
                try ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
                try await client.pushProviderCredentials(
                    session: session,
                    remoteProfileId: remoteProfileId,
                    rows: ProviderCredentialSync.pushRows(merging: changed, into: rows)
                )
                let pushedNames = changed.keys.map(\.rawValue).sorted().joined(separator: ", ")
                print("Nuvio sync pushed provider credentials: \(pushedNames)")
            } catch is CancellationError {
                return
            } catch {
                print("Nuvio provider credential push failed: \(error.localizedDescription)")
            }
        }
        providerCredentialPushTask = task
    }

    private func pushLocalSnapshots(scopes: SyncPushScope = .all) async {
        guard isEnabled else { return }
        guard let authManager, let profileViewModel else { return }
        guard let key = currentSyncKey(), completedInitialPullKeys.contains(key) else { return }
        let droppedQueueCount = self.droppedQueueCount
        guard let session = await authManager.validSessionForSync() else { return }
        guard let activeProfile = profileViewModel.activeProfile ?? profileViewModel.profiles.first else { return }

        let remoteProfileId = ProfileSyncIndexStore.remoteId(
            for: activeProfile,
            in: profileViewModel.profiles
        )
        do {
            try ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
            WatchedStore.setNuvioSyncAccountBinding(
                "\(session.userId):\(remoteProfileId)",
                profileId: activeProfile.id
            )
            if scopes.contains(.settings) {
                // A push racing a sign-out would upload the freshly wiped (empty)
                // local snapshots over the account's server data — abort between
                // steps the moment auth flips.
                try ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
                try await client.pushProfileSettings(
                    session: session,
                    remoteProfileId: remoteProfileId,
                    localProfileId: activeProfile.id
                )
                self.lastKnownSettingsSnapshot = self.snapshotSettingsKeys(for: activeProfile.id)
                markSent(.settings, for: key, droppedQueueCount: droppedQueueCount)
            }

            guard Self.watchStateSyncEnabled(for: activeProfile.id) else { return }

            // `activeProfile` falls back to `profiles.first`, but the stores it
            // reads from are pointed at whatever profile is genuinely active.
            // Deciding ownership from one profile's settings while uploading
            // another profile's rows is how watch state escaped the gate during
            // the launch window, before profile selection had settled.
            guard WatchedStore.activeProfileId == activeProfile.id else { return }

            if scopes.contains(.watched) {
                try ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
                guard try await pushPendingLibraryMutations(
                    session: session,
                    remoteProfileId: remoteProfileId,
                    profileId: activeProfile.id
                ) else { return }
                try ensureStillSyncing(profileId: activeProfile.id, accountId: session.userId)
            }

            let ownsLibrary = Self.ownsLibrary(for: activeProfile.id)
            if scopes.contains(.library) && ownsLibrary {
                try ensureStillSyncing(profileId: activeProfile.id)
                try await client.pushLibrary(
                    session: session,
                    remoteProfileId: remoteProfileId,
                    localProfileId: activeProfile.id
                )
                markSent(.library, for: key, droppedQueueCount: droppedQueueCount)
            }

            let ownsWatchState = Self.ownsWatchState(for: activeProfile.id)
            var pushedProgressCount = 0
            if ownsWatchState {
                if scopes.contains(.watched) {
                    try ensureStillSyncing(profileId: activeProfile.id)
                    try await client.pushWatched(
                        session: session,
                        remoteProfileId: remoteProfileId,
                        profileId: activeProfile.id
                    )
                    markSent(.watched, for: key, droppedQueueCount: droppedQueueCount)
                }
                if scopes.contains(.progress) {
                    try ensureStillSyncing(profileId: activeProfile.id)
                    pushedProgressCount = try await client.pushWatchProgress(
                        session: session,
                        remoteProfileId: remoteProfileId,
                        profileId: activeProfile.id
                    )
                    markSent(.progress, for: key, droppedQueueCount: droppedQueueCount)
                }
            }

            var pushedParts: [String] = []
            if scopes.contains(.settings) {
                pushedParts.append("settings")
            }
            if scopes.contains(.library) && ownsLibrary {
                pushedParts.append("\(LibraryStore.items().count) library item(s)")
            }
            if scopes.contains(.watched) && ownsWatchState {
                pushedParts.append("\(WatchedStore.items().count) watched")
            }
            if scopes.contains(.progress) && ownsWatchState && pushedProgressCount > 0 {
                pushedParts.append("\(pushedProgressCount) progress item(s)")
            }
            if !pushedParts.isEmpty {
                print("Nuvio sync pushed \(pushedParts.joined(separator: "; ")).")
            }
        } catch is CancellationError {
            // Signed out mid-push: stop quietly, nothing was corrupted.
        } catch {
            print("Nuvio sync push failed: \(error.localizedDescription)")
        }
    }

    private func pushPendingLibraryMutations(
        session: AuthSession,
        remoteProfileId: Int,
        profileId: String
    ) async throws -> Bool {
        let accountID = "\(session.userId):\(remoteProfileId)"
        let mutations = WatchedStore.pendingLibraryMutations(
            provider: .nuvioSync,
            profileId: profileId,
            readyOnly: true
        )
        for mutation in mutations {
            guard mutation.accountID == accountID,
                  mutation.profileID == profileId else {
                continue
            }
            try ensureStillSyncing(profileId: profileId, accountId: session.userId)
            do {
                try await client.pushWatchedLibraryMutation(
                    mutation,
                    session: session,
                    remoteProfileId: remoteProfileId
                )
            } catch {
                _ = WatchedStore.deferLibraryMutation(
                    id: mutation.id,
                    provider: .nuvioSync,
                    accountID: accountID,
                    profileId: profileId
                )
                throw error
            }
            try ensureStillSyncing(profileId: profileId, accountId: session.userId)
            guard WatchedStore.acknowledgeLibraryMutation(
                id: mutation.id,
                provider: .nuvioSync,
                accountID: accountID,
                profileId: profileId
            ) else { return false }
        }
        return true
    }

    /// Pushes the complete local add-on list to the account. The public RPC is
    /// full-replace, so omitted rows (including an entirely empty list) must be
    /// allowed to delete their remote counterparts.
    /// Replaces the account's plugin repositories with this Apple TV's list
    /// (Android's `sync_push_plugins`: url, name, enabled, sort_order).
    private func pushPluginRepositories(originatingProfileId: String) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        guard AuthConfig.isConfigured else { return }
        guard let authManager, authManager.isAuthenticated else { return }
        guard let profileViewModel,
              let activeProfile = profileViewModel.activeProfile ?? profileViewModel.profiles.first else { return }
        guard activeProfile.id == originatingProfileId,
              ProfileSettings.activeProfileID == originatingProfileId,
              let editSyncKey = currentSyncKey() else { return }
        let remoteProfileId = ProfileSyncIndexStore.remoteId(
            for: activeProfile,
            in: profileViewModel.profiles
        )
        // A profile that reads the primary profile's plugins doesn't own that list.
        guard remoteProfileId == 1 || !activeProfile.usesPrimaryPlugins else { return }
        let rows: [[String: Any]] = PluginStore.shared.repositoryURLsForSync.enumerated().map { index, item in
            ["url": item.url, "name": item.name, "enabled": true, "sort_order": index, "repo_type": item.repoType]
        }

        Task { @MainActor [weak self] in
            guard let self, let session = await authManager.validSessionForSync() else { return }
            do {
                guard self.currentSyncKey() == editSyncKey,
                      ProfileSettings.activeProfileID == originatingProfileId else { return }
                try self.ensureStillSyncing(profileId: originatingProfileId, accountId: session.userId)
                try await self.client.pushPlugins(
                    session: session,
                    remoteProfileId: remoteProfileId,
                    rows: rows
                )
                print("Nuvio sync pushed \(rows.count) plugin repositories.")
            } catch {
                print("Nuvio plugin push failed: \(error.localizedDescription)")
            }
        }
    }

    /// Installs the account's plugin repositories after an account pull. When
    /// the account has none but this Apple TV does, the local list is pushed
    /// instead (Android's first-sync rule). Failures only log.
    private func pullPluginRepositories(session: AuthSession, activeProfile: Profile, remoteProfileId: Int) async {
        let pluginProfileId = activeProfile.usesPrimaryPlugins && remoteProfileId != 1 ? 1 : remoteProfileId
        do {
            let rows = try await client.pullPlugins(session: session, remoteProfileId: pluginProfileId)
            let urls = rows.sorted { $0.sortOrder < $1.sortOrder }.map(\.url)
            let applied = await PluginStore.shared.applyRemoteRepositories(urls, profileID: activeProfile.id)
            if !applied {
                pushPluginRepositories(originatingProfileId: activeProfile.id)
            }
        } catch is CancellationError {
            return
        } catch {
            print("Nuvio plugin sync failed: \(error.localizedDescription)")
        }
    }

    func canPushAddonPreferences(forSyncKey syncKey: String) -> Bool {
        completedAddonPullKeys.contains(syncKey) || completedInitialPullKeys.contains(syncKey)
    }

    private func pushAddonPreferences(_ preferences: [StreamAddonPreference], originatingProfileId: String) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        let normalizedPreferences = Self.normalizedAddonPreferences(preferences)
        guard AuthConfig.isConfigured else { return }
        guard let authManager, authManager.isAuthenticated else { return }
        guard let profileViewModel,
              let activeProfile = profileViewModel.activeProfile ?? profileViewModel.profiles.first else { return }
        guard activeProfile.id == originatingProfileId,
              ProfileSettings.activeProfileID == originatingProfileId,
              let editSyncKey = currentSyncKey() else { return }
        guard canPushAddonPreferences(forSyncKey: editSyncKey) else {
            print("Nuvio sync deferred add-on push until initial add-on pull completes for \(editSyncKey).")
            return
        }

        let remoteProfileId = ProfileSyncIndexStore.remoteId(
            for: activeProfile,
            in: profileViewModel.profiles
        )
        // The public profile contract allows a secondary profile to consume
        // profile 1's add-ons. It is read-only from that secondary profile;
        // pushing its local view would replace the primary profile's full set.
        guard remoteProfileId == 1 || !activeProfile.usesPrimaryAddons else { return }
        let knownRows = lastPulledAddonRows

        Task { @MainActor [weak self] in
            guard let self, let session = await authManager.validSessionForSync() else { return }
            var payload: [[String: Any]] = []

            for (index, preference) in normalizedPreferences.enumerated() {
                let known = knownRows.first {
                    Self.normalizedAddonURL($0.url) == preference.url
                }
                var row: [String: Any] = [
                    "url": preference.url,
                    "sort_order": index,
                    "enabled": preference.enabled
                ]
                let nameToUse = preference.name ?? known?.name
                if let nameToUse, !nameToUse.isEmpty { row["name"] = nameToUse }
                payload.append(row)
            }

            do {
                guard self.currentSyncKey() == editSyncKey,
                      ProfileSettings.activeProfileID == originatingProfileId else { return }
                try self.ensureStillSyncing(profileId: originatingProfileId, accountId: session.userId)
                try await self.client.pushAddons(
                    session: session,
                    remoteProfileId: remoteProfileId,
                    rows: payload
                )
                print("Nuvio sync pushed \(payload.count) add-on(s) after settings update.")
            } catch {
                print("Nuvio add-on push failed: \(error.localizedDescription)")
            }
        }
    }

    private static func normalizedAddonPreferences(_ preferences: [StreamAddonPreference]) -> [StreamAddonPreference] {
        var seen: [String: StreamAddonPreference] = [:]
        var orderedKeys: [String] = []
        for preference in preferences {
            guard let url = normalizedAddonURL(preference.url) else { continue }
            if let existing = seen[url] {
                let mergedName = (existing.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? existing.name
                    : preference.name
                seen[url] = StreamAddonPreference(url: url, enabled: existing.enabled, name: mergedName)
            } else {
                seen[url] = StreamAddonPreference(url: url, enabled: preference.enabled, name: preference.name)
                orderedKeys.append(url)
            }
        }
        return orderedKeys.compactMap { seen[$0] }
    }

    private static func normalizedAddonURL(_ rawValue: String) -> String? {
        CinemetaCatalogRepository.normalizedManifestURL(from: rawValue)?.absoluteString
    }

    private func currentSyncKey() -> String? {
        guard let authManager, let profileViewModel else { return nil }
        guard case let .fullAccount(userId, _) = authManager.authState else { return nil }
        // Read the published array once so both the fallback selection and the
        // remote-index lookup use the same main-actor snapshot.
        let profiles = profileViewModel.profiles
        guard let activeProfile = profileViewModel.activeProfile ?? profiles.first else {
            return nil
        }
        let remoteProfileId = ProfileSyncIndexStore.remoteId(
            for: activeProfile,
            in: profiles
        )
        return "\(userId):\(remoteProfileId)"
    }

    /// The locally seeded Guest that exists before account sync. "Nuvio User"
    /// is also the legitimate default name returned by Nuvio accounts and must
    /// not be mistaken for an unsynced placeholder.
    private static func isPlaceholderProfile(_ profile: Profile) -> Bool {
        if profile.id == "guest" { return true }
        // Compatibility with an older fresh-install seed that used remote slot
        // 1 locally. Synced primary profiles are marked admin, so a real account
        // profile named "Nuvio Guest" is not mistaken for the placeholder.
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return profile.id == "1" && !profile.isAdmin && profile.avatarId.isEmpty
            && name == "nuvio guest"
    }

    /// Whether Nuvio Sync is the account that *owns* watch state.
    ///
    /// `watchProgressSource` names exactly one owner. When that owner is Trakt
    /// or Simkl, their snapshot is reconciled into the same local `WatchedStore`
    /// the push reads from — so an unconditional push copies another tracker's
    /// history into the Nuvio account, where it then outlives disconnecting
    /// that tracker. Only upload watch state Nuvio Sync is actually the source
    /// of. The local store keeps the merged view either way; this gates the
    /// upload, not the merge.
    static func ownsWatchState(for profileId: String) -> Bool {
        let store = ProfileSettings.store(for: profileId)
        if RemoteTrackingState.isNuvioSyncScrobbleEnabled(in: store) {
            return true
        }
        let source = TraktSettingsStore.watchProgressSource(in: store)
        switch source {
        case .nuvioSync:
            return true
        case .trakt:
            return !TraktAuthStore.isAuthenticated(in: store)
        case .simkl:
            return !SimklAuthStore.state(in: store, profileScope: profileId).isAuthenticated(in: store)
        case .mdblist:
            return !MdbListRuntimeSession.isAuthenticated(
                in: store,
                profileScope: profileId
            )
        case .wetrakr:
            return !WeTrakrRuntimeSession.isAuthenticated(
                in: store,
                profileScope: profileId
            )
        }
    }

    /// Whether Nuvio Sync owns the library, on the same rule as
    /// ``ownsWatchState(for:)`` — `librarySourceMode` names one owner, and a
    /// Trakt or Simkl watchlist is reconciled into the same local
    /// `LibraryStore` this push reads from. The two settings are independent,
    /// so a profile can own one and not the other.
    private static func ownsLibrary(for profileId: String) -> Bool {
        let store = ProfileSettings.store(for: profileId)
        let mode = TraktSettingsStore.librarySourceMode(in: store)
        switch mode {
        case .local:
            return true
        case .trakt:
            return !TraktAuthStore.isAuthenticated(in: store)
        case .simkl:
            return !SimklAuthStore.state(in: store, profileScope: profileId).isAuthenticated(in: store)
        case .mdblist:
            return !MdbListRuntimeSession.isAuthenticated(
                in: store,
                profileScope: profileId
            )
        case .wetrakr:
            return !WeTrakrRuntimeSession.isAuthenticated(
                in: store,
                profileScope: profileId
            )
        }
    }

    static func watchStateSyncEnabled(for profileId: String) -> Bool {
        let defaults = ProfileSettings.store(for: profileId)
        if let value = defaults.object(forKey: SettingsKey.accountSyncWatchState) as? Bool {
            return value
        }
        return true
    }

    /// Removes the persisted local→remote profile-slot bindings. Called on
    /// sign-out so a future account's profiles don't inherit stale mappings.
    static func eraseProfileIndexBindings() {
        ProfileSyncIndexStore.eraseAll()
    }
}

enum ProfileSyncIndexStore {
    private static let prefix = "nuvio.tv.sync.profileIndex."

    static func eraseAll() {
        let defaults = UserDefaults.standard
        defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(prefix) }
            .forEach { defaults.removeObject(forKey: $0) }
    }

    static func remoteId(for profile: Profile, in profiles: [Profile]) -> Int {
        if let numeric = Int(profile.id), (1...6).contains(numeric) {
            bind(localId: profile.id, remoteId: numeric)
            return numeric
        }

        let key = prefix + profile.id
        let stored = UserDefaults.standard.integer(forKey: key)
        if (1...6).contains(stored) {
            return stored
        }

        let used = Set(profiles.compactMap { candidate -> Int? in
            if candidate.id == profile.id { return nil }
            if let numeric = Int(candidate.id), (1...6).contains(numeric) { return numeric }
            let mapped = UserDefaults.standard.integer(forKey: prefix + candidate.id)
            return (1...6).contains(mapped) ? mapped : nil
        })
        let assigned = (1...6).first(where: { !used.contains($0) }) ?? 1
        bind(localId: profile.id, remoteId: assigned)
        return assigned
    }

    static func localProfiles(from remoteProfiles: [RemoteProfile], preserving localProfiles: [Profile]) -> [Profile] {
        var localByRemoteId: [Int: Profile] = [:]
        localProfiles.forEach { profile in
            // `guest` is a temporary signed-out/install seed, not an account
            // profile identity. Preserving it caused remote profile 1 and all
            // downloaded Home data to remain scoped to `guest` after login.
            guard profile.id != "guest" else { return }
            let remoteId: Int
            if let numeric = Int(profile.id), (1...6).contains(numeric) {
                remoteId = numeric
            } else {
                let mapped = UserDefaults.standard.integer(forKey: prefix + profile.id)
                guard (1...6).contains(mapped) else { return }
                remoteId = mapped
            }
            localByRemoteId[remoteId] = localByRemoteId[remoteId] ?? profile
        }

        return remoteProfiles
            .sorted { $0.profileIndex < $1.profileIndex }
            .map { remote in
                let preservedProfile = localByRemoteId[remote.profileIndex]
                let localId = preservedProfile?.id ?? String(remote.profileIndex)
                bind(localId: localId, remoteId: remote.profileIndex)
                return Profile(
                    id: localId,
                    name: remote.name.isEmpty ? "Nuvio User" : remote.name,
                    isPinProtected: remote.pinEnabled ?? preservedProfile?.isPinProtected ?? false,
                    isAdmin: remote.profileIndex == 1,
                    // The web app stores custom image links in avatar_url,
                    // while catalog selections use avatar_id.
                    avatarId: remote.effectiveAvatarValue,
                    usesPrimaryAddons: remote.usesPrimaryAddons,
                    usesPrimaryPlugins: remote.usesPrimaryPlugins,
                    profileBackgroundId: remote.profileBackgroundId,
                    profileBackgroundUrl: remote.profileBackgroundUrl,
                    avatarColorHex: remote.avatarColorHex
                )
            }
    }

    private static func bind(localId: String, remoteId: Int) {
        let key = prefix + localId
        guard UserDefaults.standard.integer(forKey: key) != remoteId else { return }
        UserDefaults.standard.set(remoteId, forKey: key)
    }
}

/// Stable per-install identity required by current Nuvio mutation RPCs. It lets
/// delta/event sync distinguish this Apple TV's writes from another client.
/// Shared installation identity for sync registration and Watch Party membership.
enum SyncClientIdentity {
    private static let defaultsKey = "client_instance_id"
    private static let prefix = "nuvio-tv-"

    static func current() -> String {
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: defaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           isValid(stored) {
            return stored
        }

        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let generated = prefix + suffix
        defaults.set(generated, forKey: defaultsKey)
        return generated
    }

    private static func isValid(_ value: String) -> Bool {
        guard (16...96).contains(value.count) else { return false }
        return value.allSatisfy { character in
            character.isLetter || character.isNumber || character == "-" || character == "_"
        }
    }
}

enum CustomPosterSettingsSyncMapper {
    static let featureKey = "layout_settings"
    static let patternKey = "custom_poster_url_pattern"
    static let enabledScreensKey = "custom_poster_enabled_screens"

    struct Values: Equatable {
        var pattern: String?
        var enabledScreens: String?
    }

    static func export(
        pattern: String,
        enabledScreens: String?,
        existing: [String: Any]?
    ) -> [String: Any] {
        var feature = existing ?? [:]
        feature[patternKey] = ["type": "string", "value": pattern]
        if let enabledScreens {
            let canonicalScreens = enabledScreens == "all"
                ? CustomPosterScreen.storageValue(for: Set(CustomPosterScreen.allCases))
                : enabledScreens
            feature[enabledScreensKey] = ["type": "string", "value": canonicalScreens]
        } else {
            feature.removeValue(forKey: enabledScreensKey)
        }
        return feature
    }

    static func importing(_ remote: Any?, preserving current: Values) -> Values {
        guard let feature = remote as? [String: Any] else { return current }
        let remotePattern = stringValue(feature[patternKey])
        let remoteScreens = stringValue(feature[enabledScreensKey])
        guard remotePattern != nil || remoteScreens != nil else { return current }

        var result = current
        if let remotePattern { result.pattern = remotePattern }
        if let remoteScreens {
            result.enabledScreens = remoteScreens
        } else {
            result.enabledScreens = CustomPosterScreen.storageValue(for: Set(CustomPosterScreen.allCases))
        }
        return result
    }

    private static func stringValue(_ value: Any?) -> String? {
        guard let encoded = value as? [String: Any],
              encoded["type"] as? String == "string" else {
            return nil
        }
        return encoded["value"] as? String
    }
}

/// Translates between tvOS card styling presets (points & labels) and Android TV's
/// `PosterCardStyleRepository` preferences (dp values & landscape/label toggles).
enum PosterCardStyleSyncMapper {
    static let featureKey = "poster_card_style_settings_payload"

    static func cornerRadiusDp(for rawValue: String?) -> Int {
        let option = CardCornerRadiusOption.from(rawValue: rawValue)
        switch option {
        case .sharp: return 0
        case .subtle: return 4
        case .classic: return 8
        case .rounded: return 12
        case .pill: return 16
        }
    }

    static func cornerRadiusOption(for dp: Int) -> CardCornerRadiusOption {
        if dp <= 0 {
            return .sharp
        } else if dp <= 6 {
            return .subtle
        } else if dp <= 10 {
            return .classic
        } else if dp <= 14 {
            return .rounded
        } else {
            return .pill
        }
    }

    static func widthDp(for rawValue: String?) -> Int {
        let option = CardSizeOption.from(rawValue: rawValue)
        switch option {
        case .compact: return 104
        case .dense: return 112
        case .standard: return 120
        case .balanced: return 126
        case .comfort: return 134
        case .large: return 140
        }
    }

    static func cardSizeOption(for widthDp: Int) -> CardSizeOption {
        if widthDp < 108 {
            return .compact
        } else if widthDp <= 116 {
            return .dense
        } else if widthDp <= 123 {
            return .standard
        } else if widthDp <= 130 {
            return .balanced
        } else if widthDp <= 137 {
            return .comfort
        } else {
            return .large
        }
    }

    static func exportPayload(
        cardCornerRadius: String?,
        cardSize: String?,
        existingPayload: String?
    ) -> String {
        var existingDict: [String: Any] = [:]
        if let payload = existingPayload?.trimmingCharacters(in: .whitespacesAndNewlines),
           !payload.isEmpty,
           let data = payload.data(using: .utf8),
           let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            existingDict = parsed
        }

        let cornerRadius = cornerRadiusDp(for: cardCornerRadius)
        let width = widthDp(for: cardSize)
        let height = (width * 3) / 2
        let catalogLandscapeModeEnabled = existingDict["catalogLandscapeModeEnabled"] as? Bool ?? false
        let hideLabelsEnabled = existingDict["hideLabelsEnabled"] as? Bool ?? false

        let payloadDict: [String: Any] = [
            "widthDp": width,
            "heightDp": height,
            "cornerRadiusDp": cornerRadius,
            "catalogLandscapeModeEnabled": catalogLandscapeModeEnabled,
            "hideLabelsEnabled": hideLabelsEnabled
        ]

        if let data = try? JSONSerialization.data(withJSONObject: payloadDict, options: [.sortedKeys]),
           let jsonString = String(data: data, encoding: .utf8) {
            return jsonString
        }
        return ""
    }

    static func importPayload(_ remote: Any?) -> (cornerRadiusOption: CardCornerRadiusOption?, cardSizeOption: CardSizeOption?) {
        guard let remote else { return (nil, nil) }
        var dict: [String: Any]?
        if let jsonString = remote as? String,
           let data = jsonString.data(using: .utf8),
           let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            dict = parsed
        } else if let parsed = remote as? [String: Any] {
            dict = parsed
        }
        guard let dict else { return (nil, nil) }

        var radiusResult: CardCornerRadiusOption?
        if let cornerRadiusDp = (dict["cornerRadiusDp"] as? NSNumber)?.intValue {
            radiusResult = cornerRadiusOption(for: cornerRadiusDp)
        }

        var sizeResult: CardSizeOption?
        if let widthDp = (dict["widthDp"] as? NSNumber)?.intValue {
            sizeResult = cardSizeOption(for: widthDp)
        }

        return (radiusResult, sizeResult)
    }
}

/// Translates Continue Watching and Up Next preferences between tvOS settings and Android TV's
/// `ContinueWatchingPreferencesRepository` payload.
enum ContinueWatchingSyncMapper {
    static let featureKey = "continue_watching_settings_payload"
    static let androidTraktFeatureKey = "trakt_settings"
    static let androidDismissedNextUpKeysKey = "dismissed_next_up_keys"
    private static let dismissalKeySeparator = "|"
    private static let legacyDismissalKeySeparator = "\u{1f}"

    struct DismissalKeysImport: Equatable {
        let isPresent: Bool
        let keys: Set<String>?
    }

    static func dismissalKeysForImport(
        androidTraktFeature: Any?,
        legacyPayload: Any?
    ) -> DismissalKeysImport {
        let android = androidDismissalKeys(from: androidTraktFeature)
        if android.isPresent { return android }
        let legacyKeys = importPayload(legacyPayload).dismissedKeys
        return DismissalKeysImport(isPresent: legacyKeys != nil, keys: legacyKeys)
    }

    static func androidDismissalKeys(from feature: Any?) -> DismissalKeysImport {
        guard let feature else {
            return DismissalKeysImport(isPresent: false, keys: nil)
        }
        guard let featureDictionary = feature as? [String: Any] else {
            return DismissalKeysImport(isPresent: true, keys: nil)
        }
        guard let rawEntry = featureDictionary[androidDismissedNextUpKeysKey] else {
            return DismissalKeysImport(isPresent: false, keys: nil)
        }
        guard let entry = rawEntry as? [String: Any],
              entry["type"] as? String == "string_set",
              let values = entry["value"] as? [Any],
              values.allSatisfy({ $0 is String }) else {
            return DismissalKeysImport(isPresent: true, keys: nil)
        }
        let keys = Set(values.compactMap { value -> String? in
            guard let rawValue = value as? String else { return nil }
            return androidWildcardKey(from: rawValue)
        })
        return DismissalKeysImport(isPresent: true, keys: keys)
    }

    static func exportAndroidTraktFeature(
        existing: [String: Any]?,
        dismissedKeys: Set<String>
    ) -> [String: Any] {
        var feature = existing ?? [:]
        let contentIDs = Set(dismissedKeys.compactMap { contentID(fromDismissalKey: $0) })
        feature[androidDismissedNextUpKeysKey] = [
            "type": "string_set",
            "value": Array(contentIDs).sorted()
        ]
        return feature
    }

    private static func androidWildcardKey(from rawValue: String) -> String? {
        guard let id = contentID(fromDismissalKey: rawValue) else { return nil }
        return "\(id)\(dismissalKeySeparator)-1\(dismissalKeySeparator)-1"
    }

    private static func contentID(fromDismissalKey key: String) -> String? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let currentSeparator = Character(dismissalKeySeparator)
        let legacySeparator = Character(legacyDismissalKeySeparator)
        let delimiter = trimmed.firstIndex(of: currentSeparator)
            ?? trimmed.firstIndex(of: legacySeparator)
        let id = (delimiter.map { String(trimmed[..<$0]) } ?? trimmed)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    static func sortModeToWire(_ sortMode: String?) -> String {
        switch sortMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "streaming style":
            return "STREAMING_STYLE"
        case "separate upcoming row":
            return "DEFAULT"
        default:
            return "DEFAULT"
        }
    }

    static func sortModeFromWire(_ wire: String?) -> String {
        switch wire?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "STREAMING_STYLE":
            return "Streaming Style"
        default:
            return "Default"
        }
    }

    static func exportPayload(
        localProfileId: String? = nil,
        isVisible: Bool? = nil,
        upNextFromFurthestEpisode: Bool,
        showUnairedNextUp: Bool,
        continueWatchingSort: String?,
        useEpisodeThumbnails: Bool? = nil,
        existingPayload: String?,
        mobilePayload: String? = nil
    ) -> String {
        var existingDict: [String: Any] = [:]
        if let payload = existingPayload?.trimmingCharacters(in: .whitespacesAndNewlines),
           !payload.isEmpty,
           let data = payload.data(using: .utf8),
           let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            existingDict = parsed
        }

        let resolvedIsVisible = isVisible ?? (existingDict["isVisible"] as? Bool ?? true)
        let style = existingDict["style"] as? String ?? "Card"
        let useEpisodeThumbnails = useEpisodeThumbnails
            ?? (existingDict["use_episode_thumbnails_in_cw"] as? Bool ?? true)
        let blurNextUp = existingDict["blur_continue_watching_next_up"] as? Bool ?? false
        let localDismissed = ContinueWatchingDismissStore.keysForExport(profileId: localProfileId)
        let showResumePromptOnLaunch = existingDict["showResumePromptOnLaunch"] as? Bool ?? true
        let sortMode = sortModeToWire(continueWatchingSort)

        var payloadDict: [String: Any] = [
            "isVisible": resolvedIsVisible,
            "style": style,
            "upNextFromFurthestEpisode": upNextFromFurthestEpisode,
            "use_episode_thumbnails_in_cw": useEpisodeThumbnails,
            "show_unaired_next_up": showUnairedNextUp,
            "blur_continue_watching_next_up": blurNextUp,
            "dismissedNextUpKeys": Array(localDismissed).sorted(),
            "showResumePromptOnLaunch": showResumePromptOnLaunch,
            "sort_mode": sortMode
        ]
        // The Apple TV keeps its own On Select choice, because its default
        // differs from the other apps'. Theirs is passed through unchanged.
        // This row is shared with Android TV, so its own value comes first
        // and the mobile row's only fills a gap.
        let mobileDict = mobilePayload?.data(using: .utf8)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        if let clickAction = existingDict["click_action"] ?? mobileDict?["click_action"] {
            payloadDict["click_action"] = clickAction
        }

        if let data = try? JSONSerialization.data(withJSONObject: payloadDict, options: [.sortedKeys]),
           let jsonString = String(data: data, encoding: .utf8) {
            return jsonString
        }
        return ""
    }

    static func importPayload(_ remote: Any?) -> (isVisible: Bool?, upNextFromFurthestEpisode: Bool?, showUnairedNextUp: Bool?, sortMode: String?, dismissedKeys: Set<String>?) {
        guard let remote else { return (nil, nil, nil, nil, nil) }
        var dict: [String: Any]?
        if let jsonString = remote as? String,
           let data = jsonString.data(using: .utf8),
           let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            dict = parsed
        } else if let parsed = remote as? [String: Any] {
            dict = parsed
        }
        guard let dict else { return (nil, nil, nil, nil, nil) }

        let isVisible = dict["isVisible"] as? Bool
        let upNext = dict["upNextFromFurthestEpisode"] as? Bool
        let showUnaired = (dict["show_unaired_next_up"] as? Bool) ?? (dict["showUnairedNextUp"] as? Bool)
        var sortMode: String?
        if let rawSort = dict["sort_mode"] as? String {
            sortMode = sortModeFromWire(rawSort)
        }
        let dismissedKeys = (dict["dismissedNextUpKeys"] as? [String]).map { Set($0) }

        return (isVisible, upNext, showUnaired, sortMode, dismissedKeys)
    }

    /// "Prefer Episode Thumbnails in Continue Watching" from the account's
    /// payload, or nil when it has none.
    static func useEpisodeThumbnails(from remote: Any?) -> Bool? {
        if let jsonString = remote as? String,
           let data = jsonString.data(using: .utf8),
           let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return parsed["use_episode_thumbnails_in_cw"] as? Bool
        }
        return (remote as? [String: Any])?["use_episode_thumbnails_in_cw"] as? Bool
    }
}

/// Translates between tvOS player/playback settings and Android TV / mobile `player_settings`.
enum PlayerSettingsSyncMapper {
    static let featureKey = "player_settings"
    static let streamAutoPlayModeRemoteKey = "stream_auto_play_mode"
    static let smartStreamUseTopResultRemoteKey = "smart_stream_use_top_result"
    static let smartStreamSelectionRemoteKey = "smart_stream_selection"

    /// Mobile owns the complete shared player feature. Preserve any tv-only
    /// fields only when mobile does not already define the same key.
    static func mergeRemoteSettings(mobile: [String: Any]?, tv: [String: Any]?) -> [String: Any] {
        var merged = mobile ?? [:]
        for (key, value) in tv ?? [:] where merged[key] == nil { merged[key] = value }
        return merged
    }

    /// tvOS owns only the mapped values it exports; those values overlay the
    /// preserved shared feature without removing mobile-only settings.
    static func overlayOwnedSettings(_ existing: [String: Any], with owned: [String: Any]) -> [String: Any] {
        var merged = existing
        for (key, value) in owned { merged[key] = value }
        return merged
    }

    /// Translates tvOS "Use Top Result" / "Auto Select Stream" into cross-platform wire format
    /// (`"FIRST_STREAM"` / `"MANUAL"` / `"REGEX_MATCH"`).
    static func autoPlayModeToWire(useTopResult: Bool, smartSelection: Bool, existingWireMode: String?) -> String {
        if useTopResult && smartSelection {
            return "FIRST_STREAM"
        }
        if existingWireMode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "REGEX_MATCH" {
            return "REGEX_MATCH"
        }
        return "MANUAL"
    }

    /// Translates cross-platform `"stream_auto_play_mode"` into tvOS flags.
    static func autoPlayModeFromWire(_ wire: String?) -> (useTopResult: Bool, smartSelection: Bool)? {
        guard let mode = wire?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !mode.isEmpty else {
            return nil
        }
        switch mode {
        case "FIRST_STREAM":
            return (useTopResult: true, smartSelection: true)
        case "MANUAL", "REGEX_MATCH":
            return (useTopResult: false, smartSelection: false)
        default:
            return nil
        }
    }

    static let remoteToLocalKeyMappings: [(remote: String, local: String)] = [
        ("preferred_audio_language", SettingsKey.audioLanguage),
        ("preferred_subtitle_language", SettingsKey.subtitleLanguage),
        ("secondary_preferred_subtitle_language", SettingsKey.subtitleLanguageSecondary),
        ("subtitle_use_forced_subtitles", SettingsKey.forcedSubtitles),
        ("stream_auto_play_next_episode_enabled", SettingsKey.autoPlayNext),
        // "stream_auto_play_timeout_seconds" is not read. On the other apps
        // it is how long auto-select waits for add-ons, with a default of 3,
        // and the Apple TV's own wait (Stream Selection Timeout) defaults to
        // a different rule, so it stays in the Apple TV's own settings. It
        // used to be read into the Next Episode countdown, which it is not.
        ("stream_auto_play_prefer_binge_group", SettingsKey.streamAutoPlayPreferBingeGroup),
        ("stream_auto_play_reuse_binge_group", SettingsKey.streamAutoPlayReuseBingeGroup),
        ("stream_cached_only", SettingsKey.cachedOnlyStreams),
        ("cached_only_streams", SettingsKey.cachedOnlyStreams),
        ("preserve_addon_stream_order", SettingsKey.preserveAddonStreamOrder),
        ("stream_preserve_addon_order", SettingsKey.preserveAddonStreamOrder),
        ("stream_sort_mode", SettingsKey.streamSortOption),
        ("smart_stream_selection", SettingsKey.smartStreamSelection),
        ("stream_reuse_last_link_enabled", SettingsKey.reuseLastLink),
        ("stream_reuse_last_link_cache_hours", SettingsKey.reuseLastLinkCacheHours),
        ("smart_stream_use_top_result", SettingsKey.smartStreamUseTopResult),
        ("smart_stream_quality", SettingsKey.smartStreamQuality),
        ("external_player_forward_subtitles", SettingsKey.externalPlayerForwardSubtitles),
        ("frame_rate_matching", SettingsKey.frameRateMatching),
        ("player_show_pip", SettingsKey.playerShowPiP),
        ("player_show_episodes", SettingsKey.playerShowEpisodes),
        ("player_show_sources", SettingsKey.playerShowSources),
        ("player_show_subtitles", SettingsKey.playerShowSubtitles),
        ("player_show_audio", SettingsKey.playerShowAudio),
        ("player_show_speed", SettingsKey.playerShowSpeed),
        ("player_show_engine_switch", SettingsKey.playerShowEngineSwitch),
        ("seek_preview_enabled", SettingsKey.seekPreviewEnabled),
        ("show_player_loading_status", SettingsKey.showLoadingStatus),
        ("player_show_loading_status", SettingsKey.showLoadingStatus)
    ]

    static let localToRemoteKeyMappings: [(local: String, remote: String)] = [
        (SettingsKey.audioLanguage, "preferred_audio_language"),
        (SettingsKey.subtitleLanguage, "preferred_subtitle_language"),
        (SettingsKey.subtitleLanguageSecondary, "secondary_preferred_subtitle_language"),
        (SettingsKey.forcedSubtitles, "subtitle_use_forced_subtitles"),
        (SettingsKey.autoPlayNext, "stream_auto_play_next_episode_enabled"),
        // The Next Episode countdown is not sent as
        // "stream_auto_play_timeout_seconds": see the note above. The
        // account's value for that key is carried over as it is.
        (SettingsKey.streamAutoPlayPreferBingeGroup, "stream_auto_play_prefer_binge_group"),
        (SettingsKey.streamAutoPlayReuseBingeGroup, "stream_auto_play_reuse_binge_group"),
        (SettingsKey.cachedOnlyStreams, "stream_cached_only"),
        (SettingsKey.preserveAddonStreamOrder, "preserve_addon_stream_order"),
        (SettingsKey.streamSortOption, "stream_sort_mode"),
        (SettingsKey.smartStreamSelection, "smart_stream_selection"),
        (SettingsKey.reuseLastLink, "stream_reuse_last_link_enabled"),
        (SettingsKey.reuseLastLinkCacheHours, "stream_reuse_last_link_cache_hours"),
        (SettingsKey.smartStreamUseTopResult, "smart_stream_use_top_result"),
        (SettingsKey.smartStreamQuality, "smart_stream_quality"),
        (SettingsKey.externalPlayerForwardSubtitles, "external_player_forward_subtitles"),
        (SettingsKey.frameRateMatching, "frame_rate_matching"),
        (SettingsKey.playerShowPiP, "player_show_pip"),
        (SettingsKey.playerShowEpisodes, "player_show_episodes"),
        (SettingsKey.playerShowSources, "player_show_sources"),
        (SettingsKey.playerShowSubtitles, "player_show_subtitles"),
        (SettingsKey.playerShowAudio, "player_show_audio"),
        (SettingsKey.playerShowSpeed, "player_show_speed"),
        (SettingsKey.playerShowEngineSwitch, "player_show_engine_switch"),
        (SettingsKey.seekPreviewEnabled, "seek_preview_enabled"),
        (SettingsKey.showLoadingStatus, "show_player_loading_status")
    ]

    static func exportPayload(
        localProfileId: String,
        existing: [String: Any]?,
        encodeValue: (Any) -> [String: Any]?
    ) -> [String: Any] {
        let defaults = ProfileSettings.store(for: localProfileId)
        let feature = existing ?? [:]
        var owned: [String: Any] = [:]
        for (localKey, remoteKey) in localToRemoteKeyMappings {
            guard let value = defaults.object(forKey: localKey),
                  let encoded = encodeValue(value) else {
                continue
            }
            owned[remoteKey] = encoded
        }

        // Cross-platform sync for "Auto-play first source" (Android TV, mobile, desktop, web, tvOS).
        let useTopResult = (defaults.object(forKey: SettingsKey.smartStreamUseTopResult) as? Bool) ?? false
        let smartSelection = (defaults.object(forKey: SettingsKey.smartStreamSelection) as? Bool) ?? false
        let existingWireMode: String? = {
            if let dict = feature[streamAutoPlayModeRemoteKey] as? [String: Any] {
                return dict["value"] as? String
            }
            return feature[streamAutoPlayModeRemoteKey] as? String
        }()

        let wireMode = autoPlayModeToWire(
            useTopResult: useTopResult,
            smartSelection: smartSelection,
            existingWireMode: existingWireMode
        )
        if let encodedMode = encodeValue(wireMode) {
            owned[streamAutoPlayModeRemoteKey] = encodedMode
        }
        if let encodedTopResult = encodeValue(useTopResult && smartSelection) {
            owned[smartStreamUseTopResultRemoteKey] = encodedTopResult
        }

        return overlayOwnedSettings(feature, with: owned)
    }

    static func importPayload(
        _ remote: [String: Any]?,
        localProfileId: String,
        decodeValue: ([String: Any]) -> Any?
    ) {
        guard let remote, !remote.isEmpty else { return }
        let defaults = ProfileSettings.store(for: localProfileId)

        for (remoteKey, localKey) in remoteToLocalKeyMappings {
            guard let rawRemote = remote[remoteKey] else { continue }
            if let encoded = rawRemote as? [String: Any],
               let value = decodeValue(encoded) {
                defaults.setIfChanged(value, forKey: localKey)
            } else if let value = rawRemote as? String {
                defaults.setIfChanged(value, forKey: localKey)
            } else if let value = rawRemote as? Bool {
                defaults.setIfChanged(value, forKey: localKey)
            } else if let value = rawRemote as? Int {
                defaults.setIfChanged(value, forKey: localKey)
            } else if let value = (rawRemote as? NSNumber)?.intValue {
                defaults.setIfChanged(value, forKey: localKey)
            }
        }

        // Cross-platform sync for "Auto-play first source" / "Use Top Result"
        // Check "stream_auto_play_mode" first (used by Android TV, mobile, desktop, web).
        let rawAutoPlayMode: String? = {
            if let dict = remote[streamAutoPlayModeRemoteKey] as? [String: Any] {
                return (decodeValue(dict) as? String) ?? (dict["value"] as? String)
            }
            return remote[streamAutoPlayModeRemoteKey] as? String
        }()

        if let translated = autoPlayModeFromWire(rawAutoPlayMode) {
            defaults.setIfChanged(translated.useTopResult, forKey: SettingsKey.smartStreamUseTopResult)
            if remote[smartStreamSelectionRemoteKey] == nil {
                defaults.setIfChanged(translated.smartSelection, forKey: SettingsKey.smartStreamSelection)
            }
        } else if let rawTopResult = remote[smartStreamUseTopResultRemoteKey] {
            let useTop: Bool = {
                if let dict = rawTopResult as? [String: Any] {
                    return (decodeValue(dict) as? Bool) ?? (dict["value"] as? Bool) ?? false
                }
                return (rawTopResult as? Bool) ?? false
            }()
            defaults.setIfChanged(useTop, forKey: SettingsKey.smartStreamUseTopResult)
            if useTop {
                defaults.setIfChanged(true, forKey: SettingsKey.smartStreamSelection)
            }
        }
    }
}

/// Translates between tvOS MDBList integration settings and Android TV / mobile `mdblist_settings`.
enum MdbListSyncMapper {
    static let featureKey = "mdblist_settings"

    static let remoteToLocalKeyMappings: [(remote: String, local: String)] = [
        ("mdblist_enabled", SettingsKey.mdbListEnabled),
        ("mdblist_use_imdb", SettingsKey.mdbListUseImdb),
        ("mdblist_use_tmdb", SettingsKey.mdbListUseTmdb),
        ("mdblist_use_tomatoes", SettingsKey.mdbListUseTomatoes),
        ("mdblist_use_metacritic", SettingsKey.mdbListUseMetacritic),
        ("mdblist_use_trakt", SettingsKey.mdbListUseTrakt),
        ("mdblist_use_letterboxd", SettingsKey.mdbListUseLetterboxd),
        ("mdblist_use_audience", SettingsKey.mdbListUseAudience),
        ("mdblist_use_myanimelist", SettingsKey.mdbListUseMyAnimeList),
        ("mdblist_use_mal", SettingsKey.mdbListUseMyAnimeList),
        ("mdblist_use_tvdb", SettingsKey.mdbListUseTvdb)
    ]

    static let localToRemoteKeyMappings: [(local: String, remote: String)] = [
        (SettingsKey.mdbListEnabled, "mdblist_enabled"),
        (SettingsKey.mdbListUseImdb, "mdblist_use_imdb"),
        (SettingsKey.mdbListUseTmdb, "mdblist_use_tmdb"),
        (SettingsKey.mdbListUseTomatoes, "mdblist_use_tomatoes"),
        (SettingsKey.mdbListUseMetacritic, "mdblist_use_metacritic"),
        (SettingsKey.mdbListUseTrakt, "mdblist_use_trakt"),
        (SettingsKey.mdbListUseLetterboxd, "mdblist_use_letterboxd"),
        (SettingsKey.mdbListUseAudience, "mdblist_use_audience"),
        (SettingsKey.mdbListUseMyAnimeList, "mdblist_use_myanimelist"),
        (SettingsKey.mdbListUseTvdb, "mdblist_use_tvdb")
    ]
}

/// Translates between tvOS theme / focus accent / AMOLED settings and Android TV's `theme_settings`.
enum ThemeSettingsSyncMapper {
    static let featureKey = "theme_settings"

    static func themeToWire(_ theme: String?) -> String? {
        // A custom accent exists only on the Apple TV. Nothing is sent for
        // it, so the account keeps the theme it has.
        if let theme, SettingsAccent.isCustom(theme) { return nil }
        guard let theme = theme?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !theme.isEmpty else {
            return nil
        }
        switch theme {
        case "rose", "pink": return "ROSE"
        case "emerald", "green": return "EMERALD"
        case "amber", "yellow", "orange": return "AMBER"
        case "violet", "purple": return "VIOLET"
        case "sky", "ocean", "blue": return "OCEAN"
        case "crimson", "red": return "CRIMSON"
        case "white": return "WHITE"
        default:
            return theme.uppercased()
        }
    }

    static func wireToTheme(_ wire: String?) -> String? {
        guard let wire = wire?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !wire.isEmpty else {
            return nil
        }
        switch wire {
        case "ROSE": return SettingsAccent.rose.rawValue
        case "EMERALD": return SettingsAccent.emerald.rawValue
        case "AMBER": return SettingsAccent.amber.rawValue
        case "VIOLET": return SettingsAccent.violet.rawValue
        case "OCEAN": return SettingsAccent.sky.rawValue
        case "WHITE": return SettingsAccent.white.rawValue
        case "CRIMSON": return SettingsAccent.rose.rawValue
        default: return nil
        }
    }

    static func exportPayload(localProfileId: String, existing: [String: Any]? = nil) -> [String: Any] {
        let defaults = ProfileSettings.store(for: localProfileId)
        var result = existing ?? [:]

        if let theme = defaults.string(forKey: SettingsKey.theme),
           let wireTheme = themeToWire(theme) {
            result["selectedTheme"] = [
                "type": "string",
                "value": wireTheme
            ]
        }

        if let amoled = defaults.object(forKey: SettingsKey.amoled) as? Bool {
            result["amoledEnabled"] = [
                "type": "boolean",
                "value": amoled
            ]
        }

        if let liquidGlass = defaults.object(forKey: SettingsKey.liquidGlassCards) as? Bool {
            result["liquidGlassNativeTabBarEnabled"] = [
                "type": "boolean",
                "value": liquidGlass
            ]
        }

        return result
    }

    static func importPayload(_ remote: [String: Any]?, localProfileId: String) {
        guard let remote else { return }
        let defaults = ProfileSettings.store(for: localProfileId)

        let rawTheme = (remote["selectedTheme"] as? [String: Any])?["value"] as? String ?? remote["selectedTheme"] as? String
        // The account never holds this Apple TV's custom accent (see
        // `themeToWire`), so its theme does not replace one. Picking a
        // built-in accent here follows the account again.
        let hasCustomAccent = SettingsAccent.isCustom(defaults.string(forKey: SettingsKey.theme) ?? "")
        if !hasCustomAccent, let localTheme = wireToTheme(rawTheme) {
            defaults.setIfChanged(localTheme, forKey: SettingsKey.theme)
        }

        if let rawAmoled = (remote["amoledEnabled"] as? [String: Any])?["value"] as? Bool ?? remote["amoledEnabled"] as? Bool {
            defaults.setIfChanged(rawAmoled, forKey: SettingsKey.amoled)
        }

        if let rawLiquidGlass = (remote["liquidGlassNativeTabBarEnabled"] as? [String: Any])?["value"] as? Bool ?? remote["liquidGlassNativeTabBarEnabled"] as? Bool {
            defaults.setIfChanged(rawLiquidGlass, forKey: SettingsKey.liquidGlassCards)
        }
    }
}

final class NuvioAPIClient {
    private static let pullPageSize = 500
    private static let settingsPlatform = "tv"
    private static let mobileSettingsPlatform = "mobile"
    private static let settingsFeature = "tvos_settings"
    private static let streamBadgeSettingsFeature = "stream_badge_settings"
    /// Shared with Android TV (`ProfileSettingsSyncService` / `DebridSettingsDataStore`).
    private static let debridSettingsFeature = "debrid_settings"
    /// Shared with Android TV's TMDB settings repository.
    private static let tmdbSettingsFeature = "tmdb_settings"
    /// Shared with Android TV's PosterCardStyleRepository.
    private static let posterCardStyleSettingsFeature = "poster_card_style_settings_payload"
    private static let layoutSettingsFeature = CustomPosterSettingsSyncMapper.featureKey
    /// Shared with Android TV's PlayerSettingsStorage.
    private static let playerSettingsFeature = "player_settings"
    /// Shared with Android TV's ContinueWatchingPreferencesRepository.
    private static let continueWatchingSettingsFeature = "continue_watching_settings_payload"
    /// Shared with Android TV's MdbListSettingsStorage.
    private static let mdbListSettingsFeature = "mdblist_settings"
    /// Shared with Android TV's ThemeSettingsStorage.
    private static let themeSettingsFeature = "theme_settings"

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }
    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
    private var lastPulledProfileSettingsJSON: [String: Any]?
    private var lastPulledMobileProfileSettingsJSON: [String: Any]?
    private var lastPulledHomeCatalogSettingsJSON: [String: Any]?

    private static func validAvatarURL(_ value: String) -> String? {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            return nil
        }
        return value
    }

    /// Registers this installation in the account's linked-device list. This
    /// is separate from the sync origin ID: the latter prevents a client from
    /// reacting to its own writes, while this RPC gives the account page a
    /// human-readable device and client version.
    @MainActor
    func registerCurrentDevice(session: AuthSession) async throws {
        let device = UIDevice.current
        let clientVersion = NuvioDeviceRegistrationCapability.clientVersion
        let deviceName = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let platform = "\(device.systemName) \(device.systemVersion)"

        try await rpcVoid(
            "register_current_device",
            session: session,
            params: [
                "p_installation_id": SyncClientIdentity.current(),
                "p_client_name": "Nuvio tvOS",
                "p_client_version": clientVersion,
                "p_platform": platform,
                "p_device_name": deviceName.isEmpty ? "Apple TV" : deviceName
            ],
            timeout: 20
        )
    }

    func pullProfiles(session: AuthSession) async throws -> [RemoteProfile] {
        let rows: LossyRows<RemoteProfile> = try await rpcRows(
            "sync_pull_profiles",
            session: session,
            params: [:],
            timeout: 20
        )
        if rows.rawCount > 0, rows.elements.isEmpty {
            throw AuthError(message: "The profile response was not in a supported format.")
        }

        // Profile rows intentionally exclude PIN secrets. Android obtains the
        // protection flags from this dedicated RPC, then verifies entered PINs
        // server-side. Mirror that contract so a clean Apple TV install does
        // not silently render every account profile as unlocked.
        do {
            let lockRows: LossyRows<RemoteProfileLockState> = try await rpcRows(
                "sync_pull_profile_locks",
                session: session,
                params: [:]
            )
            let locks = Dictionary(uniqueKeysWithValues: lockRows.elements.map {
                ($0.profileIndex, $0.pinEnabled)
            })
            return rows.elements.map { profile in
                profile.withPinEnabled(locks[profile.profileIndex] ?? profile.pinEnabled)
            }
        } catch {
            print("Nuvio profile lock sync failed; preserving the last known lock state: \(error.localizedDescription)")
            return rows.elements
        }
    }

    fileprivate func verifyProfilePin(
        session: AuthSession,
        remoteProfileId: Int,
        pin: String
    ) async throws -> RemoteProfilePinVerification {
        let rows: LossyRows<RemoteProfilePinVerification> = try await rpcRows(
            "verify_profile_pin",
            session: session,
            params: [
                "p_profile_id": remoteProfileId,
                "p_pin": pin
            ]
        )
        return rows.elements.first ?? RemoteProfilePinVerification(
            unlocked: false,
            retryAfterSeconds: 0
        )
    }

    func setProfilePin(
        session: AuthSession,
        remoteProfileId: Int,
        pin: String,
        currentPin: String?
    ) async throws {
        var params: [String: Any] = [
            "p_profile_id": remoteProfileId,
            "p_pin": pin
        ]
        if let currentPin, !currentPin.isEmpty {
            params["p_current_pin"] = currentPin
        }
        try await rpcVoid("set_profile_pin", session: session, params: params)
    }

    func clearProfilePin(
        session: AuthSession,
        remoteProfileId: Int,
        currentPin: String?
    ) async throws {
        var params: [String: Any] = ["p_profile_id": remoteProfileId]
        if let currentPin, !currentPin.isEmpty {
            params["p_current_pin"] = currentPin
        }
        try await rpcVoid("clear_profile_pin", session: session, params: params)
    }

    fileprivate func pullAddons(session: AuthSession, remoteProfileId: Int) async throws -> [RemoteAddon] {
        let rows: LossyRows<RemoteAddon> = try await rest(
            "addons?select=%2A&profile_id=eq.\(remoteProfileId)&order=sort_order",
            session: session
        )
        if rows.rawCount > 0, rows.elements.isEmpty {
            throw AuthError(message: "The add-on response was not in a supported format.")
        }
        return rows.elements
    }

    /// Pulls the account's collections blob (`sync_pull_collections`, same
    /// contract as the Android app). Returns the raw `collections_json` array
    /// re-encoded as Data, or nil when the account has none.
    func pullCollections(session: AuthSession, remoteProfileId: Int) async throws -> Data? {
        let data = try await rpcData(
            "sync_pull_collections",
            session: session,
            params: ["p_profile_id": remoteProfileId]
        )
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let blob = rows.first?["collections_json"],
              !(blob is NSNull) else {
            return nil
        }
        // Backend may return a JSON array or a double-encoded JSON string.
        if let array = blob as? [[String: Any]] {
            return try JSONSerialization.data(withJSONObject: array)
        }
        if let text = blob as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "null" else { return nil }
            if let inner = trimmed.data(using: .utf8),
               let array = try? JSONSerialization.jsonObject(with: inner) as? [[String: Any]] {
                return try JSONSerialization.data(withJSONObject: array)
            }
            // Already a JSON array string — pass through for applyRemote.
            return trimmed.data(using: .utf8)
        }
        return try JSONSerialization.data(withJSONObject: blob)
    }

    func applyAddons(_ addons: [RemoteAddon], localProfileId: String) throws -> (appliedCount: Int, didChange: Bool) {
        let receivedPreferences = addons
            .sorted { $0.sortOrder < $1.sortOrder }
            .compactMap { addon -> StreamAddonPreference? in
                guard let url = CinemetaCatalogRepository.normalizedManifestURL(from: addon.url) else { return nil }
                let trimmedName = addon.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                let nameToUse = (trimmedName?.isEmpty == false) ? trimmedName : nil
                return StreamAddonPreference(url: url.absoluteString, enabled: addon.enabled, name: nameToUse)
            }

        if !addons.isEmpty && receivedPreferences.isEmpty {
            throw AuthError(message: "None of the downloaded add-on rows contained a valid manifest URL.")
        }

        let defaults = ProfileSettings.store(for: localProfileId)
        let currentPreferences = CinemetaCatalogRepository.configuredStreamAddonPreferences(in: defaults)
        if receivedPreferences.isEmpty && !currentPreferences.isEmpty {
            return (currentPreferences.filter(\.enabled).count, false)
        }

        let preferences = AddonCatalogRemovalStore.filterRemote(receivedPreferences, in: defaults)
        let didChange = currentPreferences != preferences
        if didChange {
            CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(preferences, in: defaults,
                profileID: localProfileId, isLocalEdit: false)
            Task {
                await StremioManifestDataCache.shared.clear()
            }
        }
        if didChange || preferences.allSatisfy(\.enabled) {
            if defaults.object(forKey: SettingsKey.homeCatalogDisabledAddonIDs) != nil {
                defaults.removeObject(forKey: SettingsKey.homeCatalogDisabledAddonIDs)
            }
            if defaults.object(forKey: SettingsKey.homeCatalogDisabledAddonNames) != nil {
                defaults.removeObject(forKey: SettingsKey.homeCatalogDisabledAddonNames)
            }
        }
        return (preferences.filter(\.enabled).count, didChange)
    }

    /// Home-catalog settings platforms in priority order — the shared blob the
    /// mobile/Google-TV apps now write, then the legacy per-platform rows.
    private static let homeCatalogSyncPlatforms = ["home_catalog_shared", "tv", "mobile"]
    private static let homeCatalogSharedSyncPlatform = "home_catalog_shared"

    /// Pulls the account's Home catalog layout (which catalogs show on Home and
    /// in what order), mirroring Android's `HomeCatalogSettingsSyncService`.
    /// Returns the first platform that has any items, preferring the shared blob.
    func pullHomeCatalogSettings(session: AuthSession, remoteProfileId: Int) async throws -> HomeCatalogSyncPayload? {
        try Task.checkCancellation()
        lastPulledHomeCatalogSettingsJSON = nil
        for platform in Self.homeCatalogSyncPlatforms {
            try Task.checkCancellation()
            // Each platform is queried independently so one failing (or absent
            // on older backends) can't stop the others from being tried.
            let pulledSettings = try? await pullHomeCatalogSettingsJSON(
                session: session,
                remoteProfileId: remoteProfileId,
                platform: platform
            )
            try Task.checkCancellation()
            guard let settingsJSON = pulledSettings else { continue }
            lastPulledHomeCatalogSettingsJSON = settingsJSON
            let payload = HomeCatalogSyncPayload(dictionary: settingsJSON)
            if !payload.items.isEmpty { return payload }
        }
        return nil
    }

    func pushHomeCatalogSettings(
        session: AuthSession,
        remoteProfileId: Int,
        items: [[String: Any]],
        showCatalogType: Bool? = nil
    ) async throws {
        // Match Android's shared-payload merge: catalog edits replace only the
        // items while preserving standalone Home settings owned by other apps.
        var settingsJSON = (try? await pullHomeCatalogSettingsJSON(
            session: session,
            remoteProfileId: remoteProfileId,
            platform: Self.homeCatalogSharedSyncPlatform
        )) ?? lastPulledHomeCatalogSettingsJSON ?? [:]
        let remoteItems = settingsJSON["items"] as? [[String: Any]] ?? []
        settingsJSON["items"] = Self.mergeHomeCatalogItems(
            local: items,
            remote: remoteItems
        )
        // The pull applies this field, so the local choice has to be sent
        // or the next pull puts the old value back.
        if let showCatalogType {
            settingsJSON["show_catalog_type"] = showCatalogType
        }
        try await rpcVoid(
            "sync_push_home_catalog_settings",
            session: session,
            params: [
                "p_profile_id": remoteProfileId,
                "p_platform": Self.homeCatalogSharedSyncPlatform,
                "p_settings_json": settingsJSON
            ]
        )
        lastPulledHomeCatalogSettingsJSON = settingsJSON
    }

    private func pullHomeCatalogSettingsJSON(
        session: AuthSession,
        remoteProfileId: Int,
        platform: String
    ) async throws -> [String: Any]? {
        let data = try await rpcData(
            "sync_pull_home_catalog_settings",
            session: session,
            params: ["p_profile_id": remoteProfileId, "p_platform": platform]
        )
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        return rows.first?["settings_json"] as? [String: Any]
    }

    nonisolated static func mergeHomeCatalogItems(
        local: [[String: Any]],
        remote: [[String: Any]]
    ) -> [[String: Any]] {
        var remoteByKey: [String: [String: Any]] = [:]
        for item in remote {
            let key = homeCatalogItemKey(item)
            guard !key.isEmpty, remoteByKey[key] == nil else { continue }
            remoteByKey[key] = item
        }

        var result: [[String: Any]] = []
        var seenKeys = Set<String>()

        for item in local {
            let key = homeCatalogItemKey(item)
            guard !key.isEmpty, seenKeys.insert(key).inserted else { continue }
            var merged = remoteByKey[key] ?? item
            for (k, v) in item {
                // tvOS has no custom-title editor; preserve a title authored on
                // Android instead of replacing it with the local empty default.
                if k == "custom_title", (v as? String)?.isEmpty == true { continue }
                merged[k] = v
            }
            merged["order"] = result.count
            result.append(merged)
        }

        for item in remote {
            let key = homeCatalogItemKey(item)
            guard !key.isEmpty, seenKeys.insert(key).inserted else { continue }
            var preserved = item
            preserved["order"] = result.count
            result.append(preserved)
        }

        return result
    }

    private static func homeCatalogItemKey(_ item: [String: Any]) -> String {
        let isCollection = (item["is_collection"] as? Bool)
            ?? (item["is_collection"] as? NSNumber)?.boolValue
            ?? false
        if isCollection {
            return "collection:\(item["collection_id"] as? String ?? "")"
        }
        return "catalog:\(item["addon_id"] as? String ?? ""):\(item["type"] as? String ?? ""):\(item["catalog_id"] as? String ?? "")"
    }

    /// Applies the pulled Home catalog layout: records the add-on catalog order
    /// (so the repository sorts Home's add-on rows to match the account) and the
    /// set of catalogs hidden from Home (so the repository drops them). Catalog
    /// keys use `<addonId>_<type>_<catalogId>`; collection keys use
    /// `collection_<collectionId>` so rows can be ordered alongside catalogs.
    @discardableResult
    func applyHomeCatalogSettings(_ payload: HomeCatalogSyncPayload, localProfileId: String) -> Bool {
        let removedIDs = AddonCatalogRemovalStore.context(in: ProfileSettings.store(for: localProfileId)).addonIDs
        let items = payload.items.filter { $0.isCollection || !removedIDs.contains($0.addonId) }
        let catalogItems = items.filter { !$0.isCollection }
        let collectionItems = items.filter(\.isCollection)

        // Interleave catalogs and collections in the account's saved order so
        // Home can place collection rows among addon catalogs.
        let orderKeys = items
            .sorted { $0.order < $1.order }
            .map { item -> String in
                if item.isCollection {
                    return "collection_\(item.collectionId)"
                }
                return "\(item.addonId)_\(item.type)_\(item.catalogId)"
            }
        let disabledKeys = catalogItems
            .filter { !$0.enabled }
            .map { "\($0.addonId)_\($0.type)_\($0.catalogId)" }
        var disabledCollectionIds = Set(collectionItems
            .filter { !$0.enabled }
            .map(\.collectionId)
            .filter { !$0.isEmpty })

        var customTitles: [String: String] = [:]
        for item in catalogItems where !item.customTitle.isEmpty {
            let key = "\(item.addonId)_\(item.type)_\(item.catalogId)"
            customTitles[key] = item.customTitle
        }
        for item in collectionItems where !item.customTitle.isEmpty {
            let key = "collection_\(item.collectionId)"
            customTitles[key] = item.customTitle
        }

        let defaults = ProfileSettings.store(for: localProfileId)
        // Do not let a missing/stale remote item undo a user's local choice.
        // Keep it pending until a later pull explicitly confirms that value.
        for (id, enabled) in TVHomeCatalogOrder.pendingCollectionVisibility(in: defaults) {
            if enabled { disabledCollectionIds.remove(id) } else { disabledCollectionIds.insert(id) }
        }
        let currentOrderData = HomeCatalogPayloadStore.data(
            forKey: SettingsKey.homeCatalogSyncedOrder,
            in: defaults,
            profileID: localProfileId
        )
        let currentDisabledData = HomeCatalogPayloadStore.data(
            forKey: SettingsKey.homeCatalogDisabled,
            in: defaults,
            profileID: localProfileId
        )
        let currentDisabledColData = HomeCatalogPayloadStore.data(
            forKey: SettingsKey.homeCollectionDisabled,
            in: defaults,
            profileID: localProfileId
        )
        let currentCustomTitlesData = HomeCatalogPayloadStore.data(
            forKey: SettingsKey.homeCatalogCustomTitles,
            in: defaults,
            profileID: localProfileId
        )
        let currentShowType = defaults.object(forKey: SettingsKey.homeCatalogShowType) as? Bool

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let newOrderData = try? encoder.encode(orderKeys)
        let newDisabledData = try? encoder.encode(disabledKeys)
        let newDisabledColData = try? encoder.encode(disabledCollectionIds.sorted())
        let newCustomTitlesData = try? encoder.encode(customTitles)
        let newShowType = payload.showCatalogType
        guard let newOrderData, let newDisabledData, let newDisabledColData, let newCustomTitlesData else {
            return false
        }

        let didChange = (currentOrderData != newOrderData)
            || (currentDisabledData != newDisabledData)
            || (currentDisabledColData != newDisabledColData)
            || (currentCustomTitlesData != newCustomTitlesData)
            || (currentShowType ?? true) != newShowType

        if didChange {
            let didPersist = HomeCatalogPayloadStore.writeBatch(
                [
                    SettingsKey.homeCatalogSyncedOrder: newOrderData,
                    SettingsKey.homeCatalogDisabled: newDisabledData,
                    SettingsKey.homeCollectionDisabled: newDisabledColData,
                    SettingsKey.homeCatalogCustomTitles: newCustomTitlesData
                ],
                in: defaults,
                profileID: localProfileId
            )
            guard didPersist else { return false }
            defaults.set(newShowType, forKey: SettingsKey.homeCatalogShowType)
        }
        TVHomeCatalogOrder.acknowledgeCollectionVisibility(
            collectionItems.map { (id: $0.collectionId, enabled: $0.enabled) },
            in: defaults
        )
        return didChange
    }

    /// Replaces the profile's collections blob (`sync_push_collections`).
    func pushCollections(session: AuthSession, remoteProfileId: Int, rawCollections: [[String: Any]]) async throws {
        try await rpcVoid(
            "sync_push_collections",
            session: session,
            params: [
                "p_profile_id": remoteProfileId,
                "p_collections_json": rawCollections
            ]
        )
    }

    /// Replaces the profile's addon set (same contract as Android's
    /// `sync_push_addons`): rows carry url, sort_order, enabled, name?.
    func pushAddons(session: AuthSession, remoteProfileId: Int, rows: [[String: Any]]) async throws {
        try await rpcVoid(
            "sync_push_addons",
            session: session,
            params: [
                "p_addons": rows,
                "p_profile_id": remoteProfileId
            ]
        )
    }

    /// The profile's plugin repositories — the account's `plugins` table the
    /// Android and iOS apps read: url, name, enabled, sort_order.
    fileprivate func pullPlugins(session: AuthSession, remoteProfileId: Int) async throws -> [RemotePlugin] {
        let rows: LossyRows<RemotePlugin> = try await rest(
            "plugins?select=%2A&profile_id=eq.\(remoteProfileId)&order=sort_order",
            session: session
        )
        return rows.elements
    }

    /// Replaces the profile's plugin repositories (Android's `sync_push_plugins`).
    func pushPlugins(session: AuthSession, remoteProfileId: Int, rows: [[String: Any]]) async throws {
        try await rpcVoid(
            "sync_push_plugins",
            session: session,
            params: [
                "p_plugins": rows,
                "p_profile_id": remoteProfileId
            ]
        )
    }

    func pushProfiles(session: AuthSession, profiles: [Profile]) async throws {
        let payloads = profiles.prefix(6).map { profile -> [String: Any] in
            var payload: [String: Any] = [
                "profile_index": ProfileSyncIndexStore.remoteId(for: profile, in: profiles),
                "name": profile.name,
                // The server stores whatever is sent, even a missing key as
                // the default blue, so return the color the account holds.
                "avatar_color_hex": profile.avatarColorHex ?? "#1E88E5",
                "uses_primary_addons": profile.usesPrimaryAddons,
                "uses_primary_plugins": profile.usesPrimaryPlugins
            ]
            // Custom links are a separate server field from catalog avatar ids.
            // Omitting both fields preserves a custom remote avatar. The public
            // API defines an explicit null/empty value as a clear, and tvOS
            // currently has no explicit "remove avatar" action.
            let avatarValue = profile.avatarId.trimmingCharacters(in: .whitespacesAndNewlines)
            if let avatarURL = Self.validAvatarURL(avatarValue) {
                payload["avatar_url"] = avatarURL
            } else if !avatarValue.isEmpty {
                payload["avatar_id"] = avatarValue
                // A stored custom link wins over avatar_id on pull, so a
                // catalog choice has to clear it or the old link comes back.
                payload["avatar_url"] = NSNull()
            }
            if let bgId = profile.profileBackgroundId?.trimmingCharacters(in: .whitespacesAndNewlines), !bgId.isEmpty {
                payload["profile_background_id"] = bgId
            }
            if let bgUrl = profile.profileBackgroundUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !bgUrl.isEmpty {
                payload["profile_background_url"] = bgUrl
            }
            return payload
        }
        try await rpcVoid(
            "sync_push_profiles",
            session: session,
            params: [
                "p_client_max_profiles": 6,
                "p_profiles": payloads
            ]
        )
    }

    /// The account's provider credential rows (see `ProviderCredentialSync`).
    func pullProviderCredentials(session: AuthSession, remoteProfileId: Int) async throws -> [[String: Any]] {
        let object = try await rpcJSONObject(
            "sync_pull_provider_credentials",
            session: session,
            params: ["p_profile_id": remoteProfileId]
        )
        return object as? [[String: Any]] ?? []
    }

    /// Sends provider credential rows. Called through `rpcData`, not
    /// `rpcVoid`: the desktop app sends only these two parameters, and
    /// `rpcVoid` would add `p_origin_client_id` to a `sync_push_` call.
    func pushProviderCredentials(session: AuthSession, remoteProfileId: Int, rows: [[String: Any]]) async throws {
        _ = try await rpcData(
            "sync_push_provider_credentials",
            session: session,
            params: ["p_profile_id": remoteProfileId, "p_credentials": rows]
        )
    }

    func pullProfileSettings(
        session: AuthSession,
        remoteProfileId: Int,
        localProfileId: String
    ) async throws -> Bool {
        lastPulledProfileSettingsJSON = nil
        lastPulledMobileProfileSettingsJSON = nil

        async let settingsJSONRequest = pullProfileSettingsJSON(
            session: session,
            remoteProfileId: remoteProfileId,
            platform: Self.settingsPlatform
        )
        async let mobileSettingsJSONRequest = pullProfileSettingsJSON(
            session: session,
            remoteProfileId: remoteProfileId,
            platform: Self.mobileSettingsPlatform
        )
        let settingsJSON = try await settingsJSONRequest
        lastPulledProfileSettingsJSON = settingsJSON
        // Android TV keeps this feature in its mobile-compatible settings blob.
        // Pull it independently so badge packs/settings follow the account even
        // when tvOS has never written a tv blob for this profile.
        let mobileSettingsJSON = try? await mobileSettingsJSONRequest
        lastPulledMobileProfileSettingsJSON = mobileSettingsJSON

        let features = settingsJSON?["features"] as? [String: Any] ?? [:]
        let mobileFeatures = mobileSettingsJSON?["features"] as? [String: Any] ?? [:]
        let androidTraktFeature = features[ContinueWatchingSyncMapper.androidTraktFeatureKey]
        let tvosFeature = features[Self.settingsFeature] as? [String: Any]
        let layoutSettingsFeature = features[Self.layoutSettingsFeature]
        let debridFeature = features[Self.debridSettingsFeature] as? [String: Any]
        let tmdbFeature = features[Self.tmdbSettingsFeature] as? [String: Any]
        // Prefer mobile: Android TV writes there, while tvOS also mirrors the
        // feature into the tv blob for clients that only read that platform.
        let streamBadgeFeature = (mobileFeatures[Self.streamBadgeSettingsFeature] as? [String: Any])
            ?? (features[Self.streamBadgeSettingsFeature] as? [String: Any])
        let posterCardStyleFeature = mobileFeatures[Self.posterCardStyleSettingsFeature]
            ?? features[Self.posterCardStyleSettingsFeature]
        let playerFeature = (mobileFeatures[Self.playerSettingsFeature] as? [String: Any])
            ?? (features[Self.playerSettingsFeature] as? [String: Any])
        let continueWatchingFeature = mobileFeatures[Self.continueWatchingSettingsFeature]
            ?? features[Self.continueWatchingSettingsFeature]
        let mdbListFeature = (mobileFeatures[Self.mdbListSettingsFeature] as? [String: Any])
            ?? (features[Self.mdbListSettingsFeature] as? [String: Any])
        let themeFeature = (mobileFeatures[Self.themeSettingsFeature] as? [String: Any])
            ?? (features[Self.themeSettingsFeature] as? [String: Any])
        let usenetFeature = features[UsenetSettingsSync.featureKey] as? [String: Any]
        let aioFeature = features[AIOSettingsSync.featureKey] as? [String: Any]
        let pluginSettingsFeature = features[PluginSettingsSync.featureKey] as? [String: Any]

        guard tvosFeature != nil || layoutSettingsFeature != nil || debridFeature != nil || tmdbFeature != nil || streamBadgeFeature != nil || posterCardStyleFeature != nil || playerFeature != nil || continueWatchingFeature != nil || androidTraktFeature != nil || mdbListFeature != nil || themeFeature != nil || usenetFeature != nil || aioFeature != nil || pluginSettingsFeature != nil else {
            return false
        }

        let badgeDisplay = StreamBadgeSettingsStore.displaySettings(for: localProfileId)
        if let tvosFeature {
            importSettings(tvosFeature, localProfileId: localProfileId)
        }
        importCustomPosterLayoutSettings(layoutSettingsFeature, localProfileId: localProfileId)
        // Android TV stores debrid keys in a sibling feature on the same "tv" blob.
        importDebridSettings(debridFeature, localProfileId: localProfileId)
        importTmdbSettings(tmdbFeature, localProfileId: localProfileId)
        importStreamBadgeSettings(streamBadgeFeature, localProfileId: localProfileId)
        // An open source list reads these again only when told; the same rules tell it nothing.
        if StreamBadgeSettingsStore.displaySettings(for: localProfileId) != badgeDisplay {
            StreamBadgeSettingsStore.postChanged()
        }
        importPosterCardStyleSettings(posterCardStyleFeature, localProfileId: localProfileId)
        importPlayerSettings(playerFeature, localProfileId: localProfileId)
        importContinueWatchingSettings(
            continueWatchingFeature,
            androidTraktFeature: androidTraktFeature,
            localProfileId: localProfileId
        )
        importMdbListSettings(mdbListFeature, localProfileId: localProfileId)
        ThemeSettingsSyncMapper.importPayload(themeFeature, localProfileId: localProfileId)
        UsenetSettingsSync.importPayload(
            usenetFeature,
            store: ProfileSettings.store(for: localProfileId),
            savePassword: { UsenetCredentialStore.save($0, forServerID: $1, profileScope: localProfileId) },
            removePassword: { UsenetCredentialStore.remove(forServerID: $0, profileScope: localProfileId) }
        )
        PluginSettingsSync.importPayload(
            pluginSettingsFeature,
            store: ProfileSettings.store(for: localProfileId),
            current: { PluginSettingsVault.settings(scraperID: $0, profileScope: localProfileId) },
            save: { PluginSettingsVault.saveFromAccount($0, scraperID: $1, profileScope: localProfileId) }
        )
        // AIOStreams in Nuvio: its settings and configuration, when chosen.
        if let imported = AIOSettingsSync.importPayload(
            aioFeature,
            localBackup: AIOStreamsHost.loadBackup(),
            saveBackup: { backup in
                guard let data = try? JSONSerialization.data(withJSONObject: backup) else { return false }
                return AIOStreamsHost.saveBackup(data)
            }
        ) {
            // AIOStreamsHost lives on the main thread; the pull runs off it.
            Task { @MainActor in
                AIOStreamsHost.shared.syncedFromAccount(imported)
            }
        }
        AddonCatalogRemovalStore.reconcile(in: ProfileSettings.store(for: localProfileId), profileID: localProfileId)
        return true
    }

    private func pullProfileSettingsJSON(
        session: AuthSession,
        remoteProfileId: Int,
        platform: String
    ) async throws -> [String: Any]? {
        let raw = try await rpcJSONObject(
            "sync_pull_profile_settings_blob",
            session: session,
            params: [
                "p_profile_id": remoteProfileId,
                "p_platform": platform
            ]
        )
        guard let rows = raw as? [[String: Any]] else { return nil }
        return rows.first?["settings_json"] as? [String: Any]
    }

    func pushProfileSettings(
        session: AuthSession,
        remoteProfileId: Int,
        localProfileId: String
    ) async throws {
        // Refresh both independent blobs before replacing either. Each upload
        // requires its own successful fresh read so unknown remote fields survive.
        async let latestTVSettingsRequest = pullProfileSettingsJSON(
            session: session,
            remoteProfileId: remoteProfileId,
            platform: Self.settingsPlatform
        )
        async let latestMobileSettingsRequest = pullProfileSettingsJSON(
            session: session,
            remoteProfileId: remoteProfileId,
            platform: Self.mobileSettingsPlatform
        )

        var freshTVSettingsJSON: [String: Any]?
        var tvError: Error?
        do {
            freshTVSettingsJSON = try await latestTVSettingsRequest
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            freshTVSettingsJSON = nil
            tvError = error
        }

        var freshMobileSettingsJSON: [String: Any]?
        var mobileError: Error?
        do {
            freshMobileSettingsJSON = try await latestMobileSettingsRequest
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            freshMobileSettingsJSON = nil
            mobileError = error
        }

        // Cached mobile data can help merge a fresh TV document, but it is not
        // authority to replace the independent mobile document.
        let latestMobileSettingsJSON = freshMobileSettingsJSON
            ?? lastPulledMobileProfileSettingsJSON
            ?? [:]
        let freshTVFeatures = freshTVSettingsJSON?["features"] as? [String: Any] ?? [:]
        let freshAndroidTraktFeature = freshTVFeatures[ContinueWatchingSyncMapper.androidTraktFeatureKey]
        let freshAndroidDismissals = ContinueWatchingSyncMapper.androidDismissalKeys(
            from: freshAndroidTraktFeature
        )
        if freshAndroidDismissals.isPresent, let keys = freshAndroidDismissals.keys {
            ContinueWatchingDismissStore.reconcileRemoteKeys(keys, profileId: localProfileId)
        }
        // This RPC atomically replaces the complete (user, profile, platform)
        // blob. Start from the fresh tv row, or an empty row when none exists,
        // so other Android/TV features survive this update.
        var settingsJSON = freshTVSettingsJSON ?? [:]
        var features = settingsJSON["features"] as? [String: Any] ?? [:]
        features[Self.settingsFeature] = exportSettings(localProfileId: localProfileId)
        let profileDefaults = ProfileSettings.store(for: localProfileId)
        let existingLayoutSettings = features[Self.layoutSettingsFeature] as? [String: Any]
        features[Self.layoutSettingsFeature] = CustomPosterSettingsSyncMapper.export(
            pattern: profileDefaults.string(forKey: SettingsKey.customPosterURLPattern) ?? "",
            enabledScreens: profileDefaults.object(forKey: SettingsKey.customPosterEnabledScreens) as? String,
            existing: existingLayoutSettings
        )
        features[Self.streamBadgeSettingsFeature] = exportStreamBadgeSettings(localProfileId: localProfileId)
        let existingTraktSettings = features[ContinueWatchingSyncMapper.androidTraktFeatureKey] as? [String: Any]
        features[ContinueWatchingSyncMapper.androidTraktFeatureKey] =
            ContinueWatchingSyncMapper.exportAndroidTraktFeature(
                existing: existingTraktSettings,
                dismissedKeys: ContinueWatchingDismissStore.keysForExport(profileId: localProfileId)
            )
        // Keep Android stream-filter preferences while removing old credential fields.
        let existingDebrid = features[Self.debridSettingsFeature] as? [String: Any]
        let debridPayload = exportDebridSettings(
            localProfileId: localProfileId,
            existing: existingDebrid
        )
        features[Self.debridSettingsFeature] = debridPayload
        let existingTmdb = features[Self.tmdbSettingsFeature] as? [String: Any]
        let tmdbPayload = exportTmdbSettings(
            localProfileId: localProfileId,
            existing: existingTmdb
        )
        features[Self.tmdbSettingsFeature] = tmdbPayload
        let existingPosterStyle = (features[Self.posterCardStyleSettingsFeature] as? String)
            ?? (latestMobileSettingsJSON["features"] as? [String: Any])?[Self.posterCardStyleSettingsFeature] as? String
        let posterStylePayload = exportPosterCardStyleSettings(
            localProfileId: localProfileId,
            existingPayload: existingPosterStyle
        )
        features[Self.posterCardStyleSettingsFeature] = posterStylePayload

        let tvPlayer = features[Self.playerSettingsFeature] as? [String: Any]
        let mobilePlayer = (latestMobileSettingsJSON["features"] as? [String: Any])?[Self.playerSettingsFeature] as? [String: Any]
        let existingPlayer = PlayerSettingsSyncMapper.mergeRemoteSettings(mobile: mobilePlayer, tv: tvPlayer)
        let playerPayload = exportPlayerSettings(
            localProfileId: localProfileId,
            existing: existingPlayer
        )
        features[Self.playerSettingsFeature] = playerPayload

        let mobileCW = (latestMobileSettingsJSON["features"] as? [String: Any])?[Self.continueWatchingSettingsFeature] as? String
        let existingCW = (features[Self.continueWatchingSettingsFeature] as? String) ?? mobileCW
        let cwPayload = exportContinueWatchingSettings(
            localProfileId: localProfileId,
            existingPayload: existingCW,
            mobilePayload: mobileCW
        )
        features[Self.continueWatchingSettingsFeature] = cwPayload

        let existingMdbList = (features[Self.mdbListSettingsFeature] as? [String: Any])
            ?? (latestMobileSettingsJSON["features"] as? [String: Any])?[Self.mdbListSettingsFeature] as? [String: Any]
        let mdbListPayload = exportMdbListSettings(
            localProfileId: localProfileId,
            existing: existingMdbList
        )
        features[Self.mdbListSettingsFeature] = mdbListPayload

        let existingTheme = (features[Self.themeSettingsFeature] as? [String: Any])
            ?? (latestMobileSettingsJSON["features"] as? [String: Any])?[Self.themeSettingsFeature] as? [String: Any]
        let themePayload = ThemeSettingsSyncMapper.exportPayload(
            localProfileId: localProfileId,
            existing: existingTheme
        )
        features[Self.themeSettingsFeature] = themePayload

        // tvOS only, and only when the profile opted in (passwords included).
        features[UsenetSettingsSync.featureKey] = UsenetSettingsSync.export(
            store: profileDefaults,
            existing: features[UsenetSettingsSync.featureKey] as? [String: Any],
            password: { UsenetCredentialStore.password(forServerID: $0, profileScope: localProfileId) }
        )
        // Plugin settings: only when the profile opted in (API keys and passwords included).
        features[PluginSettingsSync.featureKey] = PluginSettingsSync.export(
            store: profileDefaults,
            existing: features[PluginSettingsSync.featureKey] as? [String: Any],
            state: PluginStore.loadState(scope: localProfileId),
            settings: { PluginSettingsVault.settings(scraperID: $0, profileScope: localProfileId) }
        )
        // AIOStreams in Nuvio: only when this Apple TV chose it (password included).
        features[AIOSettingsSync.featureKey] = AIOSettingsSync.export(
            existing: features[AIOSettingsSync.featureKey] as? [String: Any],
            backup: AIOStreamsHost.loadBackup()
        )

        settingsJSON["features"] = features
        if settingsJSON["version"] == nil { settingsJSON["version"] = 1 }

        let sentAndroidDismissals = ContinueWatchingSyncMapper.androidDismissalKeys(
            from: features[ContinueWatchingSyncMapper.androidTraktFeatureKey]
        )

        let tvFeaturesMatch: Bool
        if let freshRemoteTVFeatures = freshTVSettingsJSON?["features"] as? [String: Any],
           let localData = try? JSONSerialization.data(withJSONObject: features, options: [.sortedKeys]),
           let remoteData = try? JSONSerialization.data(withJSONObject: freshRemoteTVFeatures, options: [.sortedKeys]) {
            tvFeaturesMatch = (localData == remoteData)
        } else {
            tvFeaturesMatch = false
        }

        if case nil = tvError {
            do {
                if !tvFeaturesMatch {
                    try await rpcVoid(
                        "sync_push_profile_settings_blob",
                        session: session,
                        params: [
                            "p_profile_id": remoteProfileId,
                            "p_platform": Self.settingsPlatform,
                            "p_settings_json": settingsJSON
                        ]
                    )
                }
                lastPulledProfileSettingsJSON = settingsJSON
                if let sentKeys = sentAndroidDismissals.keys {
                    ContinueWatchingDismissStore.acknowledgePushedKeys(
                        sentKeys,
                        profileId: localProfileId
                    )
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                tvError = error
            }
        }

        // Keep the Android/mobile-compatible feature in its own blob as well.
        // Other mobile settings remain untouched by merging the latest remote
        // document before replacing stream_badge_settings, poster_card_style_settings_payload,
        // player_settings, continue_watching_settings_payload, mdblist_settings, and theme_settings.
        if case nil = mobileError {
            do {
                var mobileSettingsJSON = freshMobileSettingsJSON ?? [:]
                var mobileFeatures = mobileSettingsJSON["features"] as? [String: Any] ?? [:]
                mobileFeatures[Self.streamBadgeSettingsFeature] = exportStreamBadgeSettings(localProfileId: localProfileId)
                mobileFeatures[Self.posterCardStyleSettingsFeature] = posterStylePayload
                mobileFeatures[Self.playerSettingsFeature] = playerPayload
                mobileFeatures[Self.continueWatchingSettingsFeature] = cwPayload
                mobileFeatures[Self.debridSettingsFeature] = debridPayload
                mobileFeatures[Self.tmdbSettingsFeature] = tmdbPayload
                mobileFeatures[Self.mdbListSettingsFeature] = mdbListPayload
                mobileFeatures[Self.themeSettingsFeature] = themePayload
                mobileSettingsJSON["features"] = mobileFeatures
                if mobileSettingsJSON["version"] == nil { mobileSettingsJSON["version"] = 1 }

                let mobileFeaturesMatch: Bool
                if let freshRemoteMobileFeatures = freshMobileSettingsJSON?["features"] as? [String: Any],
                   let localData = try? JSONSerialization.data(withJSONObject: mobileFeatures, options: [.sortedKeys]),
                   let remoteData = try? JSONSerialization.data(withJSONObject: freshRemoteMobileFeatures, options: [.sortedKeys]) {
                    mobileFeaturesMatch = (localData == remoteData)
                } else {
                    mobileFeaturesMatch = false
                }

                if !mobileFeaturesMatch {
                    try await rpcVoid(
                        "sync_push_profile_settings_blob",
                        session: session,
                        params: [
                            "p_profile_id": remoteProfileId,
                            "p_platform": Self.mobileSettingsPlatform,
                            "p_settings_json": mobileSettingsJSON
                        ]
                    )
                }
                lastPulledMobileProfileSettingsJSON = mobileSettingsJSON
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                mobileError = error
            }
        }

        if let tvError {
            throw tvError
        }
        if let mobileError {
            if Self.isUnsupportedMobileSettingsBackend(mobileError) {
                print("Nuvio mobile settings sync skipped: \(mobileError.localizedDescription)")
                return
            }
            throw mobileError
        }
    }

    private static func isUnsupportedMobileSettingsBackend(_ error: Error) -> Bool {
        guard let authError = error as? AuthError,
              authError.statusCode == 404 else { return false }
        return authError.message.localizedCaseInsensitiveContains("sync_pull_profile_settings_blob")
            || authError.message.localizedCaseInsensitiveContains("sync_push_profile_settings_blob")
    }

    func pullLibrary(session: AuthSession, remoteProfileId: Int) async throws -> [LibraryStoreItem] {
        var allItems: [RemoteLibraryItem] = []
        var offset = 0
        while true {
            let data = try await rpcData(
                "sync_pull_library",
                session: session,
                params: [
                    "p_profile_id": remoteProfileId,
                    "p_limit": Self.pullPageSize,
                    "p_offset": offset
                ]
            )
            let page = try Self.makeDecoder().decode([RemoteLibraryItem].self, from: data)
            allItems += page
            if page.count < Self.pullPageSize { break }
            offset += Self.pullPageSize
        }
        return allItems.map { remote in
            LibraryStoreItem(
                meta: remote.meta,
                addedAt: Self.date(fromMilliseconds: remote.addedAt),
                status: LibraryListStatus.fromWireValue(remote.status),
                statusUpdatedAt: remote.statusUpdatedAt.map(Self.date(fromMilliseconds:))
            )
        }
    }

    func pushLibrary(
        session: AuthSession,
        remoteProfileId: Int,
        localProfileId: String
    ) async throws {
        let snapshot = LibraryStore.capturePushSnapshot(profileId: localProfileId)
        let payload = snapshot.items.map { item -> [String: Any] in
            var row: [String: Any] = [
                "content_id": item.meta.id,
                "content_type": item.meta.type,
                "name": item.meta.name,
                "poster": Self.jsonValue(item.meta.posterUrl),
                "poster_shape": "POSTER",
                "background": Self.jsonValue(item.meta.backgroundUrl),
                "description": Self.jsonValue(item.meta.description),
                "release_info": Self.jsonValue(item.meta.releaseInfo ?? item.meta.year.map(String.init)),
                "genres": item.meta.genres ?? [],
                "addon_base_url": NSNull(),
                "added_at": Self.milliseconds(from: item.addedAt)
            ]
            if let rating = item.meta.rating {
                row["imdb_rating"] = rating
            }
            if let status = item.status {
                row["status"] = status.rawValue
                row["status_updated_at"] = Self.milliseconds(from: item.statusUpdatedAt ?? item.addedAt)
            }
            return row
        }
        try await rpcVoid(
            "sync_push_library",
            session: session,
            params: [
                "p_items": payload,
                "p_profile_id": remoteProfileId
            ]
        )
        _ = LibraryStore.acknowledgePush(snapshot)
    }

    func pullWatched(session: AuthSession, remoteProfileId: Int) async throws -> [WatchedStoreItem] {
        var allItems: [RemoteWatchedItem] = []
        var page = 1
        while true {
            let remotePage: LossyRows<RemoteWatchedItem> = try await rpcRows(
                "sync_pull_watched_items",
                session: session,
                params: [
                    "p_profile_id": remoteProfileId,
                    "p_page": page,
                    "p_page_size": Self.pullPageSize
                ]
            )
            allItems += remotePage.elements
            if remotePage.rawCount < Self.pullPageSize { break }
            page += 1
        }
        return allItems.map { remote in
            WatchedStoreItem(
                meta: remote.meta,
                watchedAt: Self.date(fromMilliseconds: remote.watchedAt),
                season: remote.season,
                episode: remote.episode
            )
        }
    }

    func pushWatched(session: AuthSession, remoteProfileId: Int, profileId: String? = nil) async throws {
        // Only rows Nuvio Sync itself owns. The caller already checks that Nuvio
        // is the selected source, but the local store still holds marks imported
        // from Trakt or Simkl in an earlier session, and those are not this
        // account's to upload.
        let accountID = "\(session.userId):\(remoteProfileId)"
        let originClientID = SyncClientIdentity.current()
        let encodedWatchedBody: Data? = try await Task.detached(priority: .utility) {
            let payload = WatchedStore.items(profileId: profileId)
                .filter {
                    $0.isLibraryVisible(
                        under: .nuvioSync,
                        accountID: accountID
                    )
                        && !$0.legacyUnattributed
                        // A series title marker is only a local aggregate used by
                        // tvOS to render the watched state. Upload its concrete
                        // episode rows instead, so specials and unaired episodes
                        // are never implied by a whole-show row.
                        && !($0.meta.isSeries && $0.season == nil && $0.episode == nil)
                }
                .map { item -> [String: Any] in
                    [
                        "content_id": item.meta.id,
                        "content_type": item.meta.type,
                        "title": item.meta.name,
                        "season": item.season.map { $0 as Any } ?? NSNull(),
                        "episode": item.episode.map { $0 as Any } ?? NSNull(),
                        "watched_at": Self.milliseconds(from: item.watchedAt)
                    ]
                }
            guard !payload.isEmpty else { return nil }
            let params: [String: Any] = [
                "p_items": payload,
                "p_profile_id": remoteProfileId,
                "p_origin_client_id": originClientID
            ]
            return try JSONSerialization.data(withJSONObject: params)
        }.value
        if let encodedWatchedBody {
            _ = try await rpcData(
                "sync_push_watched_items",
                session: session,
                encodedBody: encodedWatchedBody
            )
        }

        // Marks the user removed locally must also leave the server, or the
        // next pull restores the checkmark. Deletes are retried on every push;
        // the tombstone is only cleared once a pull confirms the row is gone
        // (mergeRemote), so a delete that silently no-ops can't resurrect it.
        let tombstones = WatchedStore.tombstones(profileId: profileId)
        guard !tombstones.isEmpty else { return }
        let keys = tombstones.map { tombstone -> [String: Any] in
            // Omit rather than null, matching Android's delete payload. The push
            // above deliberately keeps explicit nulls because that endpoint wants
            // them — the two RPCs differ, so they are matched individually rather
            // than by one blanket rule.
            var key: [String: Any] = ["content_id": tombstone.metaId]
            if let season = tombstone.season { key["season"] = season }
            if let episode = tombstone.episode { key["episode"] = episode }
            return key
        }
        try await rpcVoid(
            "sync_delete_watched_items",
            session: session,
            params: [
                "p_keys": keys,
                "p_profile_id": remoteProfileId
            ]
        )
    }

    func pushWatchedLibraryMutation(
        _ mutation: WatchedLibraryMutationUpload,
        session: AuthSession,
        remoteProfileId: Int
    ) async throws {
        let episodes = mutation.episodes.isEmpty
            ? mutation.episode.map { [$0] } ?? []
            : mutation.episodes
        if mutation.isWatched {
            let targets: [Int?] = episodes.isEmpty ? [mutation.episode] : episodes.map(Optional.some)
            let payload = targets.map { episode -> [String: Any] in
                [
                    "content_id": mutation.meta.id,
                    "content_type": mutation.meta.type,
                    "title": mutation.meta.name,
                    "season": mutation.season.map { $0 as Any } ?? NSNull(),
                    "episode": episode.map { $0 as Any } ?? NSNull(),
                    "watched_at": Self.milliseconds(from: mutation.changedAt)
                ]
            }
            try await rpcVoid(
                "sync_push_watched_items",
                session: session,
                params: [
                    "p_items": payload,
                    "p_profile_id": remoteProfileId
                ]
            )
            return
        }

        let keys: [[String: Any]]
        if episodes.isEmpty {
            var key: [String: Any] = ["content_id": mutation.meta.id]
            if let season = mutation.season { key["season"] = season }
            if let episode = mutation.episode { key["episode"] = episode }
            keys = [key]
        } else {
            keys = episodes.map { episode in
                var key: [String: Any] = ["content_id": mutation.meta.id]
                if let season = mutation.season { key["season"] = season }
                key["episode"] = episode
                return key
            }
        }
        try await rpcVoid(
            "sync_delete_watched_items",
            session: session,
            params: [
                "p_keys": keys,
                "p_profile_id": remoteProfileId
            ]
        )
    }

    /// Pulls the account's watch progress as raw rows.
    ///
    /// This performs no metadata lookups and applies no display rules, so a
    /// synced row can no longer be lost because an add-on was slow, an id was
    /// outside Cinemeta's space, or the writer never recorded a duration.
    /// Rendering — including the finished-episode rollover to "Next Up" — is
    /// `ContinueWatchingBuilder`'s job, and a failure there is retried instead
    /// of discarding history.
    func pullWatchProgress(session: AuthSession, remoteProfileId: Int) async throws -> [WatchProgressRecord] {
        let data = try await rpcData(
            "sync_pull_watch_progress",
            session: session,
            params: [
                "p_profile_id": remoteProfileId
            ]
        )
        let remote = try Self.makeDecoder().decode([RemoteWatchProgress].self, from: data)

        return remote.map { entry in
            let type = Self.normalizedContentType(entry.contentType)
            return WatchProgressRecord(
                progressKey: entry.progressKey,
                contentId: entry.contentId,
                contentType: type,
                videoId: entry.videoId,
                season: entry.season,
                episode: entry.episode,
                position: Double(entry.position) / 1000.0,
                duration: Double(entry.duration) / 1000.0,
                lastWatchedAt: Self.date(fromMilliseconds: entry.lastWatched)
            )
        }
    }

    /// Pushes the raw ledger.
    ///
    /// Earlier builds pushed the *rendered* Continue Watching list and then
    /// deleted every progress key that list did not mention. Because that list
    /// was a lossy, twenty-item, one-row-per-show derivative of the account, the
    /// delete could retire rows this device had merely failed to render —
    /// including an episode the phone had legitimately just started. Deletions
    /// now happen only where the user actually removed something, via
    /// `deleteWatchProgress`.
    @discardableResult
    func pushWatchProgress(session: AuthSession, remoteProfileId: Int, profileId: String? = nil) async throws -> Int {
        // Resolve the default scope before awaiting the upload. An empty ID
        // explicitly selects the unscoped ledger even if a profile loads later.
        let targetProfileId = profileId ?? WatchProgressLedger.activeProfileId ?? ""
        // Episode entries must use the phone's row conventions — video_id
        // "id:s:e" and progress_key "id_s{s}e{e}" — or each platform upserts
        // its own parallel row for the same episode and they fight over
        // recency/progress on the other clients.
        // Only rows this device changed. Everything else came from the server,
        // which already has it — echoing the whole ledger back would put a
        // few hundred kilobytes on the wire every sync for no benefit.
        let records = WatchProgressLedger.records(profileId: targetProfileId).filter(\.isPendingPush)
        let payload = records.map { record -> [String: Any] in
            var entry: [String: Any] = [
                "content_id": record.contentId,
                "content_type": record.contentType,
                "video_id": record.videoId,
                "position": Int64(record.position * 1000),
                "duration": Int64(record.duration * 1000),
                "last_watched": Self.milliseconds(from: record.lastWatchedAt),
                "progress_key": record.progressKey
            ]
            // Omit season/episode for movies rather than sending explicit nulls,
            // matching the Android client. To Postgres the two differ — an
            // explicit null still satisfies a key-presence test — and sending
            // them made the backend drop every movie row while accepting the
            // episodes alongside them.
            if let season = record.season { entry["season"] = season }
            if let episode = record.episode { entry["episode"] = episode }
            return entry
        }
        guard !payload.isEmpty else { return 0 }
        print("[NuvioSync] pushWatchProgress: pushing \(payload.count) progress records to server for remoteProfileId \(remoteProfileId): \(records.map { "\($0.progressKey) (pos=\($0.position)/\($0.duration))" })")
        try await rpcVoid(
            "sync_push_watch_progress",
            session: session,
            params: [
                "p_entries": payload,
                "p_profile_id": remoteProfileId
            ]
        )
        print("[NuvioSync] pushWatchProgress: successfully pushed \(payload.count) records")
        WatchProgressLedger.markPushed(records: records, profileId: targetProfileId)
        return payload.count
    }

    /// Retires specific rows the user removed on this device.
    func deleteWatchProgress(
        session: AuthSession,
        remoteProfileId: Int,
        keys: [String]
    ) async throws {
        guard !keys.isEmpty else { return }
        try await rpcVoid(
            "sync_delete_watch_progress",
            session: session,
            params: [
                "p_keys": keys,
                "p_profile_id": remoteProfileId
            ]
        )
    }

    private func rpcRows<T: Decodable>(
        _ name: String,
        session authSession: AuthSession,
        params: [String: Any],
        timeout: TimeInterval? = nil
    ) async throws -> LossyRows<T> {
        let data = try await rpcData(name, session: authSession, params: params, timeout: timeout)
        return try Self.makeDecoder().decode(LossyRows<T>.self, from: data)
    }

    private func rpcVoid(
        _ name: String,
        session authSession: AuthSession,
        params: [String: Any],
        timeout: TimeInterval? = nil
    ) async throws {
        var resolvedParams = params
        if name.hasPrefix("sync_push_") || name.hasPrefix("sync_delete_") {
            resolvedParams["p_origin_client_id"] = SyncClientIdentity.current()
        }
        _ = try await rpcData(name, session: authSession, params: resolvedParams, timeout: timeout)
    }

    private func rpcJSONObject(
        _ name: String,
        session authSession: AuthSession,
        params: [String: Any]
    ) async throws -> Any {
        let data = try await rpcData(name, session: authSession, params: params)
        return try JSONSerialization.jsonObject(with: data)
    }

    private func executeWithConnectionRetry(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch let error as URLError where error.code == .networkConnectionLost {
            return try await session.data(for: request)
        }
    }

    private func rest<T: Decodable>(
        _ path: String,
        session authSession: AuthSession
    ) async throws -> T {
        guard AuthConfig.isConfigured else {
            throw AuthError(message: "Account backend is not configured.")
        }
        guard let url = URL(string: "\(AuthConfig.normalizedAPIBaseURL)/rest/v1/\(path)") else {
            throw AuthError(message: "Invalid backend URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(AuthConfig.apiKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(authSession.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await executeWithConnectionRetry(request)
        guard let http = response as? HTTPURLResponse else {
            throw AuthError(message: "No response from server")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AuthError(
                message: Self.serverErrorMessage(data: data, status: http.statusCode),
                statusCode: http.statusCode
            )
        }
        return try Self.makeDecoder().decode(T.self, from: data)
    }

    private func rpcData(
        _ name: String,
        session authSession: AuthSession,
        params: [String: Any],
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: params)
        return try await rpcData(name, session: authSession, encodedBody: body, timeout: timeout)
    }

    private func rpcData(
        _ name: String,
        session authSession: AuthSession,
        encodedBody: Data,
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        guard AuthConfig.isConfigured else {
            throw AuthError(message: "Account backend is not configured.")
        }
        guard let url = URL(string: "\(AuthConfig.normalizedAPIBaseURL)/rest/v1/rpc/\(name)") else {
            throw AuthError(message: "Invalid backend URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(AuthConfig.apiKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(authSession.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = encodedBody
        if let timeout { request.timeoutInterval = timeout }

        let (data, response) = try await executeWithConnectionRetry(request)
        guard let http = response as? HTTPURLResponse else {
            throw AuthError(message: "No response from server")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AuthError(
                message: Self.serverErrorMessage(data: data, status: http.statusCode),
                statusCode: http.statusCode
            )
        }
        if data.isEmpty { return Data("null".utf8) }
        return data
    }

    private func exportStreamBadgeSettings(localProfileId: String) -> [String: Any] {
        let defaults = ProfileSettings.store(for: localProfileId)
        let mappings: [(String, String)] = [
            (SettingsKey.showFileSizeBadges, "show_file_size_badges"),
            (SettingsKey.showAddonLogo, "show_addon_logo"),
            (SettingsKey.streamBadgePlacement, "stream_badge_placement")
        ]
        var feature: [String: Any] = [:]
        for (localKey, remoteKey) in mappings {
            guard let value = defaults.object(forKey: localKey),
                  let encoded = Self.encodeSettingValue(value) else { continue }
            feature[remoteKey] = encoded
        }
        if let rulesJSON = StreamBadgeSettingsStore.rawRulesJSON(for: localProfileId),
           let encoded = Self.encodeSettingValue(rulesJSON) {
            feature["stream_badge_rules"] = encoded
        }
        return feature
    }

    private func importStreamBadgeSettings(_ remote: [String: Any]?, localProfileId: String) {
        guard let remote else { return }
        let defaults = ProfileSettings.store(for: localProfileId)
        let mappings: [(String, String)] = [
            ("show_file_size_badges", SettingsKey.showFileSizeBadges),
            ("show_addon_logo", SettingsKey.showAddonLogo),
            ("stream_badge_placement", SettingsKey.streamBadgePlacement)
        ]

        // Android's replaceFromSyncPayload clears the feature before applying
        // the remote values, so omitted optional values do not leave stale
        // settings from the previous profile/account behind: a value the
        // account omits is removed here too.
        defaults.setIfChanged(nil, forKey: SettingsKey.streamBadgeRules)
        for (remoteKey, localKey) in mappings {
            var value: Any?
            if let encoded = remote[remoteKey] as? [String: Any],
               let decoded = Self.decodeSettingValue(encoded) {
                value = decoded
            } else if let string = remote[remoteKey] as? String {
                value = string
            } else if let bool = remote[remoteKey] as? Bool {
                value = bool
            }
            defaults.setIfChanged(value, forKey: localKey)
        }

        // Stream badge rules are large JSON structures that must never be written
        // to UserDefaults, otherwise cfprefsd triggers __CFPREFERENCES_HAS_DETECTED_THIS_APP_TRYING_TO_STORE_TOO_MUCH_DATA__.
        let rawRules: String?
        if let encoded = remote["stream_badge_rules"] as? [String: Any],
           let value = Self.decodeSettingValue(encoded) as? String {
            rawRules = value
        } else if let value = remote["stream_badge_rules"] as? String {
            rawRules = value
        } else {
            rawRules = nil
        }
        StreamBadgeSettingsStore.saveRawRulesJSON(rawRules, for: localProfileId)
    }

    func exportSettings(localProfileId: String) -> [String: Any] {
        let defaults = ProfileSettings.store(for: localProfileId)
        var exported: [String: Any] = [:]
        SettingsKey.all.forEach { key in
            // Sync policy is device-local. Exporting it lets a temporary test
            // or another TV disable account progress pulls everywhere.
            guard key != SettingsKey.accountSyncWatchState else { return }
            guard !SettingsKey.deviceLocal.contains(key) else { return }
            guard !SettingsKey.syncedViaAddonRPC.contains(key) else { return }
            guard key != SettingsKey.streamBadgeRules else { return }
            guard let value = defaults.object(forKey: key),
                  let encoded = Self.encodeSettingValue(value) else {
                return
            }
            // A custom accent stays on this Apple TV. An older build would
            // read it as an unknown theme and send it on as the account's.
            if key == SettingsKey.theme, SettingsAccent.isCustomStorageValue(value) { return }
            exported[key] = encoded
        }
        return exported
    }

    private func importCustomPosterLayoutSettings(_ remote: Any?, localProfileId: String) {
        let defaults = ProfileSettings.store(for: localProfileId)
        let imported = CustomPosterSettingsSyncMapper.importing(
            remote,
            preserving: .init(
                pattern: defaults.object(forKey: SettingsKey.customPosterURLPattern) as? String,
                enabledScreens: defaults.object(forKey: SettingsKey.customPosterEnabledScreens) as? String
            )
        )
        if let pattern = imported.pattern {
            defaults.setIfChanged(pattern, forKey: SettingsKey.customPosterURLPattern)
        }
        if let screens = imported.enabledScreens {
            defaults.setIfChanged(screens, forKey: SettingsKey.customPosterEnabledScreens)
        }
    }

    func importSettings(_ remote: [String: Any], localProfileId: String) {
        let defaults = ProfileSettings.store(for: localProfileId)
        SettingsKey.all.forEach { key in
            guard key != SettingsKey.accountSyncWatchState else { return }
            guard !SettingsKey.deviceLocal.contains(key) else { return }
            guard !SettingsKey.syncedViaAddonRPC.contains(key) else { return }
            guard key != SettingsKey.streamBadgeRules else { return }
            guard let encoded = remote[key] as? [String: Any],
                  let value = Self.decodeSettingValue(encoded) else {
                return
            }
            // The account may still hold a countdown that was copied from the
            // other apps' add-on wait. It is not brought back.
            if key == SettingsKey.autoPlayNextCountdown,
               !ProfileSettings.isNextEpisodeCountdownRowValue(value) {
                return
            }
            // The custom accent is not sent, so the stored theme is an older
            // one. It does not replace the custom accent chosen here.
            if key == SettingsKey.theme,
               SettingsAccent.isCustomStorageValue(defaults.object(forKey: key)) {
                return
            }
            defaults.setIfChanged(value, forKey: key)
        }
        if let encoded = remote[SettingsKey.trailerSound] as? [String: Any],
           Self.decodeSettingValue(encoded) != nil {
            ProfileSettings.markTrailerSoundExplicit(in: defaults)
        } else if remote[SettingsKey.trailerSound] == nil,
                  let encoded = remote[SettingsKey.trailerPreviewSound] as? [String: Any],
                  let legacyValue = Self.decodeSettingValue(encoded) as? Bool {
            // Older account payloads know only Card Trailer Sound. Import it
            // once, including over the local migration fallback if present.
            ProfileSettings.importLegacyTrailerSoundIfNeeded(legacyValue, in: defaults)
        }
        // The stores live on the main thread; the pull runs off it.
        Task { @MainActor in
            SMBServerStore.shared.reloadIfChanged()
            JellyfinServerStore.shared.reloadIfChanged()
            PlexServerStore.shared.reloadIfChanged()
            PlexCollectionStore.shared.reloadIfChanged()
        }
    }

    // MARK: - Android-compatible debrid_settings feature

    /// Preference names written by Android TV `DebridSettingsDataStore` (and
    /// compose mobile variants with a `debrid_` prefix).
    private enum AndroidDebridKey {
        static let torbox = "torbox_api_key"
        static let premiumize = "premiumize_api_key"
        static let realDebrid = "real_debrid_api_key"
        static let preferred = "preferred_resolver_provider_id"
        static let enabled = "debrid_enabled"
        static let cloudLibrary = "cloud_library_enabled"

        // Compose / iOS KMP export keys (platform "mobile", but may appear).
        static let torboxPrefixed = "debrid_torbox_api_key"
        static let premiumizePrefixed = "debrid_premiumize_api_key"
        static let realDebridPrefixed = "debrid_real_debrid_api_key"
        static let preferredPrefixed = "debrid_preferred_resolver_provider_id"
    }

    private enum AndroidTmdbKey {
        static let enabled = "tmdb_enabled"
        static let apiKey = "tmdb_api_key"
        static let language = "tmdb_language"
        static let useTrailers = "tmdb_use_trailers"
        static let useArtwork = "tmdb_use_artwork"
        static let useBasicInfo = "tmdb_use_basic_info"
        static let useDetails = "tmdb_use_details"
        static let useCredits = "tmdb_use_credits"
        static let useProductions = "tmdb_use_productions"
        static let useNetworks = "tmdb_use_networks"
        static let useEpisodes = "tmdb_use_episodes"
        static let useSeasonPosters = "tmdb_use_season_posters"
        static let useMoreLikeThis = "tmdb_use_more_like_this"
        static let useCollections = "tmdb_use_collections"
        static let applyToHome = "tmdb_apply_to_home"
    }

    private func exportTmdbSettings(
        localProfileId: String,
        existing: [String: Any]?
    ) -> [String: Any] {
        let defaults = ProfileSettings.store(for: localProfileId)
        var feature = existing ?? [:]
        feature.removeValue(forKey: AndroidTmdbKey.apiKey)

        let mappings: [(String, String)] = [
            (SettingsKey.tmdbEnabled, AndroidTmdbKey.enabled),
            (SettingsKey.tmdbLanguage, AndroidTmdbKey.language),
            (SettingsKey.tmdbUseTrailers, AndroidTmdbKey.useTrailers),
            (SettingsKey.tmdbUseArtwork, AndroidTmdbKey.useArtwork),
            (SettingsKey.tmdbUseBasicInfo, AndroidTmdbKey.useBasicInfo),
            (SettingsKey.tmdbUseDetails, AndroidTmdbKey.useDetails),
            (SettingsKey.tmdbUseCredits, AndroidTmdbKey.useCredits),
            (SettingsKey.tmdbUseProductions, AndroidTmdbKey.useProductions),
            (SettingsKey.tmdbUseNetworks, AndroidTmdbKey.useNetworks),
            (SettingsKey.tmdbUseEpisodes, AndroidTmdbKey.useEpisodes),
            (SettingsKey.tmdbUseSeasonPosters, AndroidTmdbKey.useSeasonPosters),
            (SettingsKey.tmdbUseMoreLikeThis, AndroidTmdbKey.useMoreLikeThis),
            (SettingsKey.tmdbUseCollections, AndroidTmdbKey.useCollections),
            (SettingsKey.tmdbApplyToHome, AndroidTmdbKey.applyToHome),
        ]

        for (localKey, androidKey) in mappings {
            guard let value = defaults.object(forKey: localKey),
                  let encoded = Self.encodeSettingValue(value) else {
                continue
            }
            feature[androidKey] = encoded
        }
        return feature
    }

    private func importTmdbSettings(_ remote: [String: Any]?, localProfileId: String) {
        guard let remote, !remote.isEmpty else { return }
        let defaults = ProfileSettings.store(for: localProfileId)
        if let encoded = remote[AndroidTmdbKey.apiKey] as? [String: Any],
           let value = Self.decodeSettingValue(encoded) as? String {
            _ = ProviderCredentialStore.adoptLegacyValueIfMissing(
                value,
                forKey: SettingsKey.tmdbApiKey,
                in: defaults,
                profileScope: localProfileId
            )
        } else if let value = remote[AndroidTmdbKey.apiKey] as? String {
            _ = ProviderCredentialStore.adoptLegacyValueIfMissing(
                value,
                forKey: SettingsKey.tmdbApiKey,
                in: defaults,
                profileScope: localProfileId
            )
        }

        let mappings: [(String, String)] = [
            (AndroidTmdbKey.enabled, SettingsKey.tmdbEnabled),
            (AndroidTmdbKey.language, SettingsKey.tmdbLanguage),
            (AndroidTmdbKey.useTrailers, SettingsKey.tmdbUseTrailers),
            (AndroidTmdbKey.useArtwork, SettingsKey.tmdbUseArtwork),
            (AndroidTmdbKey.useBasicInfo, SettingsKey.tmdbUseBasicInfo),
            (AndroidTmdbKey.useDetails, SettingsKey.tmdbUseDetails),
            (AndroidTmdbKey.useCredits, SettingsKey.tmdbUseCredits),
            (AndroidTmdbKey.useProductions, SettingsKey.tmdbUseProductions),
            (AndroidTmdbKey.useNetworks, SettingsKey.tmdbUseNetworks),
            (AndroidTmdbKey.useEpisodes, SettingsKey.tmdbUseEpisodes),
            (AndroidTmdbKey.useSeasonPosters, SettingsKey.tmdbUseSeasonPosters),
            (AndroidTmdbKey.useMoreLikeThis, SettingsKey.tmdbUseMoreLikeThis),
            (AndroidTmdbKey.useCollections, SettingsKey.tmdbUseCollections),
            (AndroidTmdbKey.applyToHome, SettingsKey.tmdbApplyToHome),
        ]

        for (androidKey, localKey) in mappings {
            if let encoded = remote[androidKey] as? [String: Any],
               let value = Self.decodeSettingValue(encoded) {
                defaults.setIfChanged(value, forKey: localKey)
            } else if let value = remote[androidKey] as? String {
                // Tolerate raw strings from older Android TV builds.
                defaults.setIfChanged(value, forKey: localKey)
            } else if let value = remote[androidKey] as? Bool {
                defaults.setIfChanged(value, forKey: localKey)
            }
        }
    }

    private func exportDebridSettings(
        localProfileId: String,
        existing: [String: Any]?
    ) -> [String: Any] {
        let defaults = ProfileSettings.store(for: localProfileId)
        var feature = existing ?? [:]

        [
            AndroidDebridKey.torbox,
            AndroidDebridKey.premiumize,
            AndroidDebridKey.realDebrid,
            AndroidDebridKey.torboxPrefixed,
            AndroidDebridKey.premiumizePrefixed,
            AndroidDebridKey.realDebridPrefixed,
            "torbox_access_token",
            "premiumize_access_token",
            "real_debrid_access_token",
            "debrid_api_key"
        ].forEach { feature.removeValue(forKey: $0) }

        func putString(_ key: String, _ value: String) {
            feature[key] = Self.encodeSettingValue(value)
        }
        func putBool(_ key: String, _ value: Bool) {
            feature[key] = Self.encodeSettingValue(value)
        }

        let torbox = (ProviderCredentialStore.string(forKey: SettingsKey.torboxAccessToken, in: defaults, profileScope: localProfileId) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let premiumize = (ProviderCredentialStore.string(forKey: SettingsKey.premiumizeAccessToken, in: defaults, profileScope: localProfileId) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let realDebrid = (ProviderCredentialStore.string(forKey: SettingsKey.realDebridAccessToken, in: defaults, profileScope: localProfileId) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        putString(AndroidDebridKey.torbox, torbox)
        putString(AndroidDebridKey.premiumize, premiumize)
        putString(AndroidDebridKey.realDebrid, realDebrid)

        let selected = DebridProviderKind(settingsValue: defaults.string(forKey: SettingsKey.debridProvider))
        let preferredId = selected.androidProviderId
            ?? (torbox.isEmpty ? nil : "torbox")
            ?? (premiumize.isEmpty ? nil : "premiumize")
            ?? (realDebrid.isEmpty ? nil : "realdebrid")
            ?? ""
        putString(AndroidDebridKey.preferred, preferredId)

        let anyKey = !torbox.isEmpty || !premiumize.isEmpty || !realDebrid.isEmpty
        let debridEnabled = (defaults.object(forKey: SettingsKey.debridEnabled) as? Bool) ?? anyKey
        let cloudLibraryEnabled = (defaults.object(forKey: SettingsKey.cloudLibraryEnabled) as? Bool) ?? anyKey
        putBool(AndroidDebridKey.enabled, debridEnabled)
        putBool(AndroidDebridKey.cloudLibrary, cloudLibraryEnabled)

        return feature
    }

    private func importDebridSettings(_ remote: [String: Any]?, localProfileId: String) {
        guard let remote, !remote.isEmpty else { return }
        let defaults = ProfileSettings.store(for: localProfileId)

        func stringValue(_ keys: [String]) -> String? {
            for key in keys {
                if let encoded = remote[key] as? [String: Any],
                   let value = Self.decodeSettingValue(encoded) as? String {
                    return value
                }
                // Tolerate raw strings if an older client wrote them.
                if let value = remote[key] as? String {
                    return value
                }
            }
            return nil
        }

        func boolValue(_ keys: [String]) -> Bool? {
            for key in keys {
                if let encoded = remote[key] as? [String: Any],
                   let value = Self.decodeSettingValue(encoded) as? Bool {
                    return value
                }
                if let value = remote[key] as? Bool {
                    return value
                }
                if let string = remote[key] as? String {
                    if string.lowercased() == "true" { return true }
                    if string.lowercased() == "false" { return false }
                }
            }
            return nil
        }

        if let enabled = boolValue([AndroidDebridKey.enabled, "debrid_enabled"]) {
            defaults.setIfChanged(enabled, forKey: SettingsKey.debridEnabled)
        }
        if let cloudEnabled = boolValue([AndroidDebridKey.cloudLibrary, "debrid_cloud_library_enabled", "cloud_library_enabled"]) {
            defaults.setIfChanged(cloudEnabled, forKey: SettingsKey.cloudLibraryEnabled)
        }

        if let torbox = stringValue([AndroidDebridKey.torbox, AndroidDebridKey.torboxPrefixed, "torbox_access_token"]) {
            _ = ProviderCredentialStore.adoptLegacyValueIfMissing(
                torbox,
                forKey: SettingsKey.torboxAccessToken,
                in: defaults,
                profileScope: localProfileId
            )
        }
        if let premiumize = stringValue([AndroidDebridKey.premiumize, AndroidDebridKey.premiumizePrefixed, "premiumize_access_token"]) {
            _ = ProviderCredentialStore.adoptLegacyValueIfMissing(
                premiumize,
                forKey: SettingsKey.premiumizeAccessToken,
                in: defaults,
                profileScope: localProfileId
            )
        }
        if let realDebrid = stringValue([AndroidDebridKey.realDebrid, AndroidDebridKey.realDebridPrefixed, "real_debrid_access_token"]) {
            _ = ProviderCredentialStore.adoptLegacyValueIfMissing(
                realDebrid,
                forKey: SettingsKey.realDebridAccessToken,
                in: defaults,
                profileScope: localProfileId
            )
        }

        let preferredRaw = stringValue([AndroidDebridKey.preferred, AndroidDebridKey.preferredPrefixed])
        var selected = DebridProviderKind(androidProviderId: preferredRaw)

        // If preferred is missing/empty, pick the first configured provider.
        if selected == .none {
            let torbox = (ProviderCredentialStore.string(forKey: SettingsKey.torboxAccessToken, in: defaults, profileScope: localProfileId) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let premiumize = (ProviderCredentialStore.string(forKey: SettingsKey.premiumizeAccessToken, in: defaults, profileScope: localProfileId) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let realDebrid = (ProviderCredentialStore.string(forKey: SettingsKey.realDebridAccessToken, in: defaults, profileScope: localProfileId) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !torbox.isEmpty {
                selected = .torbox
            } else if !premiumize.isEmpty {
                selected = .premiumize
            } else if !realDebrid.isEmpty {
                selected = .realDebrid
            }
        }

        if selected != .none {
            defaults.setIfChanged(selected.rawValue, forKey: SettingsKey.debridProvider)
            let token = DebridCredentials.token(for: selected, store: defaults)
            _ = ProviderCredentialStore.set(token, forKey: SettingsKey.debridApiKey, in: defaults, profileScope: localProfileId)
        }
    }

    private func exportPosterCardStyleSettings(
        localProfileId: String,
        existingPayload: String?
    ) -> String {
        let defaults = ProfileSettings.store(for: localProfileId)
        let radiusRaw = defaults.string(forKey: SettingsKey.cardCornerRadius)
        let sizeRaw = defaults.string(forKey: SettingsKey.cardSize)
        return PosterCardStyleSyncMapper.exportPayload(
            cardCornerRadius: radiusRaw,
            cardSize: sizeRaw,
            existingPayload: existingPayload
        )
    }

    private func importPosterCardStyleSettings(_ remote: Any?, localProfileId: String) {
        guard let remote else { return }
        let defaults = ProfileSettings.store(for: localProfileId)
        let (radiusOpt, sizeOpt) = PosterCardStyleSyncMapper.importPayload(remote)
        var changed = false
        if let radiusOpt {
            if defaults.string(forKey: SettingsKey.cardCornerRadius) != radiusOpt.rawValue {
                defaults.set(radiusOpt.rawValue, forKey: SettingsKey.cardCornerRadius)
                if localProfileId == ProfileSettings.activeProfileID {
                    UserDefaults.standard.set(radiusOpt.rawValue, forKey: SettingsKey.cardCornerRadius)
                }
                changed = true
            }
        }
        if let sizeOpt {
            if defaults.string(forKey: SettingsKey.cardSize) != sizeOpt.rawValue {
                defaults.set(sizeOpt.rawValue, forKey: SettingsKey.cardSize)
                if localProfileId == ProfileSettings.activeProfileID {
                    UserDefaults.standard.set(sizeOpt.rawValue, forKey: SettingsKey.cardSize)
                }
                changed = true
            }
        }
        if changed {
            ProfileSettings.notifySettingsChanged()
        }
    }

    private func exportPlayerSettings(
        localProfileId: String,
        existing: [String: Any]?
    ) -> [String: Any] {
        PlayerSettingsSyncMapper.exportPayload(
            localProfileId: localProfileId,
            existing: existing,
            encodeValue: Self.encodeSettingValue
        )
    }

    private func importPlayerSettings(_ remote: [String: Any]?, localProfileId: String) {
        PlayerSettingsSyncMapper.importPayload(
            remote,
            localProfileId: localProfileId,
            decodeValue: Self.decodeSettingValue
        )
    }

    private func exportContinueWatchingSettings(
        localProfileId: String,
        existingPayload: String?,
        mobilePayload: String? = nil
    ) -> String {
        let defaults = ProfileSettings.store(for: localProfileId)
        let isVisible = defaults.object(forKey: SettingsKey.continueWatchingVisible) as? Bool ?? true
        let upNext = defaults.object(forKey: SettingsKey.upNextFromFurthestEpisode) as? Bool ?? true
        let showUnaired = defaults.object(forKey: SettingsKey.showUnairedNextUp) as? Bool ?? true
        let sort = defaults.string(forKey: SettingsKey.continueWatchingSort)
        // Nil keeps the account's value until the row is first used here.
        let useEpisodeThumbnails = defaults.object(forKey: SettingsKey.continueWatchingEpisodeThumbnails) as? Bool
        return ContinueWatchingSyncMapper.exportPayload(
            localProfileId: localProfileId,
            isVisible: isVisible,
            upNextFromFurthestEpisode: upNext,
            showUnairedNextUp: showUnaired,
            continueWatchingSort: sort,
            useEpisodeThumbnails: useEpisodeThumbnails,
            existingPayload: existingPayload,
            mobilePayload: mobilePayload
        )
    }

    private func importContinueWatchingSettings(
        _ remote: Any?,
        androidTraktFeature: Any?,
        localProfileId: String
    ) {
        let defaults = ProfileSettings.store(for: localProfileId)
        let (isVisible, upNext, showUnaired, sortMode, _) = ContinueWatchingSyncMapper.importPayload(remote)
        if let isVisible {
            defaults.setIfChanged(isVisible, forKey: SettingsKey.continueWatchingVisible)
        }
        if let upNext {
            defaults.setIfChanged(upNext, forKey: SettingsKey.upNextFromFurthestEpisode)
        }
        if let showUnaired {
            defaults.setIfChanged(showUnaired, forKey: SettingsKey.showUnairedNextUp)
        }
        // Only once the row has been used on this Apple TV. Until then the
        // cards keep the episode still they always showed, whatever another
        // device stored.
        if defaults.object(forKey: SettingsKey.continueWatchingEpisodeThumbnails) != nil,
           let useEpisodeThumbnails = ContinueWatchingSyncMapper.useEpisodeThumbnails(from: remote) {
            defaults.setIfChanged(useEpisodeThumbnails, forKey: SettingsKey.continueWatchingEpisodeThumbnails)
        }
        if let sortMode {
            let currentLocal = defaults.string(forKey: SettingsKey.continueWatchingSort)
            if currentLocal != "Separate Upcoming Row" || sortMode == "Streaming Style" {
                defaults.setIfChanged(sortMode, forKey: SettingsKey.continueWatchingSort)
            }
        }
        let dismissalImport = ContinueWatchingSyncMapper.dismissalKeysForImport(
            androidTraktFeature: androidTraktFeature,
            legacyPayload: remote
        )
        if let dismissedKeys = dismissalImport.keys {
            ContinueWatchingDismissStore.reconcileRemoteKeys(dismissedKeys, profileId: localProfileId)
        }
    }

    private func exportMdbListSettings(
        localProfileId: String,
        existing: [String: Any]?
    ) -> [String: Any] {
        let defaults = ProfileSettings.store(for: localProfileId)
        var feature = existing ?? [:]
        feature.removeValue(forKey: "mdblist_api_key")

        for (localKey, remoteKey) in MdbListSyncMapper.localToRemoteKeyMappings {
            guard let value = defaults.object(forKey: localKey),
                  let encoded = Self.encodeSettingValue(value) else {
                continue
            }
            feature[remoteKey] = encoded
        }
        return feature
    }

    private func importMdbListSettings(_ remote: [String: Any]?, localProfileId: String) {
        guard let remote, !remote.isEmpty else { return }
        let defaults = ProfileSettings.store(for: localProfileId)

        if let encoded = remote["mdblist_api_key"] as? [String: Any],
           let value = Self.decodeSettingValue(encoded) as? String {
            _ = ProviderCredentialStore.adoptLegacyValueIfMissing(
                value,
                forKey: SettingsKey.mdbListApiKey,
                in: defaults,
                profileScope: localProfileId
            )
        } else if let value = remote["mdblist_api_key"] as? String {
            _ = ProviderCredentialStore.adoptLegacyValueIfMissing(
                value,
                forKey: SettingsKey.mdbListApiKey,
                in: defaults,
                profileScope: localProfileId
            )
        }

        for (remoteKey, localKey) in MdbListSyncMapper.remoteToLocalKeyMappings {
            guard let rawRemote = remote[remoteKey] else { continue }
            if let encoded = rawRemote as? [String: Any],
               let value = Self.decodeSettingValue(encoded) {
                defaults.setIfChanged(value, forKey: localKey)
            } else if let value = rawRemote as? String {
                defaults.setIfChanged(value, forKey: localKey)
            } else if let value = rawRemote as? Bool {
                defaults.setIfChanged(value, forKey: localKey)
            } else if let value = rawRemote as? Int {
                defaults.setIfChanged(value, forKey: localKey)
            } else if let value = (rawRemote as? NSNumber)?.intValue {
                defaults.setIfChanged(value, forKey: localKey)
            }
        }
    }

    private static func encodeSettingValue(_ value: Any) -> [String: Any]? {
        if let string = value as? String {
            return ["type": "string", "value": string]
        }
        if let data = value as? Data {
            // UserDefaults-backed `@AppStorage<Data>` preferences (currently
            // the selected Home hero catalogs) are still profile settings.
            // JSON cannot carry raw bytes, so use a portable base64 value.
            return ["type": "data", "value": data.base64EncodedString()]
        }
        if let bool = value as? Bool {
            return ["type": "boolean", "value": bool]
        }
        if let int = value as? Int {
            return ["type": "int", "value": int]
        }
        if let double = value as? Double {
            return ["type": "double", "value": double]
        }
        if let float = value as? Float {
            return ["type": "float", "value": float]
        }
        return nil
    }

    private static func decodeSettingValue(_ encoded: [String: Any]) -> Any? {
        guard let type = encoded["type"] as? String else { return nil }
        let value = encoded["value"]
        switch type {
        case "string":
            return value as? String
        case "data":
            guard let base64 = value as? String else { return nil }
            return Data(base64Encoded: base64)
        case "boolean":
            return value as? Bool
        case "int":
            if let int = value as? Int { return int }
            return (value as? NSNumber)?.intValue
        case "long":
            if let int = value as? Int { return int }
            return (value as? NSNumber)?.intValue
        case "float", "double":
            if let double = value as? Double { return double }
            return (value as? NSNumber)?.doubleValue
        default:
            return nil
        }
    }

    private static func milliseconds(from date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970 * 1000)
    }

    private static func date(fromMilliseconds milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000.0)
    }

    private static func jsonValue(_ value: Any?) -> Any {
        value ?? NSNull()
    }

    fileprivate static func normalizedContentType(_ type: String) -> String {
        type.lowercased() == "tv" ? "series" : type
    }

    private static func serverErrorMessage(data: Data, status: Int) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["error_description", "msg", "message", "error", "error_code"] {
                if let message = obj[key] as? String, !message.isEmpty {
                    return message
                }
            }
        }
        return "Sync request failed (\(status))"
    }
}

/// Optional episode-level enrichment. This uses the same TMDB integration the
/// Details screen already exposes, and is deliberately a no-op until the user
/// has enabled it and supplied their own key.
enum EpisodeMetadataEnrichment {
    struct Episode {
        let title: String?
        let overview: String?
        let thumbnail: String?
        let released: String?
    }

    static func fetch(meta: NuvioMeta, season: Int?, episode: Int?) async -> Episode? {
        guard meta.isSeries,
              let season,
              let episode,
              TmdbDetailsService.useEpisodes,
              ProfileSettings.current.bool(forKey: SettingsKey.tmdbEnabled) else {
            return nil
        }

        let tmdbId: Int
        if let id = meta.tmdbId, id > 0 {
            tmdbId = id
        } else if let resolved = await TmdbDetailsService.resolveTmdbId(for: meta) {
            tmdbId = resolved.id
        } else {
            return nil
        }

        let apiKey = TmdbDetailsService.resolvedApiKey(in: ProfileSettings.current) ?? ""
        guard !apiKey.isEmpty else { return nil }

        let preferredLang = TmdbDetailsService.preferredLanguage
        var components = URLComponents(
            string: "https://api.themoviedb.org/3/tv/\(tmdbId)/season/\(season)/episode/\(episode)"
        )
        components?.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: preferredLang),
            URLQueryItem(name: "append_to_response", value: "translations")
        ]
        guard let url = components?.url else { return nil }

        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
                return nil
            }
            let decoded = try JSONDecoder().decode(TmdbEpisodeResponse.self, from: data)
            let requestedCode = preferredLang.split(separator: "-").first.map(String.init) ?? "en"

            let matchingTrans = decoded.translations?.translations?.first(where: {
                $0.iso6391?.caseInsensitiveCompare(requestedCode) == .orderedSame
                    && (!($0.data?.name?.isEmpty ?? true) || !($0.data?.overview?.isEmpty ?? true))
            })

            let title = nonEmpty(matchingTrans?.data?.name) ?? nonEmpty(decoded.name)
            let overview = nonEmpty(matchingTrans?.data?.overview) ?? nonEmpty(decoded.overview)

            return Episode(
                title: title,
                overview: overview,
                thumbnail: decoded.stillPath.map { "https://image.tmdb.org/t/p/w780\($0)" },
                released: nonEmpty(decoded.airDate)
            )
        } catch {
            return nil
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}

private struct TmdbEpisodeResponse: Decodable {
    let name: String?
    let overview: String?
    let stillPath: String?
    let airDate: String?
    let translations: TmdbEpisodeTranslationsContainer?

    enum CodingKeys: String, CodingKey {
        case name, overview, translations
        case stillPath = "still_path"
        case airDate = "air_date"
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

/// Decodes every row it can and keeps the server's raw row count, so a single
/// malformed row drops just that row instead of failing the whole page — and
/// pagination can still advance by the true count.
private struct LossyRows<Element: Decodable>: Decodable {
    var elements: [Element] = []
    var rawCount = 0

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        while !container.isAtEnd {
            rawCount += 1
            if let element = try? container.decode(Element.self) {
                elements.append(element)
                continue
            }
            // Consume the bad row so the container advances; bail if nothing
            // matches rather than spin on the same index forever.
            if (try? container.decode(DiscardedRow.self)) == nil,
               (try? container.decode([DiscardedRow].self)) == nil,
               (try? container.decode(String.self)) == nil,
               (try? container.decode(Double.self)) == nil,
               (try? container.decode(Bool.self)) == nil,
               (try? container.decodeNil()) != true {
                break
            }
        }
    }

    private struct DiscardedRow: Decodable {}
}

struct RemoteProfile: Decodable {
    let profileIndex: Int
    let name: String
    let avatarId: String?
    let avatarUrl: String?
    let avatarColorHex: String?
    let profileBackgroundId: String?
    let profileBackgroundUrl: String?
    let usesPrimaryAddons: Bool
    let usesPrimaryPlugins: Bool
    let pinEnabled: Bool?

    var effectiveAvatarValue: String {
        let url = avatarUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return url.isEmpty ? (avatarId ?? "") : url
    }

    enum CodingKeys: String, CodingKey {
        case profileIndex
        case name
        case avatarId
        case avatarUrl
        case avatarColorHex
        case profileBackgroundId
        case profileBackgroundUrl
        case usesPrimaryAddons
        case usesPrimaryPlugins
        case pinEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        profileIndex = try container.decode(Int.self, forKey: .profileIndex)
        name = (try? container.decode(String.self, forKey: .name)) ?? ""
        avatarId = try? container.decodeIfPresent(String.self, forKey: .avatarId)
        avatarUrl = try? container.decodeIfPresent(String.self, forKey: .avatarUrl)
        avatarColorHex = try? container.decodeIfPresent(String.self, forKey: .avatarColorHex)
        profileBackgroundId = try? container.decodeIfPresent(String.self, forKey: .profileBackgroundId)
        profileBackgroundUrl = try? container.decodeIfPresent(String.self, forKey: .profileBackgroundUrl)
        usesPrimaryAddons = (try? container.decode(Bool.self, forKey: .usesPrimaryAddons)) ?? false
        usesPrimaryPlugins = (try? container.decode(Bool.self, forKey: .usesPrimaryPlugins)) ?? false
        pinEnabled = try? container.decodeIfPresent(Bool.self, forKey: .pinEnabled)
    }

    private init(copying profile: RemoteProfile, pinEnabled: Bool?) {
        profileIndex = profile.profileIndex
        name = profile.name
        avatarId = profile.avatarId
        avatarUrl = profile.avatarUrl
        avatarColorHex = profile.avatarColorHex
        profileBackgroundId = profile.profileBackgroundId
        profileBackgroundUrl = profile.profileBackgroundUrl
        usesPrimaryAddons = profile.usesPrimaryAddons
        usesPrimaryPlugins = profile.usesPrimaryPlugins
        self.pinEnabled = pinEnabled
    }

    func withPinEnabled(_ pinEnabled: Bool?) -> RemoteProfile {
        RemoteProfile(copying: self, pinEnabled: pinEnabled)
    }
}

private struct RemoteProfileLockState: Decodable {
    let profileIndex: Int
    let pinEnabled: Bool
}

struct RemoteProfilePinVerification: Decodable {
    let unlocked: Bool
    let retryAfterSeconds: Int

    var check: ProfilePinCheck {
        if unlocked { return .unlocked }
        return retryAfterSeconds > 0 ? .locked(retryAfterSeconds: retryAfterSeconds) : .incorrect
    }
}

/// The account's Home catalog layout blob (`sync_pull_home_catalog_settings`).
/// Parsed leniently from the RPC's `settings_json` so unknown fields and shape
/// drift can't abort the pull.
struct HomeCatalogSyncPayload {
    let items: [HomeCatalogSyncItem]
    let showCatalogType: Bool

    init(dictionary: [String: Any]) {
        let rawItems = dictionary["items"] as? [[String: Any]] ?? []
        self.items = rawItems.compactMap(HomeCatalogSyncItem.init(dictionary:))
        self.showCatalogType = (dictionary["show_catalog_type"] as? Bool)
            ?? (dictionary["show_catalog_type"] as? NSNumber)?.boolValue
            ?? true
    }
}

struct HomeCatalogSyncItem {
    let addonId: String
    let type: String
    let catalogId: String
    let customTitle: String
    let enabled: Bool
    let order: Int
    let isCollection: Bool
    let collectionId: String

    init?(dictionary: [String: Any]) {
        self.addonId = dictionary["addon_id"] as? String ?? ""
        self.type = dictionary["type"] as? String ?? ""
        self.catalogId = dictionary["catalog_id"] as? String ?? ""
        self.customTitle = (dictionary["custom_title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.enabled = Self.boolValue(dictionary["enabled"], default: true)
        self.order = (dictionary["order"] as? NSNumber)?.intValue
            ?? (dictionary["order"] as? Int)
            ?? 0
        self.isCollection = Self.boolValue(dictionary["is_collection"], default: false)
        self.collectionId = dictionary["collection_id"] as? String ?? ""
        // A non-collection item is only meaningful with an add-on catalog key.
        // Collection rows need a collection id.
        if isCollection {
            if collectionId.isEmpty { return nil }
        } else if addonId.isEmpty || catalogId.isEmpty {
            return nil
        }
    }

    /// JSONSerialization often surfaces booleans as NSNumber; accept both.
    private static func boolValue(_ raw: Any?, default defaultValue: Bool) -> Bool {
        if let value = raw as? Bool { return value }
        if let number = raw as? NSNumber { return number.boolValue }
        return defaultValue
    }
}

struct RemoteAddon: Decodable {
    let url: String
    let name: String?
    let enabled: Bool
    let sortOrder: Int

    init(url: String, name: String? = nil, enabled: Bool = true, sortOrder: Int = 0) {
        self.url = url
        self.name = name
        self.enabled = enabled
        self.sortOrder = sortOrder
    }

    enum CodingKeys: String, CodingKey {
        case url
        case name
        case enabled
        case sortOrder
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = (try? container.decode(String.self, forKey: .url)) ?? ""
        name = try? container.decodeIfPresent(String.self, forKey: .name)
        enabled = (try? container.decode(Bool.self, forKey: .enabled)) ?? true
        sortOrder = (try? container.decode(Int.self, forKey: .sortOrder)) ?? 0
    }
}

private struct RemotePlugin: Decodable {
    let url: String
    let sortOrder: Int

    enum CodingKeys: String, CodingKey {
        case url
        case sortOrder
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = (try? container.decode(String.self, forKey: .url)) ?? ""
        sortOrder = (try? container.decode(Int.self, forKey: .sortOrder)) ?? 0
    }
}

private struct RemoteLibraryItem: Decodable {
    let contentId: String
    let contentType: String
    let name: String
    let poster: String?
    let background: String?
    let description: String?
    let releaseInfo: String?
    let imdbRating: Double?
    let genres: [String]
    let addedAt: Int64
    let status: String?
    let statusUpdatedAt: Int64?

    var meta: NuvioMeta {
        let parsedYear = releaseInfo.flatMap { Int(String($0.prefix(4))) }
        return NuvioMeta(
            id: contentId,
            name: name.isEmpty ? contentId : name,
            description: description,
            posterUrl: poster,
            backgroundUrl: background,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: NuvioAPIClient.normalizedContentType(contentType),
            year: parsedYear,
            genres: genres,
            rating: imdbRating,
            releaseInfo: releaseInfo,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )
    }

    enum CodingKeys: String, CodingKey {
        case contentId
        case contentType
        case name
        case poster
        case background
        case description
        case releaseInfo
        case imdbRating
        case genres
        case addedAt
        case status
        case statusUpdatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        contentId = try container.decode(String.self, forKey: .contentId)
        contentType = try container.decode(String.self, forKey: .contentType)
        name = (try? container.decode(String.self, forKey: .name)) ?? ""
        poster = try? container.decodeIfPresent(String.self, forKey: .poster)
        background = try? container.decodeIfPresent(String.self, forKey: .background)
        description = try? container.decodeIfPresent(String.self, forKey: .description)
        releaseInfo = try? container.decodeIfPresent(String.self, forKey: .releaseInfo)
        imdbRating = try? container.decodeIfPresent(Double.self, forKey: .imdbRating)
        genres = (try? container.decode([String].self, forKey: .genres)) ?? []
        addedAt = (try? container.decode(Int64.self, forKey: .addedAt)) ?? 0
        status = try? container.decodeIfPresent(String.self, forKey: .status)
        statusUpdatedAt = try? container.decodeIfPresent(Int64.self, forKey: .statusUpdatedAt)
    }
}

private struct RemoteWatchedItem: Decodable {
    let contentId: String
    let contentType: String
    let title: String
    let season: Int?
    let episode: Int?
    let watchedAt: Int64

    var meta: NuvioMeta {
        NuvioMeta(
            id: contentId,
            name: title.isEmpty ? contentId : title,
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: NuvioAPIClient.normalizedContentType(contentType),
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
    }

    enum CodingKeys: String, CodingKey {
        case contentId
        case contentType
        case title
        case season
        case episode
        case watchedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        contentId = try container.decode(String.self, forKey: .contentId)
        contentType = try container.decode(String.self, forKey: .contentType)
        title = (try? container.decode(String.self, forKey: .title)) ?? ""
        season = try? container.decodeIfPresent(Int.self, forKey: .season)
        episode = try? container.decodeIfPresent(Int.self, forKey: .episode)
        watchedAt = (try? container.decode(Int64.self, forKey: .watchedAt)) ?? 0
    }
}

private struct RemoteWatchProgress: Decodable {
    let contentId: String
    let contentType: String
    let videoId: String
    let season: Int?
    let episode: Int?
    let position: Int64
    let duration: Int64
    let lastWatched: Int64
    let progressKey: String

    enum CodingKeys: String, CodingKey {
        case contentId
        case contentType
        case videoId
        case season
        case episode
        case position
        case duration
        case lastWatched
        case progressKey
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        contentId = try container.decode(String.self, forKey: .contentId)
        contentType = try container.decode(String.self, forKey: .contentType)
        videoId = (try? container.decode(String.self, forKey: .videoId)) ?? contentId
        season = try? container.decodeIfPresent(Int.self, forKey: .season)
        episode = try? container.decodeIfPresent(Int.self, forKey: .episode)
        position = (try? container.decode(Int64.self, forKey: .position)) ?? 0
        duration = (try? container.decode(Int64.self, forKey: .duration)) ?? 0
        lastWatched = (try? container.decode(Int64.self, forKey: .lastWatched)) ?? 0
        progressKey = (try? container.decode(String.self, forKey: .progressKey)) ?? contentId
    }
}

extension UserDefaults {
    /// Writes a setting only when its value differs (nil removes it, if set). Writing the
    /// same value still tells every observer that settings changed
    /// (`UserDefaults.didChangeNotification`, `@AppStorage`), and an account pull imports
    /// every setting it carries: each screen that reads settings, Details and the stream
    /// list among them, was computed again once per setting while the pull ran.
    func setIfChanged(_ value: Any?, forKey key: String) {
        let current = object(forKey: key)
        guard let value else {
            if current != nil { removeObject(forKey: key) }
            return
        }
        if let current = current as? NSObject, current.isEqual(value) { return }
        set(value, forKey: key)
    }
}
