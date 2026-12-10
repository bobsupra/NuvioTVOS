import XCTest
@testable import NuvioTV

/// Trakt dropped the client secret on 1-Oct-2026 (PR trakt/trakt-api#974): every
/// `/oauth` body now treats `client_secret` as optional/deprecated and secret-less
/// (PKCE-only) apps run the classic device flow by simply omitting it. These tests
/// lock that behavior so a PKCE-only Client ID (no secret) connects, while an app
/// that still has a legacy secret keeps sending it. OAuth now targets auth.trakt.tv.
final class TraktPkceAuthTests: XCTestCase {
    private var suiteName = ""
    private var profileID = ""
    private var store: UserDefaults!
    private var previousSettingsProfileID: String?
    private var previousSettingsProfileIsPrimary = false
    private var previousWatchedProfileID: String?

    override func setUp() {
        super.setUp()
        previousSettingsProfileID = ProfileSettings.activeProfileID
        previousSettingsProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        previousWatchedProfileID = WatchedStore.activeProfileId
        profileID = "trakt-pkce-\(UUID().uuidString)"
        suiteName = "nuvio.tv.profile.settings.\(profileID)"
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        WatchedStore.eraseProfile(profileID)
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        WatchedStore.setActiveProfile(profileID)
        store = ProfileSettings.current
        TraktStubURLProtocol.reset()
    }

