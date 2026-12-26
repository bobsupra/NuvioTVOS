import XCTest
@testable import NuvioTV

enum ProfileManagerTestDefaults {
    private static let profilesKey = "nuvio.profiles"
    private static let primaryProfileKey = "nuvio.tv.profile.settings.isPrimary"

    static func seedEmptyProfiles() {
        UserDefaults.standard.set(Data("[]".utf8), forKey: profilesKey)
    }

    static func restoreProfiles(_ value: Any?) {
        if let value {
            UserDefaults.standard.set(value, forKey: profilesKey)
        } else {
            UserDefaults.standard.removeObject(forKey: profilesKey)
        }
    }

    static func seedIsolatedProfileScope(_ profileID: String) {
        guard let suite = UserDefaults(suiteName: "nuvio.tv.profile.settings.\(profileID)") else { return }
        suite.set(profileID, forKey: "nuvio.tv.profile.settings.profileID")
        suite.set(true, forKey: "nuvio.tv.profile.settings.seeded")
        suite.set(false, forKey: primaryProfileKey)
        suite.set(true, forKey: "nuvio.tv.profile.settings.traktIsolation.v1")
        suite.set(true, forKey: "nuvio.tv.profile.settings.simklIsolation.v1")
        suite.set(true, forKey: "nuvio.tv.profile.settings.mdbListIsolation.v1")

        // A scoped empty list prevents activation from consuming shared legacy history.
        UserDefaults.standard.set(
            Data("[]".utf8),
            forKey: "nuvio.tv.continueWatching.items.\(profileID)"
        )
    }

    static func cleanIsolatedProfileScopes(_ profileIDs: [String]) {
        for profileID in profileIDs {
            ContinueWatchingStore.eraseProfile(profileID)
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
            UserDefaults.standard.removeObject(forKey: "nuvio.tv.continueWatching.items.\(profileID)")
        }
    }
}

struct ProfileTestContextSnapshot {
    private static let primaryProfileKey = "nuvio.tv.profile.settings.isPrimary"
    private static let lastActiveProfileKey = "nuvio.lastActiveProfileId"
    private static let managerActiveProfileKey = "nuvio.active_profile_id"

    private let profileSettingsID = ProfileSettings.activeProfileID
    private let profileSettingsStore = ProfileSettings.current
    private let primaryProfileValue = ProfileSettings.current.object(forKey: Self.primaryProfileKey)
    private let continueWatchingID = ContinueWatchingStore.activeProfileId
    private let watchProgressID = WatchProgressLedger.activeProfileId
    private let continueWatchingDismissID = ContinueWatchingDismissStore.activeProfileId
    private let libraryID = LibraryStore.activeProfileId
    private let watchedID = WatchedStore.activeProfileId
    private let collectionsID = CollectionsStore.activeProfileId
    private let lastActiveProfileValue = UserDefaults.standard.object(forKey: Self.lastActiveProfileKey)
    private let managerActiveProfileValue = UserDefaults.standard.object(forKey: Self.managerActiveProfileKey)

