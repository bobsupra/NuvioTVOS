import SwiftUI
import XCTest
@testable import NuvioTV

/// Plays a torrent source from a hosted Details screen, with the add-on and Real-Debrid stubbed.
@MainActor
final class DebridFailureMessageTests: XCTestCase {
    private let profileID = "debrid-failure-\(UUID().uuidString)"
    private var previousProfile: (id: String?, isPrimary: Bool) = (nil, false)
    private var store: UserDefaults { ProfileSettings.store(for: profileID) }

    override func setUp() {
        super.setUp()
        previousProfile = (ProfileSettings.activeProfileID, ProfileSettings.isPrimaryProfileStore(ProfileSettings.current))
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        store.set(false, forKey: SettingsKey.backgroundStreamPreFetch)
        store.set(DebridProviderKind.realDebrid.rawValue, forKey: SettingsKey.debridProvider)
        store.set("key", forKey: SettingsKey.realDebridAccessToken)
        URLProtocol.registerClass(DebridStub.self)
    }

    override func tearDown() {
        URLProtocol.unregisterClass(DebridStub.self)
        DebridStub.answers = [:]
        DebridStub.statusOverride = nil
        DebridCredentials.remove(provider: .realDebrid, store: store)
        ProfileSettings.clearActiveProfile()
        if let id = previousProfile.id { ProfileSettings.setActiveProfile(id, isPrimary: previousProfile.isPrimary) }
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        let account = "\(profileID):\(SettingsKey.realDebridAccessToken)"
        _ = SystemProviderCredentialKeychain.shared.delete(service: ProviderCredentialStore.service, account: account)
        super.tearDown()
    }

    func testThePickerSaysTheDebridServiceIsRateLimited() async throws {
        // The second refusal comes while the picker that showed the first one is still closing.
        let outcomes = try await playTorrent(times: 2)
        XCTAssertEqual(outcomes, Array(repeating: "Your debrid service asks for a pause. Try again in a few minutes.", count: 2))
    }

    func testThePickerNamesTheMissingKey() async throws {
        store.removeObject(forKey: SettingsKey.realDebridAccessToken)
        store.set(true, forKey: SettingsKey.p2pEnabled)
        store.set(true, forKey: SettingsKey.p2pConsentAccepted)
        let outcomes = try await playTorrent(hash: String(repeating: "0", count: 40)) // The torrent engine refuses it at once.
        XCTAssertEqual(outcomes, ["Add a Debrid API key in Settings."])
    }

    func testASourceThatResolvesPlays() async throws {
        DebridStub.answers["addMagnet"] = #"{"id":"T"}"#
        DebridStub.answers["T"] = #"{"status":"downloaded","files":[{"id":1,"path":"/Movie.mkv"}],"links":["l"]}"#
        DebridStub.answers["link"] = #"{"download":"https://debrid.example/Movie.mkv"}"#
        let outcomes = try await playTorrent()
        XCTAssertEqual(outcomes, ["https://debrid.example/Movie.mkv"])
    }

    func testOnlyAChosenServiceWithoutAKeyIsMissingOne() {
        store.removeObject(forKey: SettingsKey.realDebridAccessToken) // Before any read: a read moves the key to the Keychain.
        XCTAssertEqual(DebridResolver(store: store).missingKeyMessage, "Add a Debrid API key in Settings.")
        store.set(false, forKey: SettingsKey.debridEnabled)
        XCTAssertNil(DebridResolver(store: store).missingKeyMessage)
        store.set(true, forKey: SettingsKey.debridEnabled)
        store.set("key", forKey: SettingsKey.realDebridAccessToken)
        XCTAssertNil(DebridResolver(store: store).missingKeyMessage)
    }

    func testTheStubLeavesTheRequestsOfOtherTestsAlone() throws {
        let other = try XCTUnwrap(URL(string: "https://addon.example/manifest.json"))
        XCTAssertFalse(DebridStub.canInit(with: URLRequest(url: other)))
    }

    func testThePickerSaysDebridAuthExpiredAndMarksReconnect() async throws {
        DebridStub.statusOverride = 401
        let outcomes = try await playTorrent()
        XCTAssertEqual(outcomes, [DebridResult.unauthorized.failureMessage])
        XCTAssertTrue(DebridCredentials.needsReconnect(for: .realDebrid, store: store))
    }

