import XCTest
@testable import NuvioTV

/// Without a Nuvio account the first profile is `guest` and the next one is `1`, an id the
/// primary profile's Trakt login is also filed under.
final class TraktPrimaryLoginIsolationTests: XCTestCase {
    private let primaryID = "trakt-primary-\(UUID().uuidString)"
    private let secondaryID = "1"
    private var primary: UserDefaults { ProfileSettings.store(for: primaryID) }
    private var secondary: UserDefaults { ProfileSettings.store(for: secondaryID) }
    private var previousKeychain: TraktKeychainStorage!
    private var previousProfileID: String?
    private var previousIsPrimary = false
    private var previousWatchedProfileID: String?

    override func setUp() {
        super.setUp()
        previousProfileID = ProfileSettings.activeProfileID
        previousIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        previousWatchedProfileID = WatchedStore.activeProfileId
        previousKeychain = TraktKeychainStorage.shared
        TraktKeychainStorage.shared = TraktKeychainStorage(keychain: InMemoryProviderCredentialKeychain())
        TraktStubURLProtocol.reset()
        eraseProfiles()
        activate(primaryID, isPrimary: true)
        signIn("primary-token", in: primary)
    }

    override func tearDown() {
        eraseProfiles()
        TraktStubURLProtocol.reset()
        TraktKeychainStorage.shared = previousKeychain
        WatchedStore.setActiveProfile(previousWatchedProfileID)
        if let previousProfileID {
            ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousIsPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        super.tearDown()
    }

    func testNewProfileSendsNothingToThePrimaryProfilesTrakt() async {
        ProfileSettings.seedNewProfile(secondaryID)
        activate(secondaryID, isPrimary: false)

        let tokens = await tokensSentByPlayback(in: secondary, profileID: secondaryID)

        XCTAssertEqual(tokens, [])
        XCTAssertFalse(RemoteTrackingState.shouldMirrorWatchedHistoryToTrakt(in: secondary))
        XCTAssertEqual(TraktKeychainStorage.shared.session(for: primaryID)?.accessToken, "primary-token")
    }

    func testProfileThatAlreadyTookThePrimaryLoginIsSignedOutOfIt() async throws {
        let login = try XCTUnwrap(TraktKeychainStorage.shared.session(for: primaryID))
        ProfileSettings.seedNewProfile(secondaryID)
        TraktKeychainStorage.shared.saveSession(login, for: secondaryID)
        TraktSettingsStore.markWatchProgressSourceChosenByUser(in: secondary)

        activate(secondaryID, isPrimary: false)
        let secondaryTokens = await tokensSentByPlayback(in: secondary, profileID: secondaryID)
        activate(primaryID, isPrimary: true)
        let primaryTokens = await tokensSentByPlayback(in: primary, profileID: primaryID)

        XCTAssertEqual(secondaryTokens, [])
        XCTAssertEqual(primaryTokens, ["Bearer primary-token"])
        XCTAssertTrue(TraktSettingsStore.watchProgressSourceChosenByUser(in: secondary))
    }

    /// Logins had no binding before 3.4. The first profile's, saved since, is also in this profile's Keychain item.
    func testALoginOlderThanTheBindingIsKept() async throws {
        let primaryLogin = try XCTUnwrap(TraktKeychainStorage.shared.session(for: primaryID))
        ProfileSettings.seedNewProfile(secondaryID)
        signIn("own-token", in: secondary)
        secondary.removeObject(forKey: "nuvio.tv.trakt.auth.accountBindingID")
        TraktKeychainStorage.shared.saveSession(primaryLogin, for: secondaryID)

        activate(secondaryID, isPrimary: false)
        let tokens = await tokensSentByPlayback(in: secondary, profileID: secondaryID)

        XCTAssertEqual(tokens, ["Bearer own-token"])
    }

    private func activate(_ id: String, isPrimary: Bool) {
        ProfileSettings.setActiveProfile(id, isPrimary: isPrimary)
        WatchedStore.setActiveProfile(id)
    }

    private func signIn(_ token: String, in store: UserDefaults) {
        TraktConfig.setClientID("client-id", in: store)
        let response = TraktTokenResponse(
            accessToken: token, tokenType: "Bearer", expiresIn: 7_776_000,
            refreshToken: "refresh-\(token)", createdAt: Int(Date().timeIntervalSince1970)
        )
        TraktAuthStore.saveToken(response, clientID: "client-id", store: store, isNewLogin: true)
        TraktAuthStore.saveUser(username: token, slug: token, store: store)
    }

    private func tokensSentByPlayback(in store: UserDefaults, profileID: String) async -> [String] {
        var tokens: [String] = []
        TraktStubURLProtocol.responder = { request in
            tokens.append(request.value(forHTTPHeaderField: "Authorization") ?? "none")
            return (201, Data("{}".utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TraktStubURLProtocol.self]
        _ = await TraktProgressService.reportPlayback(
            meta: NuvioMeta(id: "tt1234567", name: "Movie", type: "movie"),
            position: 50, duration: 100, season: nil, episode: nil, action: .start,
            store: store, sourceOverride: .trakt, profileId: profileID,
            session: URLSession(configuration: configuration)
        )
        return tokens
    }

    private func eraseProfiles() {
        for id in [primaryID, secondaryID, "default"] {
            TraktKeychainStorage.shared.removeSession(for: id)
            TraktKeychainStorage.shared.setClientID(nil, for: id)
        }
        for id in [primaryID, secondaryID] {
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(id)")
        }
        UserDefaults.standard.removeObject(forKey: SettingsKey.traktClientID)
    }
}
