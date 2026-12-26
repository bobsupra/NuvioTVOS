import XCTest
@testable import NuvioTV

/// The retry of a first account pull that failed, run for real against an account
/// server that no read reaches.
@MainActor
final class AccountFirstPullRetryTests: XCTestCase {
    private let defaultsKeys = ["nuvio.auth.installMarker", "nuvio.auth.serverConfiguration", "nuvio.profiles"]
    private let profileID = UUID().uuidString
    private let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("first-pull-\(UUID().uuidString)")
    private var savedDefaults: [Any?] = []
    private var savedSession: AuthSession?
    private var profileContext: ProfileTestContextSnapshot!
    private var manager: NuvioSyncManager!

    /// Signs in and leaves `manager` with a first pull that failed.
    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = defaultsKeys.map { defaults.object(forKey: $0) }
        savedSession = SessionStore().load()
        profileContext = ProfileTestContextSnapshot()
        URLProtocol.registerClass(OfflineAccountStub.self)
        OfflineAccountStub.requests = []

        let url = "https://\(OfflineAccountStub.host)"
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
        let profile = StoredProfile(from: Profile(id: profileID, name: "Viewer", isAdmin: true))
        defaults.set(try JSONEncoder().encode([profile]), forKey: "nuvio.profiles")

        manager = NuvioSyncManager(isEnabled: true, bootstrapRetryDelays: [0, 0])
        let profiles = ProfileViewModel(profileManager: try ProfileManager(baseDir: tempDir.path))
        manager.attach(authManager: AuthManager(), profileViewModel: profiles)
        try await waitForAFailedPull(after: 0)
        XCTAssertFalse(manager.isPullingAccountProfiles)
    }

    override func tearDown() async throws {
        // Also cancels the Continue Watching rebuild that removing a mark schedules.
        manager?.authStateChanged(.signedOut)
        manager = nil
        URLProtocol.unregisterClass(OfflineAccountStub.self)
        profileContext.restore()
        ProfileManagerTestDefaults.cleanIsolatedProfileScopes([profileID])
        WatchedStore.eraseProfile(profileID)
        UserDefaults.standard.removeObject(forKey: "nuvio.tv.sync.profileIndex.\(profileID)")
        SessionStore().clear()
        if let savedSession { SessionStore().save(savedSession) }
        for (key, value) in zip(defaultsKeys, savedDefaults) { UserDefaults.standard.set(value, forKey: key) }
        try FileManager.default.removeItem(at: tempDir)
    }

    func testNothingIsPushedOrQueuedWhileNoPullHasSucceeded() async throws {
        // A removed mark is sent as a delete.
        XCTAssertTrue(WatchedStore.remove(meta: NuvioMeta(id: "tt1", name: "Movie", type: "movie")))
        await sendLocalChanges()
        try await retryFirstPull()
        await sendLocalChanges()

        XCTAssertEqual(OfflineAccountStub.requests.filter(OfflineAccountStub.isWrite), [])
    }

    func testTheRetryNeverRaisesTheGate() async throws {
        var gateWasRaised = false
        let gate = manager.$isPullingAccountProfiles.sink { gateWasRaised = gateWasRaised || $0 }
        try await retryFirstPull()
        gate.cancel()

        XCTAssertFalse(gateWasRaised)
    }

    /// What a local edit asks for, then what leaving the app does. Settings are left out:
    /// their upload starts with a read, which fails here.
    private func sendLocalChanges() async {
        manager.schedulePush(scope: [.library, .watched], delay: 0)
        XCTAssertEqual(manager.pendingPushScopes, [])
        await manager.flushPendingPushesNow()
    }

    private func retryFirstPull() async throws {
        manager.lastCompletedPullAt = manager.lastCompletedPullAt.mapValues { $0.addingTimeInterval(-31) }
        let requestCount = OfflineAccountStub.requests.count
        manager.refreshAccountIfIdle()
        try await waitForAFailedPull(after: requestCount)
    }

    private func waitForAFailedPull(after requestCount: Int) async throws {
        for _ in 0..<1_000 {
            if OfflineAccountStub.requests.count > requestCount,
               NuvioSyncManager.accountSyncDiagnostic.hasPrefix("failed") { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("No pull failed: \(NuvioSyncManager.accountSyncDiagnostic)")
    }
}

/// Answers for the test account server on `URLSession.shared`: reads fail as without
/// network, writes succeed so that one never hides the next.
private final class OfflineAccountStub: URLProtocol {
    static let host = "account-test.invalid"
    private static let lock = NSLock()
    private static var names: [String] = []
    static var requests: [String] {
        get { lock.withLock { names } }
        set { lock.withLock { names = newValue } }
    }

    static func isWrite(_ name: String) -> Bool { name.hasPrefix("sync_push_") || name.hasPrefix("sync_delete_") }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let name = request.url!.lastPathComponent
        Self.lock.withLock { Self.names.append(name) }
        guard Self.isWrite(name) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
