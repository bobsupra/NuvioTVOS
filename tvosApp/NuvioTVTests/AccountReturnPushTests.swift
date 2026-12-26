import XCTest
@testable import NuvioTV

/// What a return to the app sends to the account, counted on an account server that keeps what
/// it is sent. Every later pull used to send the settings, the library and the watched list again.
@MainActor
final class AccountReturnPushTests: XCTestCase {
    private let defaultsKeys = ["nuvio.auth.installMarker", "nuvio.auth.serverConfiguration", "nuvio.profiles"]
    private let profileID = UUID().uuidString
    private let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("return-push-\(UUID().uuidString)")
    private var savedDefaults: [Any?] = []
    private var savedSession: AuthSession?
    private var profileContext: ProfileTestContextSnapshot!
    private var manager: NuvioSyncManager!
    private var firstPullWrites: Set<String> = []

    /// Signs in to an account that holds one title and one watched mark, and returns once: the first
    /// pull sends settings the account did not have, and the next one brings them back.
    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = defaultsKeys.map { defaults.object(forKey: $0) }
        savedSession = SessionStore().load()
        profileContext = ProfileTestContextSnapshot()
        URLProtocol.registerClass(AccountServerStub.self)
        // Continue Watching looks titles up on a session of its own, which ignores registered classes.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AccountServerStub.self]
        CinemetaCatalogRepository.setNetworkSessionForTesting(URLSession(configuration: configuration))
        AccountServerStub.reset(rows: [
            "sync_pull_profiles": [["profile_index": 1, "name": "Viewer"]],
            "sync_pull_library": [["content_id": "tt1", "content_type": "movie", "name": "One", "genres": [], "added_at": 1_700_000_000_000]],
            "sync_pull_watched_items": [["content_id": "tt2", "content_type": "movie", "title": "Two", "watched_at": 1_700_000_000_000]]
        ])

        let url = "https://\(AccountServerStub.host)"
        ServerConfigurationStore().save(
            ServerConfiguration(backendURL: url, publishableKey: "key", capabilities: ServerCapabilities())
        )
        // Without the marker, `AuthManager` drops the session as a leftover of a deleted app.
        defaults.set(true, forKey: "nuvio.auth.installMarker")
        // The legacy key: the test host's keychain can refuse writes.
        SessionStore().clear()
        let session = AuthSession(accessToken: "a", refreshToken: "r", userId: "user", backendIdentity: url)
        defaults.set(try JSONEncoder().encode(session), forKey: "nuvio.auth.session")
        ProfileManagerTestDefaults.seedIsolatedProfileScope(profileID)
        defaults.set(1, forKey: "nuvio.tv.sync.profileIndex.\(profileID)")
        let profile = StoredProfile(from: Profile(id: profileID, name: "Viewer", isAdmin: true))
        defaults.set(try JSONEncoder().encode([profile]), forKey: "nuvio.profiles")