    func restore() {
        if let profileSettingsID {
            ProfileSettings.setActiveProfile(profileSettingsID, isPrimary: primaryProfileValue as? Bool)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        Self.restore(primaryProfileValue, key: Self.primaryProfileKey, in: profileSettingsStore)

        ContinueWatchingStore.setActiveProfile(continueWatchingID)
        WatchProgressLedger.setActiveProfile(watchProgressID)
        ContinueWatchingDismissStore.setActiveProfile(continueWatchingDismissID)
        LibraryStore.setActiveProfile(libraryID)
        WatchedStore.setActiveProfile(watchedID)
        CollectionsStore.setActiveProfile(collectionsID)

        Self.restore(lastActiveProfileValue, key: Self.lastActiveProfileKey, in: .standard)
        Self.restore(managerActiveProfileValue, key: Self.managerActiveProfileKey, in: .standard)
    }

    private static func restore(_ value: Any?, key: String, in defaults: UserDefaults) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

final class AuthReauthFlowTests: XCTestCase {

    func testAuthSessionExpiration() {
        let expiredSession = AuthSession(
            accessToken: "test_access",
            refreshToken: "test_refresh",
            userId: "user_123",
            email: "test@example.com",
            expiresAt: Date().timeIntervalSince1970 - 100 // 100s in past
        )
        XCTAssertTrue(expiredSession.isExpired)

        let validSession = AuthSession(
            accessToken: "test_access",
            refreshToken: "test_refresh",
            userId: "user_123",
            email: "test@example.com",
            expiresAt: Date().timeIntervalSince1970 + 3600 // 1 hr in future
        )
        XCTAssertFalse(validSession.isExpired)

        let nilExpirySession = AuthSession(
            accessToken: "test_access",
            refreshToken: "test_refresh",
            userId: "user_123",
            email: "test@example.com",
            expiresAt: nil
        )
        XCTAssertFalse(nilExpirySession.isExpired)
    }

    func testAuthErrorProperties() {
        let error400 = AuthError(message: "Invalid Refresh Token: Refresh Token Not Found", statusCode: 400)
        XCTAssertEqual(error400.statusCode, 400)
        XCTAssertEqual(error400.errorDescription, "Invalid Refresh Token: Refresh Token Not Found")

        let error401 = AuthError(message: "JWT expired", statusCode: 401)
        XCTAssertEqual(error401.statusCode, 401)

        let error403 = AuthError(message: "bad_jwt", statusCode: 403)
        XCTAssertEqual(error403.statusCode, 403)
    }

    func testReauthenticationMessage() {
        XCTAssertEqual(
            NuvioSyncManager.reauthenticationMessage,
            "Your Nuvio session expired. Sign in again to resume syncing."
        )
    }

    func testReauthLocalizationFallbacks() {
        XCTAssertFalse(L10n.string("reauth_title", fallback: "Reconnect Nuvio Account").isEmpty)
        XCTAssertFalse(L10n.string("reauth_subtitle", fallback: "Your session expired.").isEmpty)
        XCTAssertFalse(L10n.string("reauth_banner_title", fallback: "Account Sync Paused").isEmpty)
        XCTAssertFalse(L10n.string("reauth_banner_subtitle", fallback: "Your Nuvio session expired.").isEmpty)
        XCTAssertFalse(L10n.string("reauth_action_title", fallback: "Reconnect Account").isEmpty)
        XCTAssertFalse(L10n.string("reauth_action_subtitle", fallback: "Your session expired.").isEmpty)
        XCTAssertFalse(L10n.string("reauth_success", fallback: "Reconnected successfully! Resuming sync…").isEmpty)
    }

    func testTvLoginWebBaseURL() {
        XCTAssertEqual(AuthConfig.officialTvLoginWebBaseURL, "https://nuvio.tv/tv-login")
        XCTAssertEqual(AuthConfig.officialAPIBaseURL, "https://api.nuvio.tv")
        XCTAssertEqual(AuthConfig.tvLoginWebBaseURL, "https://nuvio.tv/tv-login")
        XCTAssertFalse(AuthConfig.tvLoginWebBaseURL.contains("api.nuvio.tv"))
    }

    func testDeviceLoginStartResultDecodesTheShortCode() throws {
        let json = """
        [{
            "device_code": "4f1c2a9e7b",
            "user_code": "C46B62",
            "verification_uri": "https://nuvio.tv/link",
            "verification_uri_complete": "https://nuvio.tv/link?code=C46B62",
            "expires_at": "2026-11-16T22:00:00Z",
            "poll_interval_seconds": 5
        }]
        """.data(using: .utf8)!

        let result = try XCTUnwrap(JSONDecoder().decode([DeviceLoginStartResult].self, from: json).first)
        XCTAssertEqual(result.deviceCode, "4f1c2a9e7b")
        XCTAssertEqual(result.userCode, "C46B62")
        XCTAssertEqual(result.verificationURI, "https://nuvio.tv/link")
        XCTAssertEqual(result.verificationURIComplete, "https://nuvio.tv/link?code=C46B62")
        XCTAssertEqual(result.pollIntervalSeconds, 5)
        XCTAssertTrue(result.isComplete)
    }

    func testDeviceLoginStartResultWithoutAUserCodeIsIncomplete() throws {
        let json = """
        {
            "device_code": "4f1c2a9e7b",
            "user_code": "",
            "verification_uri": "https://nuvio.tv/link",
            "verification_uri_complete": "https://nuvio.tv/link?code=",
            "expires_at": "2026-11-16T22:00:00Z"
        }
        """.data(using: .utf8)!

        let result = try JSONDecoder().decode(DeviceLoginStartResult.self, from: json)
        XCTAssertEqual(result.pollIntervalSeconds, 3)
        XCTAssertFalse(result.isComplete)
    }

    func testTvLoginStartResultSanitizesAPINuvioURL() throws {
        // Issue #91: Backend returns web_url with api.nuvio.tv which fails when scanned by mobile camera
        let json = """
        {
            "code": "TESTCODE",
            "web_url": "https://api.nuvio.tv/tv-login?code=TESTCODE",
            "expires_at": "2026-09-15T16:00:00Z",
            "poll_interval_seconds": 3
        }
        """.data(using: .utf8)!

        let result = try JSONDecoder().decode(TvLoginStartResult.self, from: json)
        XCTAssertEqual(result.webUrl, "https://nuvio.tv/tv-login?code=TESTCODE")
        XCTAssertFalse(result.webUrl.contains("api.nuvio.tv"))
    }

    func testTvLoginStartResultPreservesCustomServerURL() throws {
        let json = """
        {
            "code": "CUSTOMCODE",
            "web_url": "https://nuvio.mycustomdomain.com/tv-login?code=CUSTOMCODE",
            "expires_at": "2026-09-15T16:00:00Z",
            "poll_interval_seconds": 3
        }
        """.data(using: .utf8)!

        let result = try JSONDecoder().decode(TvLoginStartResult.self, from: json)
        XCTAssertEqual(result.webUrl, "https://nuvio.mycustomdomain.com/tv-login?code=CUSTOMCODE")
    }

    func testTvLoginStartResultEmptyURLFallback() throws {
        let json = """
        {
            "code": "FALLBACKCODE",
            "web_url": "",
            "expires_at": "2026-09-15T16:00:00Z",
            "poll_interval_seconds": 3
        }
        """.data(using: .utf8)!

        let result = try JSONDecoder().decode(TvLoginStartResult.self, from: json)
        XCTAssertEqual(result.webUrl, "\(AuthConfig.tvLoginWebBaseURL)?code=FALLBACKCODE")
    }
}
final class TraktProfileIsolationTests: XCTestCase {
    private var primaryID = ""
    private var secondaryID = ""

    override func setUp() {
        super.setUp()
        primaryID = "trakt-primary-\(UUID().uuidString)"
        secondaryID = "trakt-secondary-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(primaryID, isPrimary: true)
    }

    override func tearDown() {
        ProfileSettings.clearActiveProfile()
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(primaryID)")
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(secondaryID)")
        super.tearDown()
    }

    func testNewSecondaryProfileDoesNotInheritPrimaryTraktLink() {
        let primary = ProfileSettings.current
        primary.set("client-id", forKey: SettingsKey.traktClientID)
        primary.set("client-secret", forKey: SettingsKey.traktClientSecret)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "primary-access",
                tokenType: "Bearer",
                expiresIn: 3600,
                refreshToken: "primary-refresh",
                createdAt: Int(Date().timeIntervalSince1970)
            ),
            clientID: "client-id",
            store: primary
        )

        ProfileSettings.seedNewProfile(secondaryID)
        let secondary = ProfileSettings.store(for: secondaryID)

        XCTAssertNil(secondary.string(forKey: SettingsKey.traktClientID))
        XCTAssertNil(secondary.string(forKey: SettingsKey.traktClientSecret))
        XCTAssertFalse(TraktAuthStore.isAuthenticated(in: secondary))
        XCTAssertFalse(RemoteTrackingState.shouldMirrorWatchedHistoryToTrakt(in: secondary))
    }