    func testP2POnlyFailureSurfacesErrorInPicker() async throws {
        store.set(DebridProviderKind.none.rawValue, forKey: SettingsKey.debridProvider)
        store.removeObject(forKey: SettingsKey.realDebridAccessToken)
        store.set(true, forKey: SettingsKey.p2pEnabled)
        store.set(true, forKey: SettingsKey.p2pConsentAccepted)
        let outcomes = try await playTorrent(hash: String(repeating: "0", count: 40))
        XCTAssertEqual(outcomes, [TorrentEngineError.failedToStart.localizedDescription])
    }

    func testRealDebridDeviceRedemptionPersistsAndRemoveClearsOAuthSession() async throws {
        let keychain = InMemoryDebridTestKeychain()
        let isolatedSuite = "rd-oauth-redeem-\(UUID().uuidString)"
        let isolatedStore = try XCTUnwrap(UserDefaults(suiteName: isolatedSuite))
        defer { isolatedStore.removePersistentDomain(forName: isolatedSuite) }

        let session = makeMockSession { request in
            let url = request.url!
            if url.path.hasSuffix("/device/credentials") {
                return (200, #"{"client_id":"cid-1","client_secret":"csec-1"}"#)
            }
            if url.path.hasSuffix("/oauth/v2/token") {
                return (200, #"{"access_token":"acc-1","refresh_token":"ref-1","expires_in":3600}"#)
            }
            return (404, "{}")
        }
        let service = DebridDeviceAuthorizationService(session: session)
        let auth = DebridDeviceAuthorization(
            provider: .realDebrid,
            deviceCode: "dev-1",
            userCode: "USER",
            verificationURL: "https://real-debrid.com/device",
            friendlyVerificationURL: "https://real-debrid.com/device",
            pollingInterval: 1,
            expiresAt: nil
        )
        let result = await service.redeem(auth)
        guard case .authorizedRealDebrid(let oauth) = result else {
            return XCTFail("Expected authorizedRealDebrid result")
        }
        XCTAssertEqual(oauth.accessToken, "acc-1")
        XCTAssertEqual(oauth.refreshToken, "ref-1")
        XCTAssertEqual(oauth.clientID, "cid-1")
        XCTAssertEqual(oauth.clientSecret, "csec-1")
        XCTAssertNotNil(oauth.expiresAt)

        XCTAssertTrue(DebridCredentials.saveRealDebridOAuth(oauth, store: isolatedStore, profileScope: "p1", keychain: keychain))
        DebridCredentials.markNeedsReconnect(true, for: .realDebrid, store: isolatedStore)
        let loaded = DebridCredentials.realDebridOAuthSession(in: isolatedStore, profileScope: "p1", keychain: keychain)
        XCTAssertEqual(loaded?.accessToken, "acc-1")
        XCTAssertEqual(loaded?.refreshToken, "ref-1")
        XCTAssertEqual(loaded?.clientID, "cid-1")
        XCTAssertEqual(loaded?.clientSecret, "csec-1")
        XCTAssertTrue(DebridCredentials.needsReconnect(for: .realDebrid, store: isolatedStore))

        DebridCredentials.remove(provider: .realDebrid, store: isolatedStore, profileScope: "p1", keychain: keychain)
        XCTAssertNil(DebridCredentials.realDebridOAuthSession(in: isolatedStore, profileScope: "p1", keychain: keychain))
        XCTAssertEqual(DebridCredentials.token(for: DebridProviderKind.realDebrid, store: isolatedStore, profileScope: "p1", keychain: keychain), "")
        XCTAssertFalse(DebridCredentials.needsReconnect(for: .realDebrid, store: isolatedStore))
        XCTAssertNil(isolatedStore.object(forKey: SettingsKey.realDebridTokenExpiresAt))
    }

    func testProactiveRealDebridRefreshAndResolveUsesNewToken() async throws {
        let keychain = InMemoryDebridTestKeychain()
        let initial = RealDebridOAuthSession(
            accessToken: "expiring-token",
            refreshToken: "ref-token-1",
            clientID: "cid-1",
            clientSecret: "csec-1",
            expiresAt: Date().addingTimeInterval(120)
        )
        XCTAssertTrue(DebridCredentials.saveRealDebridOAuth(initial, store: store, keychain: keychain))

        let lock = NSLock()
        var tokenRequestBody = ""
        var resolvedAuthHeader: String?
        let session = makeMockSession { request in
            let url = request.url!
            if url.path.hasSuffix("/oauth/v2/token") {
                lock.lock()
                tokenRequestBody = Self.bodyString(from: request)
                lock.unlock()
                return (200, #"{"access_token":"fresh-token","expires_in":7200}"#)
            }
            lock.lock()
            resolvedAuthHeader = request.value(forHTTPHeaderField: "Authorization")
            lock.unlock()
            if url.path.hasSuffix("/addMagnet") { return (201, #"{"id":"T"}"#) }
            if url.path.hasSuffix("/torrents/info/T") {
                return (200, #"{"status":"downloaded","files":[{"id":1,"path":"/Movie.mkv"}],"links":["l"]}"#)
            }
            if url.path.hasSuffix("/selectFiles/T") { return (204, "") }
            if url.path.hasSuffix("/unrestrict/link") { return (200, #"{"download":"https://debrid.example/Fresh.mkv"}"#) }
            return (404, "{}")
        }

        let stream = NuvioStream(url: nil, name: "Torrent", description: nil, addonName: "Torrentio", infoHash: String(repeating: "a", count: 40))
        let resolver = DebridResolver(store: store, session: session, refresher: RealDebridTokenRefresher(), keychain: keychain)
        let result = await resolver.resolvedURL(for: stream, season: nil, episode: nil)

        XCTAssertEqual(result, .success(url: URL(string: "https://debrid.example/Fresh.mkv")!, filename: "Movie.mkv", videoSize: nil))
        XCTAssertTrue(tokenRequestBody.contains("code=ref-token-1"))
        XCTAssertTrue(tokenRequestBody.contains("grant_type=http%3A%2F%2Foauth.net%2Fgrant_type%2Fdevice%2F1.0") || tokenRequestBody.contains("grant_type=http://oauth.net/grant_type/device/1.0"))
        XCTAssertEqual(resolvedAuthHeader, "Bearer fresh-token")
        XCTAssertEqual(DebridCredentials.token(for: DebridProviderKind.realDebrid, store: store, keychain: keychain), "fresh-token")
        XCTAssertEqual(DebridCredentials.realDebridOAuthSession(in: store, keychain: keychain)?.refreshToken, "ref-token-1")
    }

    func testReactiveRealDebridRefreshOn401RetriesOnceAndClearsReconnect() async throws {
        let keychain = InMemoryDebridTestKeychain()
        let initial = RealDebridOAuthSession(
            accessToken: "stale-token",
            refreshToken: "ref-token-2",
            clientID: "cid-2",
            clientSecret: "csec-2",
            expiresAt: Date().addingTimeInterval(3600)
        )
        XCTAssertTrue(DebridCredentials.saveRealDebridOAuth(initial, store: store, keychain: keychain))
        DebridCredentials.markNeedsReconnect(true, for: .realDebrid, store: store)

        let lock = NSLock()
        var refreshCount = 0
        let session = makeMockSession { request in
            let url = request.url!
            if url.path.hasSuffix("/oauth/v2/token") {
                lock.lock()
                refreshCount += 1
                lock.unlock()
                return (200, #"{"access_token":"new-token","expires_in":7200}"#)
            }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer stale-token" {
                return (401, #"{"error":"bad_token"}"#)
            }
            if url.path.hasSuffix("/addMagnet") { return (201, #"{"id":"T"}"#) }
            if url.path.hasSuffix("/torrents/info/T") {
                return (200, #"{"status":"downloaded","files":[{"id":1,"path":"/Movie.mkv"}],"links":["l"]}"#)
            }
            if url.path.hasSuffix("/selectFiles/T") { return (204, "") }
            if url.path.hasSuffix("/unrestrict/link") { return (200, #"{"download":"https://debrid.example/Retried.mkv"}"#) }
            return (404, "{}")
        }

        let stream = NuvioStream(url: nil, name: "Torrent", description: nil, addonName: "Torrentio", infoHash: String(repeating: "b", count: 40))
        let resolver = DebridResolver(store: store, session: session, refresher: RealDebridTokenRefresher(), keychain: keychain)
        let result = await resolver.resolvedURL(for: stream, season: nil, episode: nil)

        XCTAssertEqual(result, .success(url: URL(string: "https://debrid.example/Retried.mkv")!, filename: "Movie.mkv", videoSize: nil))
        XCTAssertEqual(refreshCount, 1)
        XCTAssertFalse(DebridCredentials.needsReconnect(for: .realDebrid, store: store))
    }

    func testConcurrentRealDebridRefreshesCoalesceIntoSingleRequest() async throws {
        let keychain = InMemoryDebridTestKeychain()
        let initial = RealDebridOAuthSession(
            accessToken: "expiring",
            refreshToken: "ref-shared",
            clientID: "cid",
            clientSecret: "csec",
            expiresAt: Date().addingTimeInterval(-10)
        )
        XCTAssertTrue(DebridCredentials.saveRealDebridOAuth(initial, store: store, keychain: keychain))

        let lock = NSLock()
        var refreshCount = 0
        let session = makeMockSession { _ in
            lock.lock()
            refreshCount += 1
            lock.unlock()
            Thread.sleep(forTimeInterval: 0.15)
            return (200, #"{"access_token":"coalesced-token","expires_in":3600}"#)
        }
        let refresher = RealDebridTokenRefresher()
        async let first = refresher.validAccessToken(in: store, forceRefresh: false, session: session, keychain: keychain)
        async let second = refresher.validAccessToken(in: store, forceRefresh: false, session: session, keychain: keychain)
        async let third = refresher.validAccessToken(in: store, forceRefresh: false, session: session, keychain: keychain)
        let results = await [first, second, third]

        XCTAssertEqual(results, [.token("coalesced-token"), .token("coalesced-token"), .token("coalesced-token")])
        XCTAssertEqual(refreshCount, 1)
    }

    func testRejectedAndTransientRefreshErrorsSetReconnectCorrectly() async throws {
        let keychain = InMemoryDebridTestKeychain()
        let initial = RealDebridOAuthSession(
            accessToken: "old-token",
            refreshToken: "ref-fail",
            clientID: "cid",
            clientSecret: "csec",
            expiresAt: Date().addingTimeInterval(3600)
        )
        XCTAssertTrue(DebridCredentials.saveRealDebridOAuth(initial, store: store, keychain: keychain))
        let stream = NuvioStream(url: nil, name: "Torrent", description: nil, addonName: "Torrentio", infoHash: String(repeating: "c", count: 40))

        // Transient 500 on refresh -> .error, no reconnect flag.
        let transientSession = makeMockSession { request in
            if request.url!.path.hasSuffix("/oauth/v2/token") { return (500, "{}") }
            return (401, "{}")
        }
        let transientResolver = DebridResolver(store: store, session: transientSession, refresher: RealDebridTokenRefresher(), keychain: keychain)
        let transientResult = await transientResolver.resolvedURL(for: stream, season: nil, episode: nil)
        XCTAssertEqual(transientResult, .error)
        XCTAssertFalse(DebridCredentials.needsReconnect(for: .realDebrid, store: store))

        // Rejected 400 on refresh -> .unauthorized, reconnect flag set.
        let rejectedSession = makeMockSession { request in
            if request.url!.path.hasSuffix("/oauth/v2/token") { return (400, #"{"error":"invalid_grant"}"#) }
            return (401, "{}")
        }
        let rejectedResolver = DebridResolver(store: store, session: rejectedSession, refresher: RealDebridTokenRefresher(), keychain: keychain)
        let rejectedResult = await rejectedResolver.resolvedURL(for: stream, season: nil, episode: nil)
        XCTAssertEqual(rejectedResult, .unauthorized)
        XCTAssertTrue(DebridCredentials.needsReconnect(for: .realDebrid, store: store))
    }

    private func makeMockSession(handler: @escaping @Sendable (URLRequest) -> (Int, String)) -> URLSession {
        let id = UUID().uuidString
        MockDebridURLProtocol.lock.lock()
        MockDebridURLProtocol.handlers[id] = handler
        MockDebridURLProtocol.lock.unlock()
        addTeardownBlock {
            MockDebridURLProtocol.lock.lock()
            MockDebridURLProtocol.handlers.removeValue(forKey: id)
            MockDebridURLProtocol.lock.unlock()
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Mock-Debrid-ID": id]
        config.protocolClasses = [MockDebridURLProtocol.self]
        return URLSession(configuration: config)
    }

    private nonisolated static func bodyString(from request: URLRequest) -> String {
        if let body = request.httpBody {
            return String(decoding: body, as: UTF8.self)
        }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: bufferSize)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Returns the link played or the message shown, each time.
    private func playTorrent(hash: String = String(repeating: "a", count: 40), times: UInt = 1) async throws -> [String?] {
        let addon = URL(string: "https://\(profileID.lowercased()).debrid.test/manifest.json")!
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences([.init(url: addon.absoluteString, enabled: true)], in: store)
        let manifest = Data(#"{"id":"test.debrid","types":["movie"],"resources":["stream"]}"#.utf8)
        await StreamsRepository.storeManifest(try JSONDecoder().decode(StreamAddonManifest.self, from: manifest), for: addon)
        DebridStub.answers["streams"] = #"{"streams":[{"name":"Torrent","infoHash":"\#(hash)"}]}"#
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        window.rootViewController = host
        window.makeKeyAndVisible()
        var outcomes: [String?] = []
        for request in 1...times {
            var outcome: String?
            host.rootView = AnyView(DetailsScreen(
                id: "tt0000062", type: "movie", repository: MockCatalogRepository(), initialPlaybackRequestID: request,
                initialPlaybackPicksSource: true,
                onPlayClick: { url, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _ in outcome = url }, onBack: {}
            ).defaultAppStorage(store))
            for _ in 0..<100 where outcome == nil {
                try await Task.sleep(for: .milliseconds(100))
                let alert = host.presentedViewController?.presentedViewController as? UIAlertController
                guard let alert, !alert.isBeingPresented, !alert.isBeingDismissed else { continue }
                outcome = alert.message
                if request < times { alert.dismiss(animated: false) }
            }
            outcomes.append(outcome)
        }
        // UIKit throws when the window goes while an alert still holds focus.
        if host.presentedViewController != nil {
            await withCheckedContinuation { done in host.dismiss(animated: false) { done.resume() } }
        }
        previousKeyWindow?.makeKey()
        window.isHidden = true
        return outcomes
    }
}

private final class InMemoryDebridTestKeychain: ProviderCredentialKeychain {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    private func key(_ service: String, _ account: String) -> String { "\(service)|\(account)" }

    func read(service: String, account: String) -> ProviderCredentialKeychainRead {
        lock.lock()
        defer { lock.unlock() }
        return storage[key(service, account)].map(ProviderCredentialKeychainRead.value) ?? .missing
    }

    func write(_ value: String, service: String, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage[key(service, account)] = value
        return true
    }

    func delete(service: String, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: key(service, account))
        return true
    }
}

private final class MockDebridURLProtocol: URLProtocol {
    static let lock = NSLock()
    nonisolated(unsafe) static var handlers: [String: @Sendable (URLRequest) -> (Int, String)] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-Mock-Debrid-ID") ?? ""
        Self.lock.lock()
        let handler = Self.handlers[id]
        Self.lock.unlock()
        let (status, body) = handler?(request) ?? (500, "{}")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class DebridStub: URLProtocol {
    /// Bodies by the last part of the path ("streams" for the add-on); anything else is rate limited.
    static var answers: [String: String] = [:]
    static var statusOverride: Int?
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "api.real-debrid.com" || request.url?.host?.hasSuffix(".debrid.test") == true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let isAddon = url.host?.hasSuffix(".debrid.test") == true
        let body = Self.answers[isAddon ? "streams" : url.lastPathComponent]
        let status = isAddon ? (body == nil ? 429 : 200) : (Self.statusOverride ?? (body == nil ? 429 : 200))
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