        manager = NuvioSyncManager(isEnabled: true)
        let profiles = ProfileViewModel(profileManager: try ProfileManager(baseDir: tempDir.path))
        try await pull { manager.attach(authManager: AuthManager(), profileViewModel: profiles) }
        firstPullWrites = Set(AccountServerStub.writes)
        try await pull { manager.forcePull() }
    }

    override func tearDown() async throws {
        // Each pull schedules this rebuild, and signing out cancels it: run it, to see what it asks for.
        await ContinueWatchingBuilder.rebuild(reason: "test")
        XCTAssertEqual(AccountServerStub.strayRequests, [], "requests to another host than the account's")
        manager?.authStateChanged(.signedOut)
        manager = nil
        AccountServerStub.onRequest = nil
        WatchProgressLedger.eraseProfile(profileID)
        URLProtocol.unregisterClass(AccountServerStub.self)
        CinemetaCatalogRepository.setNetworkSessionForTesting(nil)
        profileContext.restore()
        ProfileManagerTestDefaults.cleanIsolatedProfileScopes([profileID])
        LibraryStore.eraseProfile(profileID)
        WatchedStore.eraseProfile(profileID)
        UserDefaults.standard.removeObject(forKey: "nuvio.tv.sync.profileIndex.\(profileID)")
        SessionStore().clear()
        if let savedSession { SessionStore().save(savedSession) }
        for (key, value) in zip(defaultsKeys, savedDefaults) { UserDefaults.standard.set(value, forKey: key) }
        try FileManager.default.removeItem(at: tempDir)
    }

    func testAReturnWithNothingChangedSendsNothing() async throws {
        XCTAssertEqual(
            firstPullWrites,
            ["sync_push_profile_settings_blob", "sync_push_library", "sync_push_watched_items"]
        )
        try await pull { manager.forcePull() }
        XCTAssertEqual(AccountServerStub.writes, [])
        // The pull's own two. A push of the settings reads both documents again first.
        XCTAssertEqual(AccountServerStub.requests.filter { $0 == "sync_pull_profile_settings_blob" }.count, 2)
    }

    func testATitleAddedSinceTheLastPushIsSentAlone() async throws {
        LibraryStore.add(NuvioMeta(id: "tt3", name: "Three", type: "movie"))
        try await pull { manager.forcePull() }
        XCTAssertEqual(Set(AccountServerStub.writes), ["sync_push_library"])
    }

    func testAPushThatFailedIsSentAgainAfterTheNextPull() async throws {
        AccountServerStub.failing = ["sync_push_library"]
        LibraryStore.add(NuvioMeta(id: "tt3", name: "Three", type: "movie"))
        await localChangesSent()
        AccountServerStub.failing = []

        try await pull { manager.forcePull() }
        XCTAssertEqual(AccountServerStub.writes, ["sync_push_library"])
        // The next one takes the account's copy of the title, whose date is rounded: a change to send.
        for _ in 0..<2 { try await pull { manager.forcePull() } }
        XCTAssertEqual(AccountServerStub.writes, [])
    }

    // MARK: - What sending everything after each pull also covered

    func testASettingEditedWhileThePullIsAppliedIsSent() async throws {
        let settings = ProfileSettings.store(for: profileID)
        AccountServerStub.onRequest = { name in
            // Asked for once the settings of the account are applied.
            if name == "sync_pull_library" { settings.set("Edited", forKey: SettingsKey.homeLayout) }
        }
        try await pull { manager.forcePull() }
        XCTAssertEqual(Set(AccountServerStub.writes), ["sync_push_profile_settings_blob"])
    }

    func testAChangeWaitingAtAProfileSwitchIsSentAfterTheNextPull() async throws {
        LibraryStore.add(NuvioMeta(id: "tt3", name: "Three", type: "movie"))
        await announcementsDelivered()
        XCTAssertEqual(manager.pendingPushScopes, [.library])
        manager.activeProfileChanged(Profile(id: "other", name: "Other"))
        XCTAssertEqual(manager.pendingPushScopes, [])
        manager.activeProfileChanged(Profile(id: profileID, name: "Viewer"))

        try await pull { manager.forcePull() }
        XCTAssertEqual(AccountServerStub.writes, ["sync_push_library"])
    }

    func testAChangeDroppedByProfileSwitchesDuringAnUploadIsSentAfterTheNextPull() async throws {
        let manager = try XCTUnwrap(self.manager)
        AccountServerStub.onRequest = { [profileID] name in
            guard name == "sync_push_library" else { return }
            AccountServerStub.onRequest = nil
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    // The library changes again, then the viewer leaves the profile and comes back.
                    manager.schedulePush(scope: .library)
                    manager.activeProfileChanged(Profile(id: "other", name: "Other"))
                    manager.activeProfileChanged(Profile(id: profileID, name: "Viewer"))
                }
            }
        }
        manager.schedulePush(scope: .library)
        await manager.flushPendingPushesNow()

        try await pull { manager.forcePull() }
        XCTAssertEqual(AccountServerStub.writes, ["sync_push_library"])
    }

    func testATitleResumedHereLeavesTheListOfRemovedTitlesOfTheAccount() async throws {
        ContinueWatchingDismissStore.dismiss(contentId: "tt4")
        await localChangesSent()
        let removedElsewhere = AccountServerStub.rows
        ContinueWatchingDismissStore.clear(contentId: "tt4")
        await localChangesSent()

        // Another device removes the title, then it is played here before the next pull.
        AccountServerStub.rows = removedElsewhere
        ContinueWatchingDismissStore.clear(contentId: "tt4")
        try await pull { manager.forcePull() }
        XCTAssertEqual(Set(AccountServerStub.writes), ["sync_push_profile_settings_blob"])
        try await pull { manager.forcePull() }
        XCTAssertEqual(AccountServerStub.writes, [])
        XCTAssertEqual(AccountServerStub.requests.filter { $0 == "sync_pull_profile_settings_blob" }.count, 2)
    }

    func testAChangeMadeWithWatchStateSyncOffIsSentOnceItIsOnAgain() async throws {
        let settings = ProfileSettings.store(for: profileID)
        settings.set(false, forKey: SettingsKey.accountSyncWatchState)
        LibraryStore.add(NuvioMeta(id: "tt3", name: "Three", type: "movie"))
        try await pull { manager.forcePull() }
        XCTAssertEqual(AccountServerStub.writes, [])

        settings.set(true, forKey: SettingsKey.accountSyncWatchState)
        try await pull { manager.forcePull() }
        XCTAssertEqual(AccountServerStub.writes, ["sync_push_library"])
    }

    func testARemovedMarkIsDeletedAgainUntilAPullConfirmsIt() async throws {
        XCTAssertTrue(WatchedStore.remove(meta: NuvioMeta(id: "tt2", name: "Two", type: "movie")))
        await localChangesSent()
        // The server answered the delete and kept the row.
        try await pull { manager.forcePull() }
        XCTAssertEqual(AccountServerStub.writes, ["sync_delete_watched_items"])

        AccountServerStub.rows["sync_pull_watched_items"] = [Any]()
        try await pull { manager.forcePull() }
        XCTAssertEqual(AccountServerStub.writes, [])
    }

    func testAMarkPutOffAfterAFailureIsChosenAgain() async throws {
        let context = try XCTUnwrap(WatchedStore.captureLibraryMutationContext(for: .local, profileId: profileID))
        let meta = NuvioMeta(id: "tt3", name: "Three", type: "movie")
        XCTAssertTrue(WatchedStore.setLibraryWatched(meta, isWatched: true, context: context))
        let mark = try XCTUnwrap(WatchedStore.pendingLibraryMutations(provider: .nuvioSync, profileId: profileID).first)
        // Each failure doubles the wait: this one outlasts the test.
        for _ in 0..<8 {
            WatchedStore.deferLibraryMutation(id: mark.id, provider: .nuvioSync, accountID: "user:1", profileId: profileID)
        }
        await localChangesSent()

        try await pull { manager.forcePull() }
        XCTAssertTrue(AccountServerStub.writes.contains("sync_push_watched_items"))
        XCTAssertFalse(AccountServerStub.writes.contains("sync_push_library"))
    }

    func testProgressSavedWithoutAnAnnouncementIsSent() async throws {
        // At position 0 it is not a title to resume, so Continue Watching looks nothing up for it.
        WatchProgressLedger.upsert(WatchProgressRecord(
            progressKey: "tt3", contentId: "tt3", contentType: "movie", videoId: "tt3", season: nil, episode: nil,
            position: 0, duration: 6_000, lastWatchedAt: Date(), isPendingPush: true
        ), profileId: profileID)
        try await pull { manager.forcePull() }
        XCTAssertEqual(AccountServerStub.writes, ["sync_push_watch_progress"])
    }

    /// Runs a pull and what it leaves to push. The stub then holds the requests of that pull alone.
    private func pull(_ start: () -> Void) async throws {
        AccountServerStub.requests = []
        let applied = expectation(forNotification: NuvioSyncManager.homeContentSyncedNotification, object: nil)
        start()
        await fulfillment(of: [applied], timeout: 30)
        await localChangesSent()
    }

    private func localChangesSent() async {
        await announcementsDelivered()
        await manager.flushPendingPushesNow()
    }

    private func announcementsDelivered() async {
        // Twice: a store announces on the main queue, then the manager marks in a task of its own.
        for _ in 0..<2 { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
    }
}