    func testCapturedTraktStoreStopsWritingAfterProfileSwitch() {
        ProfileSettings.seedNewProfile(secondaryID)
        ProfileSettings.setActiveProfile(secondaryID, isPrimary: false)
        let secondary = ProfileSettings.current
        secondary.set("secondary-client", forKey: SettingsKey.traktClientID)
        secondary.set("secondary-secret", forKey: SettingsKey.traktClientSecret)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "secondary-access",
                tokenType: "Bearer",
                expiresIn: 3600,
                refreshToken: "secondary-refresh",
                createdAt: Int(Date().timeIntervalSince1970)
            ),
            clientID: "secondary-client",
            store: secondary
        )

        XCTAssertTrue(RemoteTrackingState.shouldMirrorWatchedHistoryToTrakt(in: secondary))
        ProfileSettings.setActiveProfile(primaryID, isPrimary: true)
        XCTAssertFalse(ProfileSettings.isActiveStore(secondary))
        XCTAssertFalse(RemoteTrackingState.shouldMirrorWatchedHistoryToTrakt(in: secondary))
    }
}

final class SimklProfileIsolationTests: XCTestCase {
    private var primaryID = ""
    private var secondaryID = ""
    private let tokenStorage = SimklMemoryTokenStorage()

    override func setUp() {
        super.setUp()
        primaryID = "simkl-primary-\(UUID().uuidString)"
        secondaryID = "simkl-secondary-\(UUID().uuidString)"
        tokenStorage.setAccessToken(nil, for: primaryID)
        tokenStorage.setAccessToken(nil, for: secondaryID)
        ProfileSettings.setActiveProfile(primaryID, isPrimary: true)
    }

    override func tearDown() {
        tokenStorage.setAccessToken(nil, for: primaryID)
        tokenStorage.setAccessToken(nil, for: secondaryID)
        ProfileSettings.clearActiveProfile()
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(primaryID)")
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(secondaryID)")
        super.tearDown()
    }

    func testNewSecondaryProfileDoesNotInheritPrimarySimklLink() {
        let primary = ProfileSettings.current
        primary.set("simkl-client", forKey: SettingsKey.simklClientID)
        SimklAuthStore.saveToken(
            "primary-simkl-token",
            clientID: "simkl-client",
            profileScope: primaryID,
            store: primary,
            tokenStorage: tokenStorage
        )
        primary.set(TraktWatchProgressSource.simkl.rawValue, forKey: SettingsKey.traktWatchProgressSource)

        ProfileSettings.seedNewProfile(secondaryID)
        let secondary = ProfileSettings.store(for: secondaryID)

        XCTAssertNil(secondary.string(forKey: SettingsKey.simklClientID))
        XCTAssertNil(secondary.string(forKey: SettingsKey.simklAccessToken))
        XCTAssertNil(tokenStorage.accessToken(for: secondaryID))
        XCTAssertNil(SimklRuntimeSession.authenticatedState(store: secondary, tokenStorage: tokenStorage, profileScope: secondaryID))
        XCTAssertFalse(RemoteTrackingState.isProgressSourceAuthenticated(
            .simkl,
            in: secondary,
            simklTokenStorage: tokenStorage,
            profileScope: secondaryID
        ))
    }

