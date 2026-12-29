import XCTest
@testable import NuvioTV

/// How long the account requests sent before the profile list wait for a silent server.
@MainActor
final class AccountRequestTimeLimitTests: XCTestCase {
    private let defaultsKeys = ["nuvio.auth.installMarker", "nuvio.auth.serverConfiguration", "nuvio.auth.skippedLogin"]
    private let session = AuthSession(
        accessToken: "a", refreshToken: "r", userId: "user", backendIdentity: AccountServerStub.url
    )
    private var savedDefaults: [Any?] = []
    private var savedSession: AuthSession?

    override func setUp() async throws {
        savedDefaults = defaultsKeys.map { UserDefaults.standard.object(forKey: $0) }
        savedSession = SessionStore().load()
        ServerConfigurationStore().save(
            ServerConfiguration(backendURL: AccountServerStub.url, publishableKey: "key", capabilities: ServerCapabilities())
        )
        AccountServerStub.timeouts = [:]
        URLProtocol.registerClass(AccountServerStub.self)
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(AccountServerStub.self)
        SessionStore().clear()
        if let savedSession { SessionStore().save(savedSession) }
        for (key, value) in zip(defaultsKeys, savedDefaults) { UserDefaults.standard.set(value, forKey: key) }
    }

    func testSessionCheckWaitsTwentySecondsAndRefreshSixty() async throws {
        // Without the marker, `AuthManager` drops the session as a leftover of a deleted app.
        UserDefaults.standard.set(true, forKey: "nuvio.auth.installMarker")
        // The legacy key: the test host's keychain can refuse writes.
        SessionStore().clear()
        UserDefaults.standard.set(try JSONEncoder().encode(session), forKey: "nuvio.auth.session")

        let manager = AuthManager()
        _ = await manager.refreshSessionForSync()
        _ = await manager.validSessionForSync(validateWithServer: true)

        XCTAssertEqual(AccountServerStub.timeouts, ["token": 60, "user": 20])
    }

    /// The TV sign-in reads the same `user` address as the session check.
    func testSignInKeepsSixtySeconds() async throws {
        _ = try await AuthService().exchangeTvLoginSession(accessToken: "a", code: "c", deviceNonce: "n")
        _ = try await AuthService().signInWithEmail(email: "viewer@example.com", password: "p")

        XCTAssertEqual(AccountServerStub.timeouts, ["tv-logins-exchange": 60, "user": 60, "token": 60])
    }

    func testDeviceRegistrationWaitsTwentySeconds() async throws {
        try await NuvioAPIClient().registerCurrentDevice(session: session)

        XCTAssertEqual(AccountServerStub.timeouts, ["register_current_device": 20])
    }
}

/// Answers for the test account server on `URLSession.shared` and keeps the time limit of each request.
private final class AccountServerStub: URLProtocol {
    static let url = "https://account-time-limit.invalid"
    private static let lock = NSLock()
    private static var limits: [String: TimeInterval] = [:]
    static var timeouts: [String: TimeInterval] {
        get { lock.withLock { limits } }
        set { lock.withLock { limits = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.absoluteString.hasPrefix(url) == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.lock.withLock { Self.limits[request.url!.lastPathComponent] = request.timeoutInterval }
        let answer = #"{"access_token": "fresh", "refresh_token": "r2", "id": "user", "user": {"id": "user"}}"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