    override func tearDown() {
        TraktStubURLProtocol.reset()
        WatchedStore.eraseProfile(profileID)
        if let previousWatchedProfileID {
            WatchedStore.setActiveProfile(previousWatchedProfileID)
        } else {
            WatchedStore.setActiveProfile(nil)
        }
        if let previousSettingsProfileID {
            ProfileSettings.setActiveProfile(
                previousSettingsProfileID,
                isPrimary: previousSettingsProfileIsPrimary
            )
        } else {
            ProfileSettings.clearActiveProfile()
        }
        TraktKeychainStorage.shared.removeSession(for: profileID)
        TraktKeychainStorage.shared.setClientID(nil, for: profileID)
        TraktKeychainStorage.shared.setClientSecret(nil, for: profileID)
        TraktKeychainStorage.shared.setRedirectURI(nil, for: profileID)
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // MARK: - isConfigured

    func testIsConfiguredRequiresOnlyClientID() {
        store.set("YcBz-test-id", forKey: SettingsKey.traktClientID)
        // No client secret set — a PKCE-only app must still count as configured.
        XCTAssertTrue(TraktConfig.isConfigured(in: store))
    }

    func testIsConfiguredFalseWithoutClientID() {
        store.set("some-secret", forKey: SettingsKey.traktClientSecret)
        XCTAssertFalse(TraktConfig.isConfigured(in: store), "client_id is still required")
    }

    // MARK: - Redirect URI compatibility

    func testResolvingNewProfileDefaultDoesNotWriteUntilCommitted() {
        XCTAssertEqual(TraktConfig.redirectURI(in: store), TraktConfig.defaultRedirectURI)
        XCTAssertNil(store.object(forKey: SettingsKey.traktRedirectURI))
    }

    func testExistingProfileWithoutRedirectSettingKeepsLegacyURI() {
        store.set("legacy-id", forKey: SettingsKey.traktClientID)

        XCTAssertEqual(TraktConfig.redirectURI(in: store), TraktConfig.legacyRedirectURI)
        XCTAssertEqual(TraktConfig.initializeRedirectURI(in: store), TraktConfig.legacyRedirectURI)
        XCTAssertEqual(store.string(forKey: SettingsKey.traktRedirectURI), TraktConfig.legacyRedirectURI)
    }

    func testNewProfilePinsLocalhostBeforeClientIDIsSaved() {
        XCTAssertEqual(TraktConfig.initializeRedirectURI(in: store), TraktConfig.defaultRedirectURI)
        store.set("new-id", forKey: SettingsKey.traktClientID)

        XCTAssertEqual(TraktConfig.redirectURI(in: store), TraktConfig.defaultRedirectURI)
    }

    func testBlankRedirectCommitKeepsPinnedLocalhostAfterClientIDIsSaved() {
        TraktConfig.initializeRedirectURI(in: store)
        store.set("new-id", forKey: SettingsKey.traktClientID)

        XCTAssertEqual(TraktConfig.setRedirectURI(" \n\t", in: store), TraktConfig.defaultRedirectURI)
        XCTAssertEqual(TraktConfig.redirectURI(in: store), TraktConfig.defaultRedirectURI)
    }

    func testRedirectURIStoresCustomAndLegacyValuesAfterTrimming() {
        let customURI = "https://example.test/trakt/callback"
        XCTAssertEqual(
            TraktConfig.setRedirectURI(" \n\(customURI) \t", in: store),
            customURI
        )
        XCTAssertEqual(TraktConfig.redirectURI(in: store), customURI)
        XCTAssertEqual(TraktConfig.setRedirectURI("  \n", in: store), customURI)

        XCTAssertEqual(
            TraktConfig.setRedirectURI(" \(TraktConfig.legacyRedirectURI) \n", in: store),
            TraktConfig.legacyRedirectURI
        )
        XCTAssertEqual(TraktConfig.redirectURI(in: store), TraktConfig.legacyRedirectURI)
        XCTAssertEqual(TraktConfig.setRedirectURI("", in: store), TraktConfig.legacyRedirectURI)
    }

    // MARK: - Device token exchange

    func testStartingDeviceAuthPinsLegacyURIForExistingClientID() async throws {
        store.set("legacy-id", forKey: SettingsKey.traktClientID)
        TraktStubURLProtocol.responder = { _ in
            (200, Data("""
                {"device_code":"DEVICE","user_code":"USER","verification_url":"https://trakt.tv/activate","expires_in":600,"interval":5}
                """.utf8))
        }

        _ = try await TraktAuthService(session: stubbedSession(), store: store).startDeviceAuth()

        XCTAssertEqual(store.string(forKey: SettingsKey.traktRedirectURI), TraktConfig.legacyRedirectURI)
    }

    func testDeviceTokenExchangeOmitsClientSecretForSecretlessApp() async throws {
        store.set("YcBz-test-id", forKey: SettingsKey.traktClientID)
        seedActiveDeviceFlow(clientID: "YcBz-test-id")
        stubTokenSuccess()

        let service = TraktAuthService(session: stubbedSession(), store: store)
        let result = await service.pollDeviceToken()

        let tokenReq = try requireRequest(suffix: "oauth/device/token")
        XCTAssertEqual(tokenReq.url.host, "auth.trakt.tv", "OAuth must use the auth host")
        let body = try json(tokenReq.body)
        XCTAssertEqual(body["code"] as? String, "DEVCODE")
        XCTAssertEqual(body["client_id"] as? String, "YcBz-test-id")
        XCTAssertNil(body["client_secret"], "a secret-less app must NOT send client_secret")
        XCTAssertNil(body["redirect_uri"], "device exchange does not use a redirect URI")
        guard case .approved = result else {
            return XCTFail("expected .approved, got \(result)")
        }
    }

    func testDeviceTokenExchangeStillSendsLegacySecretWhenConfigured() async throws {
        store.set("legacy-id", forKey: SettingsKey.traktClientID)
        store.set("legacy-secret", forKey: SettingsKey.traktClientSecret)
        seedActiveDeviceFlow(clientID: "legacy-id")
        stubTokenSuccess()

        let service = TraktAuthService(session: stubbedSession(), store: store)
        _ = await service.pollDeviceToken()

        let tokenReq = try requireRequest(suffix: "oauth/device/token")
        let body = try json(tokenReq.body)
        XCTAssertEqual(body["client_secret"] as? String, "legacy-secret",
                       "an app that still has a secret keeps sending it")
    }

    // MARK: - Refresh

    func testApprovalAfterDeviceFlowWasClearedDoesNotAuthenticate() async throws {
        let store = try XCTUnwrap(self.store)
        store.set("cancel-test-id", forKey: SettingsKey.traktClientID)
        seedActiveDeviceFlow(clientID: "cancel-test-id")
        TraktStubURLProtocol.responder = { _ in
            TraktAuthStore.clearDeviceFlow(store: store)
            return (200, Data("""
                {"access_token":"late-access","token_type":"Bearer","expires_in":3600,"refresh_token":"late-refresh","created_at":2}
                """.utf8))
        }

        let result = await TraktAuthService(session: stubbedSession(), store: store).pollDeviceToken()

        guard case .failed = result else { return XCTFail("Expected obsolete approval to be rejected") }
        XCTAssertNil(TraktAuthStore.state(in: store).accessToken)
        XCTAssertFalse(TraktAuthStore.isAuthenticated(in: store))
    }

    func testLatePollResponsesCannotClearOrSlowDownReplacementFlow() async throws {
        let store = try XCTUnwrap(self.store)
        store.set("replacement-test-id", forKey: SettingsKey.traktClientID)
        for status in [400, 409, 410, 418, 429] {
            seedActiveDeviceFlow(clientID: "replacement-test-id")
            TraktStubURLProtocol.responder = { _ in
                TraktAuthStore.saveDeviceFlow(
                    TraktDeviceCodeResponse(deviceCode: "NEWCODE", userCode: "NEWUSER",
                                            verificationURL: "https://trakt.tv/activate",
                                            expiresIn: 600, interval: 7),
                    clientID: "replacement-test-id", store: store
                )
                return (status, Data("{}".utf8))
            }

            let result = await TraktAuthService(session: stubbedSession(), store: store).pollDeviceToken()

            guard case .failed = result else { return XCTFail("Expected obsolete status \(status) to be rejected") }
            let state = TraktAuthStore.state(in: store)
            XCTAssertEqual(state.deviceCode, "NEWCODE", "status \(status)")
            XCTAssertEqual(state.userCode, "NEWUSER")
            XCTAssertEqual(state.pollInterval, 7)
            XCTAssertNil(state.accessToken)
        }
    }

    func testAlreadyCancelledPollDoesNotStartTokenRequest() async throws {
        store.set("cancel-test-id", forKey: SettingsKey.traktClientID)
        seedActiveDeviceFlow(clientID: "cancel-test-id")
        stubTokenSuccess()
        let service = TraktAuthService(session: stubbedSession(), store: store)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await service.pollDeviceToken()
        }

        let result = await task.value

        guard case .failed = result else { return XCTFail("Expected cancelled polling to stop") }
        XCTAssertTrue(TraktStubURLProtocol.captured.isEmpty)
        XCTAssertNil(TraktAuthStore.state(in: store).accessToken)
    }