    func testCapturedSimklStoreStopsWritingAfterProfileSwitch() {
        ProfileSettings.seedNewProfile(secondaryID)
        ProfileSettings.setActiveProfile(secondaryID, isPrimary: false)
        let secondary = ProfileSettings.current
        secondary.set("secondary-simkl-client", forKey: SettingsKey.simklClientID)
        SimklAuthStore.saveToken(
            "secondary-simkl-token",
            clientID: "secondary-simkl-client",
            profileScope: secondaryID,
            store: secondary,
            tokenStorage: tokenStorage
        )
        secondary.set(TraktWatchProgressSource.simkl.rawValue, forKey: SettingsKey.traktWatchProgressSource)

        XCTAssertTrue(RemoteTrackingState.isProgressSourceAuthenticated(
            .simkl,
            in: secondary,
            simklTokenStorage: tokenStorage,
            profileScope: secondaryID
        ))
        ProfileSettings.setActiveProfile(primaryID, isPrimary: true)
        XCTAssertFalse(ProfileSettings.isActiveStore(secondary))
        XCTAssertFalse(RemoteTrackingState.isProgressSourceAuthenticated(
            .simkl,
            in: secondary,
            simklTokenStorage: tokenStorage,
            profileScope: secondaryID
        ))
    }
}

final class MdbListProfileIsolationTests: XCTestCase {
    private var primaryID = ""
    private var secondaryID = ""
    private let tokenStorage = MdbListMemoryTokenStorage()

    override func setUp() {
        super.setUp()
        primaryID = "mdblist-primary-\(UUID().uuidString)"
        secondaryID = "mdblist-secondary-\(UUID().uuidString)"
        tokenStorage.remove(for: primaryID)
        tokenStorage.remove(for: secondaryID)
        ProfileSettings.setActiveProfile(primaryID, isPrimary: true)
    }

    override func tearDown() {
        tokenStorage.remove(for: primaryID)
        tokenStorage.remove(for: secondaryID)
        ProfileSettings.clearActiveProfile()
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(primaryID)")
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(secondaryID)")
        super.tearDown()
    }

    func testNewSecondaryProfileDoesNotInheritPrimaryMdbListLink() {
        let primary = ProfileSettings.current
        primary.set("mdblist-api-key", forKey: SettingsKey.mdbListApiKey)
        primary.set(true, forKey: SettingsKey.mdbListEnabled)
        primary.set(TraktWatchProgressSource.mdblist.rawValue, forKey: SettingsKey.traktWatchProgressSource)

        ProfileSettings.seedNewProfile(secondaryID)
        let secondary = ProfileSettings.store(for: secondaryID)

        XCTAssertNil(secondary.string(forKey: SettingsKey.mdbListApiKey))
        XCTAssertFalse(secondary.bool(forKey: SettingsKey.mdbListEnabled))
        XCTAssertFalse(MdbListRuntimeSession.isAuthenticated(in: secondary, tokenStorage: tokenStorage, profileScope: secondaryID))
        XCTAssertFalse(RemoteTrackingState.isProgressSourceAuthenticated(
            .mdblist,
            in: secondary,
            mdbListTokenStorage: tokenStorage,
            profileScope: secondaryID
        ))
    }

    func testCapturedMdbListStoreStopsWritingAfterProfileSwitch() {
        ProfileSettings.seedNewProfile(secondaryID)
        ProfileSettings.setActiveProfile(secondaryID, isPrimary: false)
        let secondary = ProfileSettings.current
        MdbListAuthStore.saveTokens(
            MdbListStoredTokens(
                accessToken: "secondary-token",
                refreshToken: "secondary-refresh",
                expiresAtMillis: Date().timeIntervalSince1970 * 1_000 + 3_600_000
            ),
            user: MdbListUser(accountID: "sec", username: "secuser", displayName: "Secondary"),
            profileScope: secondaryID,
            store: secondary,
            tokenStorage: tokenStorage
        )
        secondary.set(TraktWatchProgressSource.mdblist.rawValue, forKey: SettingsKey.traktWatchProgressSource)

        XCTAssertTrue(RemoteTrackingState.isProgressSourceAuthenticated(.mdblist, in: secondary, mdbListTokenStorage: tokenStorage, profileScope: secondaryID))
        ProfileSettings.setActiveProfile(primaryID, isPrimary: true)
        XCTAssertFalse(ProfileSettings.isActiveStore(secondary))
        XCTAssertFalse(RemoteTrackingState.isProgressSourceAuthenticated(.mdblist, in: secondary, mdbListTokenStorage: tokenStorage, profileScope: secondaryID))
    }
}

final class ProfileManagerLimitTests: XCTestCase {
    private var tempDir: URL!
    private var originalProfiles: Any?
    private var profileContextSnapshot: ProfileTestContextSnapshot!
    private var fixtureProfileIDs: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        originalProfiles = UserDefaults.standard.object(forKey: "nuvio.profiles")
        profileContextSnapshot = ProfileTestContextSnapshot()
        fixtureProfileIDs = []
        ProfileManagerTestDefaults.seedEmptyProfiles()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("profile-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        profileContextSnapshot.restore()
        ProfileManagerTestDefaults.cleanIsolatedProfileScopes(fixtureProfileIDs)
        try? FileManager.default.removeItem(at: tempDir)
        ProfileManagerTestDefaults.restoreProfiles(originalProfiles)
        try super.tearDownWithError()
    }

