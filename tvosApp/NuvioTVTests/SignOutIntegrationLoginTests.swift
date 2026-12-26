import XCTest
@testable import NuvioTV

/// Sign-out runs `ProfileSettings.eraseAll`, which must not leave integration
/// logins in the Keychain: profile ids are reused by the next account, and the
/// Trakt fallback scopes would otherwise restore the previous user's session.
final class SignOutIntegrationLoginTests: XCTestCase {
    private var profileID = ""
    private var previousSettingsProfileID: String?
    private var previousSettingsProfileIsPrimary = false
    private var previousAniListStorage: AniListTokenStorage!
    private var previousMALStorage: MALLoginStorage!

    override func setUp() {
        super.setUp()
        previousSettingsProfileID = ProfileSettings.activeProfileID
        previousSettingsProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        previousAniListStorage = AniListAccount.storage
        AniListAccount.storage = AniListMemoryTokenStorage()
        // The simulator test host has no usable Keychain for these logins.
        previousMALStorage = MALKeychain.storage
        MALKeychain.storage = MALMemoryLoginStorage()
        profileID = "signout-logins-\(UUID().uuidString)"
    }

    override func tearDown() {
        TraktKeychainStorage.shared.removeSession(for: profileID)
        MALKeychain.remove(for: profileID)
        AniListAccount.storage = previousAniListStorage
        MALKeychain.storage = previousMALStorage
        if let previousSettingsProfileID {
            ProfileSettings.setActiveProfile(
                previousSettingsProfileID,
                isPrimary: previousSettingsProfileIsPrimary
            )
        } else {
            ProfileSettings.clearActiveProfile()
        }
        forgetClearedProviderCredentials(profileScope: "default")
        super.tearDown()
    }

    func testEraseAllRemovesTraktSession() throws {
        let session = TraktStoredSession(
            accessToken: "trakt-access",
            refreshToken: "trakt-refresh",
            username: "previous-user"
        )
        guard TraktKeychainStorage.shared.saveSession(session, for: profileID) else {
            throw XCTSkip("The test host cannot seed a durable Trakt Keychain item.")
        }
        XCTAssertNotNil(TraktKeychainStorage.shared.session(for: profileID))

        ProfileSettings.eraseAll(profileIds: [profileID])

        XCTAssertNil(TraktKeychainStorage.shared.session(for: profileID))
    }

    func testEraseAllRemovesAniListLogin() {
        let login = AniListAccount.Login(token: "anilist-token", viewerID: 1, viewerName: "previous-user", savedAt: Date())
        AniListAccount.storage.save(login, for: profileID)
        AniListAccount.storage.save(login, for: "default")

        ProfileSettings.eraseAll(profileIds: [profileID])

        XCTAssertNil(AniListAccount.storage.login(for: profileID))
        XCTAssertNil(AniListAccount.storage.login(for: "default"))
    }

    func testEraseAllRemovesMALLogin() {
        let login = MALAccount.Login(
            accessToken: "mal-access",
            refreshToken: "mal-refresh",
            expiresAt: Date().addingTimeInterval(3600),
            userName: "previous-user",
            clientID: "client"
        )
        MALKeychain.save(login, for: profileID)
        MALKeychain.save(login, for: "default")
        XCTAssertNotNil(MALKeychain.login(for: profileID))

        ProfileSettings.eraseAll(profileIds: [profileID])

        XCTAssertNil(MALKeychain.login(for: profileID))
        XCTAssertNil(MALKeychain.login(for: "default"))
    }

    /// The For You rows of Home are a file, so removing the settings suite does not take them.
    func testEraseAllRemovesForYouRows() {
        let store = ProfileSettings.store(for: profileID)
        let rows = AIHomeCatalogCache(rows: [], builtAt: Date(), historyCount: 0, provider: "Gemini")
        AIHomeCatalogs.saveCache(rows, in: store)
        XCTAssertNotNil(AIHomeCatalogs.loadCache(in: store))

        ProfileSettings.eraseAll(profileIds: [profileID])

        XCTAssertNil(AIHomeCatalogs.loadCache(in: store))
    }
}

/// Clearing a provider credential leaves a marker in `UserDefaults.standard`, and a marked key
/// reads as nil until a new value reaches the Keychain, which the unsigned test host refuses
/// (errSecMissingEntitlement). The marker outlives the test and the run, so after a sign-out
/// every test that seeds a key in a suite of its own, all in the "default" scope, read nil.
func forgetClearedProviderCredentials(profileScope: String) {
    for key in ProviderCredentialStore.keys {
        let account = "\(profileScope):\(key)"
        UserDefaults.standard.removeObject(forKey: "nuvio.tv.security.providerCredentialDeletionPending.\(account)")
        UserDefaults.standard.removeObject(forKey: "nuvio.tv.security.providerCredentialExplicitlyCleared.\(account)")
    }
}
