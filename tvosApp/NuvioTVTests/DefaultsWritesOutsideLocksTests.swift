import XCTest
@testable import NuvioTV

/// A UserDefaults write runs its observers (SwiftUI's @AppStorage among them) on the
/// writing thread before it returns. If a store's lock is held at that moment, an observer
/// that waits for the main thread, while the main thread waits for that lock, deadlocks the
/// app. Each test observes the UserDefaults changes a store makes on the calling thread and
/// checks, from another thread, that the store's lock can be taken at that moment.
final class DefaultsWritesOutsideLocksTests: XCTestCase {
    private var profiles: [String] = []
    private var logoutMarkerKeys: [String] = []
    private var credentialMarkerKeys: [String] = []

    override func tearDown() {
        for id in profiles {
            RemoteLibraryStore.clearAll(for: id)
            ProfileSettings.store(for: id).removePersistentDomain(forName: "nuvio.tv.profile.settings.\(id)")
        }
        logoutMarkerKeys.forEach(UserDefaults.standard.removeObject(forKey:))
        credentialMarkerKeys.forEach(UserDefaults.standard.removeObject(forKey:))
        ProfileSettings.clearActiveProfile()
        super.tearDown()
    }

    private func newProfile() -> String {
        let id = "defaults-locks-\(UUID().uuidString)"
        profiles.append(id)
        return id
    }

    // MARK: - ProviderOAuthTokenPairStorage