    @MainActor
    func testLaunchOpensInTheStartingProfilesLanguage() throws {
        let key = AppLocaleManager.storageKey
        let sharedLanguage = UserDefaults.standard.object(forKey: key)
        let language = AppLocaleManager.shared.language
        defer {
            AppLocaleManager.shared.setLanguage(language, persist: false)
            UserDefaults.standard.set(sharedLanguage, forKey: key)
        }
        let french = Profile(id: UUID().uuidString, name: "French")
        let german = Profile(id: UUID().uuidString, name: "German")
        fixtureProfileIDs = [french.id, german.id]
        fixtureProfileIDs.forEach(ProfileManagerTestDefaults.seedIsolatedProfileScope)
        let manager = try ProfileManager(baseDir: tempDir.path)
        try manager.replaceProfiles([french, german])
        try manager.switchProfile(id: french.id)

        // The German profile's language is the last one changed, then the app starts again:
        // no profile is active yet, and the language is the shared one.
        ProfileSettings.setActiveProfile(french.id, isPrimary: false)
        AppLocaleManager.shared.setLanguage(.french)
        ProfileSettings.setActiveProfile(german.id, isPrimary: false)
        AppLocaleManager.shared.setLanguage(.german)
        ProfileSettings.clearActiveProfile()

        let viewModel = ProfileViewModel(profileManager: manager)
        XCTAssertEqual(viewModel.activeProfile?.id, french.id)
        XCTAssertEqual(AppLocaleManager.shared.language, .french)
        XCTAssertEqual(L10n.string("nav_calendar", fallback: "Calendar"), "Calendrier")

        // A switch reloads the language as ContentView does when the active profile changes.
        viewModel.requestSwitch(to: german)
        AppLocaleManager.shared.reloadFromProfileStore()
        XCTAssertEqual(AppLocaleManager.shared.language, .german)
    }

    @MainActor
    func testLaunchOpensInTheStartingProfilesFont() throws {
        let key = AppFontManager.storageKey
        let sharedFont = UserDefaults.standard.object(forKey: key)
        let font = AppFontManager.shared.currentFont
        defer {
            AppFontManager.shared.setFont(font, persist: false)
            UserDefaults.standard.set(sharedFont, forKey: key)
        }
        let untouched = Profile(id: UUID().uuidString, name: "Untouched")
        let rounded = Profile(id: UUID().uuidString, name: "Rounded")
        fixtureProfileIDs = [untouched.id, rounded.id]
        fixtureProfileIDs.forEach(ProfileManagerTestDefaults.seedIsolatedProfileScope)
        let manager = try ProfileManager(baseDir: tempDir.path)
        try manager.replaceProfiles([untouched, rounded])
        try manager.switchProfile(id: untouched.id)

        // Only the Rounded profile ever chose a font, then the app starts again: with none
        // saved in the starting profile, the font manager takes the shared one.
        ProfileSettings.setActiveProfile(rounded.id, isPrimary: false)
        AppFontManager.shared.setFont(.rounded)
        ProfileSettings.clearActiveProfile()

        let viewModel = ProfileViewModel(profileManager: manager)
        XCTAssertEqual(viewModel.activeProfile?.id, untouched.id)
        XCTAssertEqual(AppFontManager.shared.currentFont, .inter)

        // A switch reloads the font as ContentView does when the active profile changes.
        viewModel.requestSwitch(to: rounded)
        AppFontManager.shared.reloadFromProfileStore()
        XCTAssertEqual(AppFontManager.shared.currentFont, .rounded)
    }

    func testProfileLimitEnforcedInProfileManager() throws {
        let manager = try ProfileManager(baseDir: tempDir.path)

        // Initially 0 profiles, can create up to 6
        XCTAssertTrue(manager.canCreateProfile)

        for i in 1...6 {
            XCTAssertTrue(manager.canCreateProfile, "Should be able to create profile \(i)")
            _ = try manager.createProfile(input: CreateProfileInput(name: "User \(i)", profileType: .adult, avatarId: "", pin: nil))
        }

        XCTAssertEqual(try manager.getProfiles().count, 6)
        XCTAssertFalse(manager.canCreateProfile, "canCreateProfile should be false when 6 profiles exist")

        // 7th profile should throw maxProfilesReached
        XCTAssertThrowsError(try manager.createProfile(input: CreateProfileInput(name: "User 7", profileType: .adult, avatarId: "", pin: nil))) { error in
            guard let managerError = error as? ProfileManagerError else {
                return XCTFail("Expected ProfileManagerError but got \(error)")
            }
            XCTAssertEqual(managerError, .maxProfilesReached)
            XCTAssertEqual(managerError.errorDescription, "You've reached the maximum of 6 profiles. Remove one to create another.")
        }

        // Count must remain 6
        XCTAssertEqual(try manager.getProfiles().count, 6)
    }