/// Answers for the test account server on `URLSession.shared`. A pull reads back what was pushed.
/// There and on the catalog's session, a request to another host is kept in `strayRequests` and fails.
private final class AccountServerStub: URLProtocol {
    static let host = "account-return-test.invalid"
    private static let lock = NSLock()
    private static var log: [String] = []
    private static var strays: [String] = []
    private static var failingNames: Set<String> = []
    private static var answers: [String: Any] = [:]
    /// Called on the loading thread, before the answer.
    static var onRequest: ((String) -> Void)?
    static var requests: [String] {
        get { lock.withLock { log } }
        set { lock.withLock { log = newValue } }
    }
    static var strayRequests: [String] { lock.withLock { strays } }
    static var rows: [String: Any] {
        get { lock.withLock { answers } }
        set { lock.withLock { answers = newValue } }
    }
    static var failing: Set<String> {
        get { lock.withLock { failingNames } }
        set { lock.withLock { failingNames = newValue } }
    }
    static var writes: [String] { requests.filter { $0.hasPrefix("sync_push_") || $0.hasPrefix("sync_delete_") } }
    static func reset(rows newRows: [String: Any]) { lock.withLock { (log, strays, failingNames, answers) = ([], [], [], newRows) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard request.url!.host == Self.host else {
            Self.lock.withLock { Self.strays.append(request.url!.absoluteString) }
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let name = request.url!.lastPathComponent
        Self.onRequest?(name)
        let params = request.httpBodyStream.map(Self.object(from:)) ?? [:]
        let (status, answer): (Int, Any) = Self.lock.withLock {
            Self.log.append(name)
            if Self.failingNames.contains(name) { return (500, [:]) }
            let platform = params["p_platform"] as? String ?? ""
            let read = name.replacingOccurrences(of: "sync_push_", with: "sync_pull_") + platform
            if name.hasPrefix("sync_push_") {
                Self.answers[read] = params["p_items"] ?? params["p_entries"] ?? [["settings_json": params["p_settings_json"]]]
            }
            return (200, Self.answers[read] ?? [])
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: answer))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func object(from stream: InputStream) -> [String: Any] {
        stream.open()
        defer { stream.close() }
        return (try? JSONSerialization.jsonObject(with: stream)) as? [String: Any] ?? [:]
    }
}