    func testTokenClearWritesLogoutMarkerOutsideLock() {
        let scope = newProfile()
        let storage = SimklKeychainTokenStorage(keychain: FakeKeychain())
        XCTAssertTrue(storage.saveTokens(accessToken: "access", refreshToken: "refresh", for: scope))
        logoutMarkerKeys.append(logoutMarkerKey(scope))

        let observed = observeDefaultsChanges(probe: Self.probeTokenLock) {
            _ = storage.clearTokens(for: scope)
        }

        XCTAssertGreaterThan(observed, 0, "the logout marker write should have been observed")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: logoutMarkerKey(scope)))
        XCTAssertNil(storage.accessToken(for: scope))
    }

    func testTokenSaveAfterLogoutRemovesMarkerAndLegacyMirrorsOutsideLock() {
        let scope = newProfile()
        let storage = SimklKeychainTokenStorage(keychain: FakeKeychain())
        XCTAssertTrue(storage.saveTokens(accessToken: "old", refreshToken: nil, for: scope))
        _ = storage.clearTokens(for: scope)
        logoutMarkerKeys.append(logoutMarkerKey(scope))
        ProfileSettings.store(for: scope).set("stale-mirror", forKey: SettingsKey.simklAccessToken)

        let observed = observeDefaultsChanges(probe: Self.probeTokenLock) {
            XCTAssertTrue(storage.saveTokens(accessToken: "new", refreshToken: "refresh", for: scope))
        }

        XCTAssertGreaterThan(observed, 0, "the marker and mirror removals should have been observed")
        XCTAssertNil(UserDefaults.standard.object(forKey: logoutMarkerKey(scope)))
        XCTAssertNil(ProfileSettings.store(for: scope).object(forKey: SettingsKey.simklAccessToken))
        XCTAssertEqual(storage.accessToken(for: scope), "new")
        XCTAssertEqual(storage.refreshToken(for: scope), "refresh")
    }

    // MARK: - ProviderCredentialStore

    /// An account sync clearing a key in the background (an empty debrid key from another
    /// device) while Home's hero reads one on the main thread.
    func testCredentialClearWritesMarkersOutsideLock() {
        let profile = newProfile()
        let store = ProfileSettings.store(for: profile)
        let keychain = FakeKeychain()
        let key = SettingsKey.debridApiKey
        XCTAssertTrue(ProviderCredentialStore.set("secret", forKey: key, in: store, profileScope: profile, keychain: keychain))
        let clearMarker = "nuvio.tv.security.providerCredentialExplicitlyCleared.\(profile):\(key)"
        let deletionMarker = "nuvio.tv.security.providerCredentialDeletionPending.\(profile):\(key)"
        credentialMarkerKeys += [clearMarker, deletionMarker]

        let observed = observeDefaultsChanges(probe: Self.probeCredentialLock) {
            XCTAssertTrue(ProviderCredentialStore.set(nil, forKey: key, in: store, profileScope: profile, keychain: keychain))
        }

        XCTAssertGreaterThan(observed, 0, "the clear markers should have been observed")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: clearMarker))
        XCTAssertNil(UserDefaults.standard.object(forKey: deletionMarker))
        XCTAssertNil(ProviderCredentialStore.string(forKey: key, in: store, profileScope: profile, keychain: keychain))
    }

    func testCredentialSaveRemovesLegacyMirrorOutsideLock() {
        let profile = newProfile()
        let store = ProfileSettings.store(for: profile)
        let keychain = FakeKeychain()
        let key = SettingsKey.debridApiKey
        store.set("legacy", forKey: key)

        let observed = observeDefaultsChanges(probe: Self.probeCredentialLock) {
            XCTAssertTrue(ProviderCredentialStore.set("new", forKey: key, in: store, profileScope: profile, keychain: keychain))
        }

        XCTAssertGreaterThan(observed, 0, "the legacy mirror's removal should have been observed")
        XCTAssertNil(store.object(forKey: key))
        XCTAssertEqual(ProviderCredentialStore.string(forKey: key, in: store, profileScope: profile, keychain: keychain), "new")
    }

    // MARK: - RemoteLibraryStore

    func testRemoteLibraryTracksKeysOutsideLock() {
        let profile = newProfile()
        let item = LibraryStoreItem(meta: NuvioMeta(id: "tt1", name: "One", type: "movie"), addedAt: Date())

        _ = observeDefaultsChanges(probe: Self.probeRemoteLibraryLock) {
            XCTAssertTrue(RemoteLibraryStore.save(items: [item], source: .trakt, profileId: profile, accountBindingId: "acc"))
        }

        // The tracked-key index still reaches UserDefaults.
        let trackedKey = "nuvio.tv.remoteLibrary.trackedKeys.\(profile)"
        let persisted = expectation(for: NSPredicate { _, _ in
            !(UserDefaults.standard.stringArray(forKey: trackedKey) ?? []).isEmpty
        }, evaluatedWith: nil)
        wait(for: [persisted], timeout: 5)

        RemoteLibraryStore.clearAll(for: profile)
        XCTAssertNil(RemoteLibraryStore.load(source: .trakt, profileId: profile, accountBindingId: "acc"))
    }

    // MARK: - AddonCatalogRemovalStore

    func testAddonRemovalReconcileWritesProfileIDOutsideLock() {
        let profile = newProfile()
        let settings = ProfileSettings.store(for: profile)

        let observed = observeDefaultsChanges(probe: { Self.probeAddonRemovalLock(settings) }) {
            AddonCatalogRemovalStore.reconcile(in: settings, profileID: profile)
        }

        XCTAssertGreaterThan(observed, 0, "the profile ID write should have been observed")
        XCTAssertEqual(settings.string(forKey: "nuvio.tv.profile.settings.profileID"), profile)
    }

    // MARK: - Helpers

    private func logoutMarkerKey(_ scope: String) -> String {
        "nuvio.tv.oauthPair.logoutPending.com.nuvio.tv.simkl.auth.\(scope)"
    }

    /// Each takes the store's lock.
    private static func probeTokenLock() {
        _ = SimklKeychainTokenStorage(keychain: FakeKeychain()).accessToken(for: "probe-\(UUID().uuidString)")
    }

    private static func probeCredentialLock() {
        _ = ProviderCredentialStore.keychainReadIsAvailable(
            forKey: SettingsKey.debridApiKey,
            in: .standard,
            profileScope: "probe-\(UUID().uuidString)",
            keychain: FakeKeychain()
        )
    }

    private static func probeRemoteLibraryLock() {
        _ = RemoteLibraryStore.revision(source: .trakt, profileId: "probe", accountBindingId: "probe")
    }

    private static func probeAddonRemovalLock(_ settings: UserDefaults) {
        _ = AddonCatalogRemovalStore.context(in: settings)
    }

    /// Runs `body`, and for every UserDefaults change it makes on this thread, runs `probe`
    /// on another thread and fails if it can't finish. Returns how many changes were observed.
    private func observeDefaultsChanges(probe: @escaping @Sendable () -> Void, _ body: () -> Void) -> Int {
        let writer = Thread.current
        let observed = Counter()
        let token = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            guard Thread.current == writer else { return }
            observed.value += 1
            let finished = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async {
                probe()
                finished.signal()
            }
            if finished.wait(timeout: .now() + 2) == .timedOut {
                XCTFail("UserDefaults was written while the store's lock was held")
            }
        }
        body()
        NotificationCenter.default.removeObserver(token)
        return observed.value
    }

    private final class Counter: @unchecked Sendable {
        var value = 0
    }

    private final class FakeKeychain: ProviderCredentialKeychain, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]

        func read(service: String, account: String) -> ProviderCredentialKeychainRead {
            lock.lock(); defer { lock.unlock() }
            return values["\(service)|\(account)"].map { .value($0) } ?? .missing
        }

        func write(_ value: String, service: String, account: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            values["\(service)|\(account)"] = value
            return true
        }

        func delete(service: String, account: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            values.removeValue(forKey: "\(service)|\(account)")
            return true
        }
    }
}