    /// Counts what one load asks of the profile store.
    private final class CountingProfileManager: ProfileManager {
        private(set) var listReads = 0
        private(set) var pinQuestions: [String: Int] = [:]

        override func getProfiles() throws -> [Profile] {
            listReads += 1
            return try super.getProfiles()
        }

        override func hasPin(id: String) -> Bool {
            pinQuestions[id, default: 0] += 1
            return super.hasPin(id: id)
        }

        func resetCounts() {
            listReads = 0
            pinQuestions = [:]
        }
    }

    @MainActor
    func testEachProfileLoadReadsTheListAndAsksEachPinOnce() async throws {
        let profiles = ["First", "Second"].map { Profile(id: UUID().uuidString, name: $0) }
        fixtureProfileIDs = profiles.map(\.id)
        fixtureProfileIDs.forEach(ProfileManagerTestDefaults.seedIsolatedProfileScope)
        try JSONEncoder().encode(profiles.map(StoredProfile.init(from:)))
            .write(to: tempDir.appendingPathComponent("nuvio-profiles.json"))
        let manager = try CountingProfileManager(baseDir: tempDir.path)
        try manager.switchProfile(id: profiles[1].id)
        let askedOnce = [profiles[0].id: 1, profiles[1].id: 1]

        let viewModel = ProfileViewModel(profileManager: manager)
        XCTAssertEqual(viewModel.profiles.map(\.id), profiles.map(\.id))
        XCTAssertEqual(viewModel.activeProfile?.id, profiles[1].id)
        XCTAssertEqual(manager.listReads, 1)
        XCTAssertEqual(manager.pinQuestions, askedOnce)

        // A rename through the manager is what another writer does: the model hears of it by the notification.
        try manager.updateProfileName(id: profiles[1].id, name: "Renamed")
        manager.resetCounts()
        let reloaded = expectation(description: "active profile reloaded")
        let observer = viewModel.$activeProfile.dropFirst().first().sink { _ in reloaded.fulfill() }
        await fulfillment(of: [reloaded], timeout: 5)
        observer.cancel()
        XCTAssertEqual(viewModel.profiles.map(\.name), ["First", "Renamed"])
        XCTAssertEqual(viewModel.activeProfile?.name, "Renamed")
        XCTAssertEqual(manager.listReads, 1)
        XCTAssertEqual(manager.pinQuestions, askedOnce)
    }

    @MainActor
    func testProfileViewModelCanAddProfileAndErrorHandling() throws {
        let profiles = (1...6).map { Profile(id: UUID().uuidString, name: "User \($0)") }
        fixtureProfileIDs = profiles.map(\.id)
        ProfileManagerTestDefaults.seedIsolatedProfileScope(profiles[0].id)
        let data = try JSONEncoder().encode(profiles.map(StoredProfile.init(from:)))
        try data.write(to: tempDir.appendingPathComponent("nuvio-profiles.json"))
        let manager = try ProfileManager(baseDir: tempDir.path)

        let viewModel = ProfileViewModel(profileManager: manager)
        XCTAssertEqual(viewModel.profiles.count, 6)
        XCTAssertFalse(viewModel.canAddProfile, "canAddProfile should be false when at limit")

        viewModel.createProfile(name: "Overflow", pin: nil)
        XCTAssertEqual(viewModel.profileCreationError, "You've reached the maximum of 6 profiles. Remove one to create another.")

        // Delete one profile to free up a slot
        let profileToDelete = try XCTUnwrap(profiles.first)
        XCTAssertTrue(viewModel.profiles.contains(where: { $0.id == profileToDelete.id }))
        try manager.deleteProfile(id: profileToDelete.id)
        viewModel.loadProfiles()
        XCTAssertFalse(viewModel.profiles.contains(where: { $0.id == profileToDelete.id }))
        XCTAssertTrue(viewModel.canAddProfile, "canAddProfile should be true after deleting a profile")
    }
}

final class ProfilePinFailureMessageTests: XCTestCase {
    private var tempDir: URL!
    private var originalProfiles: Any?
    private var profileContextSnapshot: ProfileTestContextSnapshot!
    private let profile = Profile(id: UUID().uuidString, name: "Locked", isPinProtected: true)