    func testRefreshOmitsClientSecretForSecretlessApp() async throws {
        store.set("YcBz-test-id", forKey: SettingsKey.traktClientID)
        TraktConfig.setRedirectURI(TraktConfig.defaultRedirectURI, in: store)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "old-access",
                tokenType: "Bearer",
                expiresIn: 7_776_000,
                refreshToken: "old-refresh",
                createdAt: 1
            ),
            clientID: "YcBz-test-id",
            store: store
        )
        store.set(true, forKey: SettingsKey.traktConnected)
        stubTokenSuccess()

        let service = TraktAuthService(session: stubbedSession(), store: store)
        let ok = await service.refreshTokenIfNeeded(force: true)

        XCTAssertTrue(ok)
        let refreshReq = try requireRequest(suffix: "oauth/token")
        XCTAssertEqual(refreshReq.url.host, "auth.trakt.tv")
        let body = try json(refreshReq.body)
        XCTAssertNil(body["client_secret"], "a secret-less app must NOT send client_secret on refresh")
        XCTAssertEqual(body["refresh_token"] as? String, "old-refresh")
        XCTAssertEqual(body["client_id"] as? String, "YcBz-test-id")
        XCTAssertEqual(body["grant_type"] as? String, "refresh_token")
        XCTAssertEqual(body["redirect_uri"] as? String, "http://localhost:5173/callback")
    }

    func testEditingRedirectURIDoesNotSignOut() {
        seedConnectedSession(clientID: "edit-uri-id")

        TraktConfig.setRedirectURI("https://example.test/callback", in: store)

        XCTAssertTrue(TraktAuthStore.isAuthenticated(in: store))
        XCTAssertEqual(TraktAuthStore.state(in: store).refreshToken, "old-refresh")
    }

    func testStaleUnauthorizedRefreshAfterRedirectURIChangeDoesNotClearAuth() async throws {
        seedConnectedSession(clientID: "stale-uri-id")
        TraktConfig.setRedirectURI(TraktConfig.defaultRedirectURI, in: store)
        let store = try XCTUnwrap(self.store)
        TraktStubURLProtocol.responder = { _ in
            TraktConfig.setRedirectURI("https://example.test/new-callback", in: store)
            return (401, Data("{}".utf8))
        }

        let ok = await TraktAuthService(session: stubbedSession(), store: store).refreshTokenIfNeeded(force: true)

        XCTAssertFalse(ok)
        XCTAssertTrue(TraktAuthStore.isAuthenticated(in: store))
        XCTAssertEqual(TraktAuthStore.state(in: store).refreshToken, "old-refresh")
        let request = try requireRequest(suffix: "oauth/token")
        XCTAssertEqual(try json(request.body)["redirect_uri"] as? String, TraktConfig.defaultRedirectURI)
    }

    func testRefreshSuccessAfterRedirectURIChangeSavesRotatedToken() async throws {
        seedConnectedSession(clientID: "rotated-uri-id")
        TraktConfig.setRedirectURI(TraktConfig.defaultRedirectURI, in: store)
        let store = try XCTUnwrap(self.store)
        TraktStubURLProtocol.responder = { _ in
            TraktConfig.setRedirectURI("https://example.test/new-callback", in: store)
            return (200, Data("""
                {"access_token":"rotated-access","token_type":"Bearer","expires_in":7776000,"refresh_token":"rotated-refresh","created_at":2}
                """.utf8))
        }

        let ok = await TraktAuthService(session: stubbedSession(), store: store).refreshTokenIfNeeded(force: true)

        XCTAssertTrue(ok)
        XCTAssertEqual(TraktAuthStore.state(in: store).refreshToken, "rotated-refresh")
        XCTAssertEqual(TraktAuthStore.state(in: store).accessToken, "rotated-access")
        XCTAssertEqual(TraktConfig.redirectURI(in: store), "https://example.test/new-callback")
    }

    func testRejectedTokenIsRefreshedAndTheRequestRetried() async throws {
        store.set("rejected-token-id", forKey: SettingsKey.traktClientID)
        TraktConfig.setRedirectURI(TraktConfig.defaultRedirectURI, in: store)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "old-access",
                tokenType: "Bearer",
                expiresIn: 7_776_000,
                refreshToken: "old-refresh",
                createdAt: Int(Date().timeIntervalSince1970)
            ),
            clientID: "rejected-token-id",
            store: store
        )
        TraktStubURLProtocol.responder = { request in
            if request.url?.path.hasSuffix("oauth/token") == true {
                return (200, Data("""
                    {"access_token":"new-access","token_type":"Bearer","expires_in":7776000,"refresh_token":"new-refresh","created_at":\(Int(Date().timeIntervalSince1970))}
                    """.utf8))
            }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer new-access" else {
                return (401, Data("{}".utf8))
            }
            return (200, Data(#"{"user":{"username":"user","ids":{"slug":"user"}}}"#.utf8))
        }

        let username = await TraktAuthService(session: stubbedSession(), store: store).fetchUserSettings()

        XCTAssertNotNil(TraktStubURLProtocol.captured.first { $0.url.path.hasSuffix("oauth/token") }, "a 401 must try a token refresh")
        XCTAssertEqual(username, "user")
        XCTAssertEqual(TraktAuthStore.state(in: store).accessToken, "new-access")
    }

    func testRejectedTokenWhoseRefreshFailsIsNotRefreshedByEveryRequest() async throws {
        store.set("refused-refresh-id", forKey: SettingsKey.traktClientID)
        TraktConfig.setRedirectURI(TraktConfig.defaultRedirectURI, in: store)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "refused-access",
                tokenType: "Bearer",
                expiresIn: 7_776_000,
                refreshToken: "refused-refresh",
                createdAt: Int(Date().timeIntervalSince1970)
            ),
            clientID: "refused-refresh-id",
            store: store
        )
        TraktStubURLProtocol.responder = { request in
            (request.url?.path.hasSuffix("oauth/token") == true ? 400 : 401, Data("{}".utf8))
        }
        let service = TraktAuthService(session: stubbedSession(), store: store)

        _ = await service.fetchUserSettings()
        _ = await service.fetchUserSettings()

        let refreshes = TraktStubURLProtocol.captured.filter { $0.url.path.hasSuffix("oauth/token") }
        XCTAssertEqual(refreshes.count, 1)
    }

    func testConcurrentRefreshesShareOneTokenRequest() async throws {
        seedConnectedSession(clientID: "concurrent-refresh-id")
        TraktConfig.setRedirectURI(TraktConfig.defaultRedirectURI, in: store)
        let store = try XCTUnwrap(self.store)
        let lock = NSLock()
        var tokenRequests = 0
        TraktStubURLProtocol.responder = { request in
            guard request.url?.path.hasSuffix("oauth/token") == true else { return (200, Data("{}".utf8)) }
            let count: Int = lock.withLock {
                tokenRequests += 1
                return tokenRequests
            }
            // Trakt rotates the refresh token: a second use of the old one is rejected.
            guard count == 1 else { return (401, Data("{}".utf8)) }
            Thread.sleep(forTimeInterval: 0.2)
            return (200, Data("""
                {"access_token":"rotated-access","token_type":"Bearer","expires_in":7776000,"refresh_token":"rotated-refresh","created_at":2}
                """.utf8))
        }

        let session = stubbedSession()
        async let first = TraktAuthService(session: session, store: store).refreshTokenIfNeeded(force: true)
        async let second = TraktAuthService(session: session, store: store).refreshTokenIfNeeded(force: true)
        let results = await [first, second]

        XCTAssertEqual(results, [true, true])
        XCTAssertEqual(lock.withLock { tokenRequests }, 1, "parallel refreshes must share one token request")
        XCTAssertTrue(TraktAuthStore.isAuthenticated(in: store))
        XCTAssertEqual(TraktAuthStore.state(in: store).refreshToken, "rotated-refresh")
    }

    // MARK: - Keychain & Update Persistence Tests

    func testTraktCredentialsAndTokensPersistAcrossStoreResetViaKeychain() throws {
        let keychain = TraktKeychainStorage.shared
        let sessionSeed = TraktStoredSession(
            accessToken: "keychain-seed",
            refreshToken: "keychain-refresh-seed",
            tokenType: "Bearer",
            createdAt: 0,
            expiresIn: 60,
            username: nil,
            displayName: nil,
            userSlug: nil,
            credentialClientID: "keychain-seed",
            accountBindingID: nil
        )
        guard keychain.setClientID("keychain-seed", for: profileID),
              keychain.saveSession(sessionSeed, for: profileID) else {
            throw XCTSkip("The test host cannot seed durable Trakt Keychain credentials.")
        }

        let testClientID = "my-trakt-client-id"
        let testClientSecret = "my-trakt-secret"
        let testRedirectURI = "https://my.app/callback"

        TraktConfig.setClientID(testClientID, in: store)
        TraktConfig.setClientSecret(testClientSecret, in: store)
        TraktConfig.setRedirectURI(testRedirectURI, in: store)

        let tokenResponse = TraktTokenResponse(
            accessToken: "surviving-access-token",
            tokenType: "Bearer",
            expiresIn: 7_776_000,
            refreshToken: "surviving-refresh-token",
            createdAt: 1000
        )
        TraktAuthStore.saveToken(tokenResponse, clientID: testClientID, store: store)
        TraktAuthStore.saveUser(username: "manish", slug: "manish-slug", store: store)

        XCTAssertTrue(TraktAuthStore.isAuthenticated(in: store))
        XCTAssertEqual(TraktConfig.clientID(in: store), testClientID)
        XCTAssertEqual(TraktConfig.clientSecret(in: store), testClientSecret)
        XCTAssertEqual(TraktConfig.redirectURI(in: store), testRedirectURI)

        // Simulate sideload in-place update or suite plist wipe
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        let freshStore = UserDefaults(suiteName: suiteName)!
        freshStore.set(profileID, forKey: "nuvio.tv.profile.settings.profileID")

        // Suite is wiped, but Keychain restores credentials and session
        XCTAssertEqual(TraktConfig.clientID(in: freshStore), testClientID)
        XCTAssertEqual(TraktConfig.clientSecret(in: freshStore), testClientSecret)
        XCTAssertEqual(TraktConfig.redirectURI(in: freshStore), testRedirectURI)

        let restoredState = TraktAuthStore.state(in: freshStore)
        XCTAssertEqual(restoredState.accessToken, "surviving-access-token")
        XCTAssertEqual(restoredState.refreshToken, "surviving-refresh-token")
        XCTAssertEqual(restoredState.username, "manish")
        XCTAssertEqual(restoredState.userSlug, "manish-slug")
        XCTAssertTrue(TraktAuthStore.isAuthenticated(in: freshStore))
    }

    func testTraktClearAuthRemovesKeychainTokensWithoutRemovingCredentials() {
        let testClientID = "trakt-persisted-client-id"
        let testClientSecret = "trakt-persisted-secret"

        TraktConfig.setClientID(testClientID, in: store)
        TraktConfig.setClientSecret(testClientSecret, in: store)
        seedConnectedSession(clientID: testClientID)

        XCTAssertTrue(TraktAuthStore.isAuthenticated(in: store))

        TraktAuthStore.clearAuth(store: store)

        XCTAssertFalse(TraktAuthStore.isAuthenticated(in: store))
        XCTAssertNil(TraktKeychainStorage.shared.session(for: profileID))
        // Credentials must NOT be wiped when user only disconnects account
        XCTAssertEqual(TraktConfig.clientID(in: store), testClientID)
        XCTAssertEqual(TraktConfig.clientSecret(in: store), testClientSecret)
    }

    // MARK: - Helpers

    private func seedConnectedSession(clientID: String) {
        store.set(clientID, forKey: SettingsKey.traktClientID)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "old-access",
                tokenType: "Bearer",
                expiresIn: 7_776_000,
                refreshToken: "old-refresh",
                createdAt: 1
            ),
            clientID: clientID,
            store: store
        )
        store.set(true, forKey: SettingsKey.traktConnected)
    }

    private func seedActiveDeviceFlow(clientID: String) {
        TraktAuthStore.saveDeviceFlow(
            TraktDeviceCodeResponse(
                deviceCode: "DEVCODE",
                userCode: "USER",
                verificationURL: "https://trakt.tv/activate",
                expiresIn: 600,
                interval: 0
            ),
            clientID: clientID,
            store: store
        )
    }

    private func stubbedSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TraktStubURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func stubTokenSuccess() {
        TraktStubURLProtocol.responder = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("device/token") || path.hasSuffix("oauth/token") {
                let tokenJSON = """
                {"access_token":"new-access","token_type":"Bearer","expires_in":7776000,"refresh_token":"new-refresh","created_at":2}
                """
                return (200, Data(tokenJSON.utf8))
            }
            // users/settings and anything else: harmless empty object.
            return (200, Data("{}".utf8))
        }
    }

    private func requireRequest(suffix: String) throws -> TraktStubURLProtocol.Captured {
        let match = TraktStubURLProtocol.captured.first { $0.url.path.hasSuffix(suffix) }
        return try XCTUnwrap(match, "no request captured for \(suffix)")
    }

    private func json(_ data: Data?) throws -> [String: Any] {
        let data = try XCTUnwrap(data, "request had no body")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

/// Captures outgoing requests (URLSession moves `httpBody` into `httpBodyStream`,
/// so drain the stream) and returns canned responses. Test-only.
final class TraktStubURLProtocol: URLProtocol {
    struct Captured {
        let url: URL
        let body: Data?
    }

    static var captured: [Captured] = []
    static var responder: ((URLRequest) -> (Int, Data))?

    static func reset() {
        captured = []
        responder = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let url = request.url {
            TraktStubURLProtocol.captured.append(
                Captured(url: url, body: Self.readBody(from: request))
            )
        }
        let (status, data) = TraktStubURLProtocol.responder?(request) ?? (200, Data())
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBody(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
