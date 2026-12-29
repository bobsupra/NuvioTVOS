import XCTest
@testable import NuvioTV

/// The idle refresh of the account, run for real against an account server that can lose some of
/// its answers: after a first pull that did not complete, and while a film fills the screen.
@MainActor
final class AccountIdlePullTests: XCTestCase {
    private let complete = "home inputs pulled"
    private let partial = "account data partially loaded"
    private let defaultsKeys = ["nuvio.auth.installMarker", "nuvio.auth.serverConfiguration", "nuvio.profiles"]
    private let profileID = UUID().uuidString
    private let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("idle-pull-\(UUID().uuidString)")
    private var savedDefaults: [Any?] = []
    private var savedSession: AuthSession?
    private var profileContext: ProfileTestContextSnapshot!
    private var manager: NuvioSyncManager!

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = defaultsKeys.map { defaults.object(forKey: $0) }
        savedSession = SessionStore().load()
        profileContext = ProfileTestContextSnapshot()
        URLProtocol.registerClass(UnsteadyAccountStub.self)
        UnsteadyAccountStub.requests = []

        let url = "https://\(UnsteadyAccountStub.host)"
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
        manager = NuvioSyncManager(isEnabled: true, bootstrapRetryDelays: [0, 0])
    }

    override func tearDown() async throws {
        // Also cancels the Continue Watching rebuild that a pull schedules.
        manager?.authStateChanged(.signedOut)
        manager = nil
        FullScreenPlayback.shared.update(isOpen: false)
        URLProtocol.unregisterClass(UnsteadyAccountStub.self)
        profileContext.restore()
        ProfileManagerTestDefaults.cleanIsolatedProfileScopes([profileID])
        LibraryStore.eraseProfile(profileID)
        WatchedStore.eraseProfile(profileID)
        WatchProgressLedger.eraseProfile(profileID)
        UserDefaults.standard.removeObject(forKey: "nuvio.tv.sync.profileIndex.\(profileID)")
        SessionStore().clear()
        if let savedSession { SessionStore().save(savedSession) }
        for (key, value) in zip(defaultsKeys, savedDefaults) { UserDefaults.standard.set(value, forKey: key) }
        try FileManager.default.removeItem(at: tempDir)
    }

    func testAPartlyFailedFirstPullIsRetriedBehindItsError() async throws {
        try await launch(failing: "sync_pull_library", endingWith: partial)
        let error = try XCTUnwrap(manager.profileSyncError)
        XCTAssertEqual(profilePulls, 3)
        var gateWasRaised = false
        var errors: [String?] = []
        let gate = manager.$isPullingAccountProfiles.sink { gateWasRaised = gateWasRaised || $0 }
        let shown = manager.$profileSyncError.dropFirst().sink { errors.append($0) }

        await returnToTheApp(after: 31, endingWith: partial)
        XCTAssertEqual(profilePulls, 6)
        XCTAssertEqual(errors, [error])

        UnsteadyAccountStub.failing = nil
        await returnToTheApp(after: 31, endingWith: complete)
        XCTAssertEqual(profilePulls, 7)
        XCTAssertEqual(errors, [error, nil])
        XCTAssertFalse(gateWasRaised)
        gate.cancel()
        shown.cancel()
    }

    func testNothingIsUploadedBeforeACompletePull() async throws {
        try await launch(failing: "sync_pull_library", endingWith: partial)
        LibraryStore.add(NuvioMeta(id: "tt1", name: "One", type: "movie"))
        // The account holds this mark: its removal is sent as a delete.
        XCTAssertTrue(WatchedStore.remove(meta: NuvioMeta(id: "tt2", name: "Two", type: "movie")))
        // At position 0, Continue Watching has nothing to look up on the network for it.
        WatchProgressLedger.upsert(WatchProgressRecord(
            progressKey: "tt3", contentId: "tt3", contentType: "movie", videoId: "tt3", season: nil, episode: nil,
            position: 0, duration: 6_000, lastWatchedAt: Date(), isPendingPush: true
        ), profileId: profileID)
        await sendLocalChanges()
        await returnToTheApp(after: 31, endingWith: partial)
        await sendLocalChanges()
        XCTAssertEqual(uploads, [])

        // The changes were there to send all along.
        UnsteadyAccountStub.failing = nil
        await returnToTheApp(after: 31, endingWith: complete)
        XCTAssertEqual(uploads, ["sync_push_library", "sync_delete_watched_items", "sync_push_watch_progress"])
    }

    func testARefreshUnderThePlayerRunsOnceWhenItCloses() async throws {
        try await launch(failing: nil, endingWith: complete)
        FullScreenPlayback.shared.update(isOpen: true)
        for _ in 0..<3 {
            age(by: 40)
            manager.refreshAccountIfIdle()
            await assertNoPullStarted()
        }
        XCTAssertEqual(profilePulls, 1)

        await pull(endingWith: complete) { FullScreenPlayback.shared.update(isOpen: false) }
        XCTAssertEqual(profilePulls, 2)

        // The next film has nothing left to run, even once a pull is due again.
        FullScreenPlayback.shared.update(isOpen: true)
        age(by: 40)
        FullScreenPlayback.shared.update(isOpen: false)
        await assertNoPullStarted()
        XCTAssertEqual(profilePulls, 2)
    }

    func testAFailedFirstPullIsRetriedUnderThePlayer() async throws {
        try await launch(failing: "sync_pull_profiles", endingWith: "failed")
        UnsteadyAccountStub.failing = nil
        FullScreenPlayback.shared.update(isOpen: true)
        await returnToTheApp(after: 31, endingWith: complete)
        XCTAssertTrue(FullScreenPlayback.shared.isOpen)
        XCTAssertEqual(manager.completedInitialPullKeys.count, 1)
    }

    private var profilePulls: Int { UnsteadyAccountStub.requests.filter { $0 == "sync_pull_profiles" }.count }

    /// Settings are left out: a pull that finds none on the account sends this Apple TV's own.
    private var uploads: Set<String> {
        Set(UnsteadyAccountStub.requests.filter {
            ($0.hasPrefix("sync_push_") || $0.hasPrefix("sync_delete_")) && $0 != "sync_push_profile_settings_blob"
        })
    }

    private func launch(failing request: String?, endingWith outcome: String) async throws {
        UnsteadyAccountStub.failing = request
        let profiles = ProfileViewModel(profileManager: try ProfileManager(baseDir: tempDir.path))
        await pull(endingWith: outcome) { manager.attach(authManager: AuthManager(), profileViewModel: profiles) }
    }

    private func returnToTheApp(after seconds: TimeInterval, endingWith outcome: String) async {
        age(by: seconds)
        await pull(endingWith: outcome) { manager.refreshAccountIfIdle() }
    }

    private func age(by seconds: TimeInterval) {
        manager.lastCompletedPullAt = manager.lastCompletedPullAt.mapValues { $0.addingTimeInterval(-seconds) }
    }

    /// What a local edit asks for, then what leaving the app does.
    private func sendLocalChanges() async {
        manager.schedulePush(scope: [.library, .watched, .progress], delay: 0)
        await manager.flushPendingPushesNow()
    }

    /// Runs the pull that `start` begins, to its end.
    private func pull(endingWith outcome: String, _ start: () -> Void) async {
        let ended = expectation(description: outcome)
        // A complete pull lowers the gate when its data is applied, then again after its upload.
        ended.expectedFulfillmentCount = outcome == complete ? 2 : 1
        ended.assertForOverFulfill = false
        let gate = manager.$isPullingAccountProfiles.dropFirst()
            .filter { !$0 && NuvioSyncManager.accountSyncDiagnostic.hasPrefix(outcome) }
            .sink { _ in ended.fulfill() }
        start()
        await fulfillment(of: [ended], timeout: 60)
        gate.cancel()
    }

    /// A pull that starts changes the diagnostic in its first turn on the main queue.
    private func assertNoPullStarted(line: UInt = #line) async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(NuvioSyncManager.accountSyncDiagnostic, complete, line: line)
    }
}

/// Answers for the test account server on `URLSession.shared`: an account with one profile and
/// one watched mark, where one request can fail as without network.
private final class UnsteadyAccountStub: URLProtocol {
    static let host = "account-idle-test.invalid"
    private static let rows = [
        "sync_pull_profiles": #"[{"profile_index":1,"name":"Viewer"}]"#,
        "sync_pull_watched_items": #"[{"content_id":"tt2","content_type":"movie","title":"Two","watched_at":1700000000000}]"#
    ]
    private static let lock = NSLock()
    private static var names: [String] = []
    private static var failingName: String?
    static var requests: [String] {
        get { lock.withLock { names } }
        set { lock.withLock { names = newValue } }
    }
    static var failing: String? {
        get { lock.withLock { failingName } }
        set { lock.withLock { failingName = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let name = request.url!.lastPathComponent
        Self.lock.withLock { Self.names.append(name) }
        guard name != Self.failing else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((Self.rows[name] ?? "[]").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