    override func setUpWithError() throws {
        try super.setUpWithError()
        originalProfiles = UserDefaults.standard.object(forKey: "nuvio.profiles")
        profileContextSnapshot = ProfileTestContextSnapshot()
        ProfileManagerTestDefaults.seedIsolatedProfileScope(profile.id)
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("profile-pin-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try JSONEncoder().encode([StoredProfile(from: profile)])
            .write(to: tempDir.appendingPathComponent("nuvio-profiles.json"))
    }

    override func tearDownWithError() throws {
        L10n.reload(languageTag: nil)
        profileContextSnapshot.restore()
        ProfileManagerTestDefaults.cleanIsolatedProfileScopes([profile.id])
        try? FileManager.default.removeItem(at: tempDir)
        ProfileManagerTestDefaults.restoreProfiles(originalProfiles)
        try super.tearDownWithError()
    }

    func testAccountAnswerKeepsTheLockoutAndItsWait() throws {
        XCTAssertEqual(try check(#"{"unlocked":false,"retry_after_seconds":42}"#), .locked(retryAfterSeconds: 42))
        XCTAssertEqual(try check(#"{"unlocked":false,"retry_after_seconds":0}"#), .incorrect)
        XCTAssertEqual(try check(#"{"unlocked":true,"retry_after_seconds":0}"#), .unlocked)
    }

    @MainActor
    func testPickerNamesTheCauseOfAPinFailureInTheAppLanguage() async throws {
        let messages = [
            "en": ("Profile is locked. Try again in 42s.", "Incorrect PIN.",
                   "Verify your network connection and try again."),
            "fr": ("Profil verrouillé. Réessayez dans 42s.", "PIN incorrect.",
                   "Vérifiez votre connexion réseau et réessayez.")
        ]
        for (language, expected) in messages {
            L10n.reload(languageTag: language)
            let locked = try await pinError { .locked(retryAfterSeconds: 42) }
            XCTAssertEqual(locked, expected.0)
            let incorrect = try await pinError { .incorrect }
            XCTAssertEqual(incorrect, expected.1)
            let unreachable = try await pinError { throw URLError(.notConnectedToInternet) }
            XCTAssertEqual(unreachable, expected.2)
            let withoutVerifier = try await pinError(verifier: nil)
            XCTAssertEqual(withoutVerifier, expected.2)
        }
    }

    @MainActor
    func testPickerAsksForThePinInTheAppLanguage() throws {
        let prompts = [
            "en": ("Enter your PIN to access Locked.", "Enter the 4-digit PIN to continue."),
            "fr": ("Saisissez votre code PIN pour accéder à Locked.", "Saisissez le code PIN à 4 chiffres pour continuer.")
        ]
        for (language, expected) in prompts {
            L10n.reload(languageTag: language)
            let viewModel = ProfileViewModel(profileManager: try ProfileManager(baseDir: tempDir.path))
            XCTAssertEqual(ProfilePinView(viewModel: viewModel).instructions, expected.1)
            viewModel.requestSwitch(to: profile)
            XCTAssertEqual(ProfilePinView(viewModel: viewModel).instructions, expected.0)
        }
    }

    private func check(_ json: String) throws -> ProfilePinCheck {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(RemoteProfilePinVerification.self, from: Data(json.utf8)).check
    }

    /// The message the picker shows once `verifier` has answered.
    @MainActor
    private func pinError(verifier: (() async throws -> ProfilePinCheck)?) async throws -> String? {
        let viewModel = ProfileViewModel(profileManager: try ProfileManager(baseDir: tempDir.path))
        if let verifier {
            viewModel.configureRemotePinVerifier { _, _ in try await verifier() }
        }
        viewModel.requestSwitch(to: profile)
        viewModel.verifyAndSwitch(pin: "1234")
        for _ in 0..<1_000 where viewModel.isLoading { await Task.yield() }
        return viewModel.pinError
    }
}

final class ProfileBackgroundTests: XCTestCase {
    private var tempDir: URL!
    private var originalProfiles: Any?
    private var profileContextSnapshot: ProfileTestContextSnapshot!
    private var fixtureProfileIDs: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        originalProfiles = UserDefaults.standard.object(forKey: "nuvio.profiles")
        profileContextSnapshot = ProfileTestContextSnapshot()
        fixtureProfileIDs = []
        ProfileManagerTestDefaults.seedEmptyProfiles()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("profile-bg-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        profileContextSnapshot.restore()
        ProfileManagerTestDefaults.cleanIsolatedProfileScopes(fixtureProfileIDs)
        try? FileManager.default.removeItem(at: tempDir)
        ProfileManagerTestDefaults.restoreProfiles(originalProfiles)
        try super.tearDownWithError()
    }

    func testProfileBackgroundFieldsOnProfileAndStoredProfile() throws {
        let profile = Profile(
            id: "test-bg-1",
            name: "Alice",
            isPinProtected: false,
            isAdmin: true,
            avatarId: "avatar-1",
            usesPrimaryAddons: false,
            usesPrimaryPlugins: false,
            profileBackgroundId: "teal_horizon",
            profileBackgroundUrl: "https://example.com/custom.gif"
        )

        XCTAssertEqual(profile.profileBackgroundId, "teal_horizon")
        XCTAssertEqual(profile.profileBackgroundUrl, "https://example.com/custom.gif")

        let stored = StoredProfile(from: profile)
        XCTAssertEqual(stored.profileBackgroundId, "teal_horizon")
        XCTAssertEqual(stored.profileBackgroundUrl, "https://example.com/custom.gif")

        let encoded = try JSONEncoder().encode(stored)
        let decoded = try JSONDecoder().decode(StoredProfile.self, from: encoded)

        XCTAssertEqual(decoded.profileBackgroundId, "teal_horizon")
        XCTAssertEqual(decoded.profileBackgroundUrl, "https://example.com/custom.gif")

        let restoredProfile = decoded.toProfile()
        XCTAssertEqual(restoredProfile.profileBackgroundId, "teal_horizon")
        XCTAssertEqual(restoredProfile.profileBackgroundUrl, "https://example.com/custom.gif")
    }

    func testProfileManagerCreateAndUpdateProfileBackground() throws {
        let manager = try ProfileManager(baseDir: tempDir.path)

        let input = CreateProfileInput(
            name: "Bob",
            profileType: .adult,
            avatarId: "avatar-2",
            pin: nil,
            profileBackgroundId: "open_road",
            profileBackgroundUrl: nil
        )
        let profile = try manager.createProfile(input: input)
        XCTAssertEqual(profile.profileBackgroundId, "open_road")
        XCTAssertNil(profile.profileBackgroundUrl)

        // Update with whitespace that must be trimmed
        try manager.updateProfileBackground(
            id: profile.id,
            backgroundId: "  sunlit_coast  ",
            backgroundUrl: "  https://cdn.example.com/art.gif  "
        )

        let reloadedProfiles = try manager.getProfiles()
        let reloaded = try XCTUnwrap(reloadedProfiles.first(where: { $0.id == profile.id }))
        XCTAssertEqual(reloaded.profileBackgroundId, "sunlit_coast")
        XCTAssertEqual(reloaded.profileBackgroundUrl, "https://cdn.example.com/art.gif")

        // Clear background with empty whitespace
        try manager.updateProfileBackground(
            id: profile.id,
            backgroundId: "   ",
            backgroundUrl: nil
        )

        let clearedProfiles = try manager.getProfiles()
        let cleared = try XCTUnwrap(clearedProfiles.first(where: { $0.id == profile.id }))
        XCTAssertNil(cleared.profileBackgroundId)
        XCTAssertNil(cleared.profileBackgroundUrl)
    }

    @MainActor
    func testProfileViewModelUpdateProfileBackground() throws {
        let profile = Profile(id: UUID().uuidString, name: "Charlie")
        fixtureProfileIDs = [profile.id]
        ProfileManagerTestDefaults.seedIsolatedProfileScope(profile.id)
        let data = try JSONEncoder().encode([StoredProfile(from: profile)])
        try data.write(to: tempDir.appendingPathComponent("nuvio-profiles.json"))
        let manager = try ProfileManager(baseDir: tempDir.path)

        let viewModel = ProfileViewModel(profileManager: manager)
        let loadedProfile = try XCTUnwrap(viewModel.profiles.first(where: { $0.id == profile.id }))
        XCTAssertNil(loadedProfile.profileBackgroundId)

        viewModel.updateProfileBackground(id: profile.id, backgroundId: "neon_pulse", backgroundUrl: nil)
        let updatedProfile = try XCTUnwrap(viewModel.profiles.first(where: { $0.id == profile.id }))
        XCTAssertEqual(updatedProfile.profileBackgroundId, "neon_pulse")
        XCTAssertNil(updatedProfile.profileBackgroundUrl)
    }

    @MainActor
    func testProfileBackgroundCatalogStorePresetsAndResolution() {
        let defaultIds = ProfileBackgroundCatalogStore.defaultPresets.map(\.id)
        XCTAssertTrue(defaultIds.contains("open_road"))
        XCTAssertTrue(defaultIds.contains("sunlit_coast"))
        XCTAssertTrue(defaultIds.contains("teal_horizon"))
        XCTAssertTrue(defaultIds.contains("neon_pulse"))
        XCTAssertTrue(defaultIds.contains("midnight_nebula"))

        let store = ProfileBackgroundCatalogStore.shared
        let item = store.item(for: "open_road")
        XCTAssertNotNil(item)
        XCTAssertEqual(item?.displayName, "Open Road")

        // Custom URL resolution
        let customResolved = store.effectiveBackgroundURL(
            backgroundUrl: "https://example.com/test.gif",
            backgroundId: nil
        )
        XCTAssertEqual(customResolved?.absoluteString, "https://example.com/test.gif")

        // Preset ID resolution
        let presetResolved = store.effectiveBackgroundURL(
            backgroundUrl: nil,
            backgroundId: "open_road"
        )
        XCTAssertNotNil(presetResolved)
        XCTAssertTrue(presetResolved?.absoluteString.contains("open_road") == true)

        // Empty returns nil
        XCTAssertNil(store.effectiveBackgroundURL(backgroundUrl: nil, backgroundId: nil))
        XCTAssertNil(store.effectiveBackgroundURL(backgroundUrl: "   ", backgroundId: "  "))
    }

    func testRemoteProfileBackgroundDecoding() throws {
        let json = """
        {
            "profileIndex": 1,
            "name": "Remote User",
            "avatarId": "avatar-remote",
            "profileBackgroundId": "midnight_nebula",
            "profileBackgroundUrl": "https://example.com/backdrop.gif",
            "usesPrimaryAddons": false,
            "usesPrimaryPlugins": false
        }
        """.data(using: .utf8)!

        let remote = try JSONDecoder().decode(RemoteProfile.self, from: json)
        XCTAssertEqual(remote.profileBackgroundId, "midnight_nebula")
        XCTAssertEqual(remote.profileBackgroundUrl, "https://example.com/backdrop.gif")
    }
}
