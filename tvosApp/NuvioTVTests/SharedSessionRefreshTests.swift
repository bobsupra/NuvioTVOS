import XCTest
@testable import NuvioTV

/// What a session check answers when another caller shares its refresh of the expired session.
@MainActor
final class SharedSessionRefreshTests: XCTestCase {
    private let defaultsKeys = ["nuvio.auth.installMarker", "nuvio.auth.serverConfiguration", "nuvio.auth.skippedLogin"]
    private var savedDefaults: [Any?] = []
    private var savedSession: AuthSession?

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = defaultsKeys.map { defaults.object(forKey: $0) }
        savedSession = SessionStore().load()
        ServerConfigurationStore().save(ServerConfiguration(
            backendURL: AccountServerStub.url,
            publishableKey: "key",
            capabilities: ServerCapabilities(emailPasswordAuth: true)
        ))
        // Without the marker, `AuthManager` drops the session as a leftover of a deleted app.
        defaults.set(true, forKey: "nuvio.auth.installMarker")
        // The legacy key: the test host's keychain can refuse writes.
        SessionStore().clear()
        let expired = AuthSession(
            accessToken: "expired", refreshToken: "r", userId: "user", expiresAt: 0, backendIdentity: AccountServerStub.url
        )
        defaults.set(try JSONEncoder().encode(expired), forKey: "nuvio.auth.session")
        AccountServerStub.refreshStatus = 200
        AccountServerStub.beforeRefreshAnswer = nil
        AccountServerStub.refreshes = 0
        URLProtocol.registerClass(AccountServerStub.self)
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(AccountServerStub.self)
        SessionStore().clear()
        if let savedSession { SessionStore().save(savedSession) }
        for (key, value) in zip(defaultsKeys, savedDefaults) { UserDefaults.standard.set(value, forKey: key) }
    }

    /// `AuthManager()` queues the launch restore's refresh on the main actor. The check starts the refresh
    /// before that runs, so the restore joins it, and the caller that joined last resumes first.
    func testCheckReturnsTheSessionTheRestoreAppliedFirst() async {
        let manager = AuthManager()
        let session = await manager.validSessionForSync(validateWithServer: true)

        XCTAssertEqual(session?.accessToken, "fresh")
        XCTAssertEqual(manager.currentSessionForSync()?.accessToken, "fresh")
        XCTAssertEqual(AccountServerStub.refreshes, 1, "the restore shares the check's refresh")
    }

    /// A push asks without the check: it used to go out with the expired token.
    func testPushGetsTheSessionTheRestoreAppliedFirst() async {
        let session = await AuthManager().validSessionForSync()

        XCTAssertEqual(session?.accessToken, "fresh")
    }

    func testCheckStillFailsWhenTheRefreshFails() async {
        for status in [400, 500] {
            AccountServerStub.refreshStatus = status
            let manager = AuthManager()
            let session = await manager.validSessionForSync(validateWithServer: true)

            XCTAssertNil(session, "\(status)")
            XCTAssertEqual(manager.sessionNeedsReauthentication, status == 400, "\(status)")
        }
    }

    func testCheckDoesNotReturnAnotherAccountSignedInMeanwhile() async {
        let manager = AuthManager()
        AccountServerStub.beforeRefreshAnswer = { await manager.signIn(email: "other@example.com", password: "p") }
        let session = await manager.validSessionForSync(validateWithServer: true)

        XCTAssertNil(session)
        XCTAssertEqual(manager.currentSessionForSync()?.userId, "other")
    }
}

/// Answers for the test account server on `URLSession.shared`. It refuses the expired access token.
private final class AccountServerStub: URLProtocol {
    static let url = "https://account-shared-refresh.invalid"
    static var refreshStatus = 200
    static var beforeRefreshAnswer: (@MainActor () async -> Void)?
    static var refreshes = 0

    override class func canInit(with request: URLRequest) -> Bool { request.url?.absoluteString.hasPrefix(url) == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        if request.url!.query?.contains("grant_type=refresh_token") == true {
            Task { @MainActor in
                Self.refreshes += 1
                await Self.beforeRefreshAnswer?()
                answer(Self.refreshStatus, #"{"access_token": "fresh", "refresh_token": "r2", "user": {"id": "user"}}"#)
            }
        } else if request.url!.lastPathComponent == "token" {
            answer(200, #"{"access_token": "other", "refresh_token": "r3", "user": {"id": "other"}}"#)
        } else {
            let isExpired = request.value(forHTTPHeaderField: "Authorization") == "Bearer expired"
            answer(isExpired ? 403 : 200, #"{"id": "user"}"#)
        }
    }

    private func answer(_ status: Int, _ body: String) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
