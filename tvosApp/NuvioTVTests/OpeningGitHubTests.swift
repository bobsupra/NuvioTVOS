import XCTest
@testable import NuvioTV

final class OpeningGitHubTests: XCTestCase {
    /// Answers in the given order, and keeps what it was asked.
    private actor Server {
        struct Request: Equatable { let method: String, path: String, token: String?, body: String }

        private var answers: [(Int, String)]
        private(set) var requests: [Request] = []
        private(set) var pauses: [TimeInterval] = []

        init(_ answers: [(Int, String)]) { self.answers = answers }

        func answer(_ request: URLRequest) throws -> (Data, Int) {
            requests.append(Request(
                method: request.httpMethod ?? "", path: request.url?.path ?? "",
                token: request.value(forHTTPHeaderField: "Authorization"), body: String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            ))
            guard !answers.isEmpty else { throw URLError(.notConnectedToInternet) }
            let next = answers.removeFirst()
            if next.0 == 0 { throw URLError(.timedOut) }
            return (Data(next.1.utf8), next.0)
        }

        func pause(_ seconds: TimeInterval) { pauses.append(seconds) }
    }

    private final class Kept: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: OpeningGitHub.Login]
        let logins = AccountLoginGenerations()

        init(_ value: OpeningGitHub.Login? = nil) { values = value.map { ["1": $0] } ?? [:] }

        var login: OpeningGitHub.Login? { login(of: "1") }
        func login(of profile: String) -> OpeningGitHub.Login? { lock.withLock { values[profile] } }
        func signOut() { logins.invalidate("1") { lock.withLock { values["1"] = nil } } }
        var store: OpeningGitHub.Store {
            .init(read: { self.login(of: $0) }, write: { new, profile in self.lock.withLock { self.values[profile] = new } })
        }
    }

    private let place = OpeningGitHub.Place(clientID: "Iv23.id", repository: "owner/openings")
    private let codeAnswer = #"{"device_code":"dev","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#
    private let tokenAnswer = #"{"access_token":"ghu_1","expires_in":28800,"refresh_token":"ghr_1","token_type":"bearer","scope":""}"#

    private func gitHub(_ server: Server, _ kept: Kept) -> OpeningGitHub {
        OpeningGitHub(place: place, store: kept.store, logins: kept.logins, fetch: { try await server.answer($0) }, pause: { await server.pause($0) })
    }

    private func login(expiresIn seconds: TimeInterval? = 3600, refresh: String? = "ghr_0") -> OpeningGitHub.Login {
        .init(userName: "viewer", token: "ghu_0", refreshToken: refresh, expiresAt: seconds.map { Date().addingTimeInterval($0) })
    }

    private func contribution(signature: Data = Data([0xFF, 0xEF, 0xBE])) throws -> Data {
        let one = OpeningContribution(
            app: "3.7", show: "mal-52991", season: 1, episode: 4, ids: ["mal": "52991"], title: "A ``` @name", size: 1000, duration: 1440,
            opening: .init(start: 60, end: 150, source: "sound"),
            themes: [.init(kind: .opening, link: URL(string: "https://a.animethemes.moe/OP1.ogg")!, episodes: ["1-"], seconds: 90, signature: signature)]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(one)
    }

    // MARK: Signing in

    func testSigningInWaitsForTheCodeToBeEntered() async throws {
        let server = Server([
            (200, codeAnswer), (200, #"{"error":"authorization_pending"}"#), (0, ""), (200, #"{"error":"slow_down","interval":10}"#),
            (200, tokenAnswer), (502, ""), (200, #"{"login":"viewer","id":1}"#)
        ])
        let kept = Kept(), gitHub = gitHub(server, kept)
        let code = try await gitHub.code()
        XCTAssertEqual(code.userCode, "WDJB-MJHT")
        let login = try await gitHub.signIn(with: code, for: "1")
        XCTAssertEqual(login.userName, "viewer")
        XCTAssertEqual(kept.login, login)
        XCTAssertEqual(login.refreshToken, "ghr_1")
        let pauses = await server.pauses, requests = await server.requests
        XCTAssertEqual(pauses, [5, 5, 5, 10, 2])
        XCTAssertEqual(requests.map(\.path), ["/login/device/code"] + Array(repeating: "/login/oauth/access_token", count: 4) + ["/user", "/user"])
        XCTAssertEqual(requests[0].body, "client_id=Iv23.id")
        XCTAssertEqual(requests[1].body, "client_id=Iv23.id&device_code=dev&grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code")
        XCTAssertEqual(requests.last?.token, "Bearer ghu_1")
    }

    func testARefusedOrExpiredCodeSignsNobodyIn() async throws {
        for (answer, expected) in [("access_denied", OpeningGitHub.SignInError.denied), ("expired_token", .expired), ("device_flow_disabled", .noAnswer)] {
            let kept = Kept(), gitHub = gitHub(Server([(200, codeAnswer), (200, #"{"error":"\#(answer)"}"#)]), kept)
            let code = try await gitHub.code()
            do {
                _ = try await gitHub.signIn(with: code, for: "1")
                XCTFail(answer)
            } catch { XCTAssertEqual(error as? OpeningGitHub.SignInError, expected, answer) }
            XCTAssertNil(kept.login)
        }
        do {
            _ = try await gitHub(Server([(500, "")]), Kept()).code()
            XCTFail("no code")
        } catch { XCTAssertEqual(error as? OpeningGitHub.SignInError, .noAnswer) }
    }

    // MARK: Sending

    func testAFindingIsAnIssueTheViewerCloses() async throws {
        let server = Server([(201, #"{"number":7,"state":"open"}"#), (200, "{}")])
        let data = try contribution()
        let answer = await gitHub(server, Kept(login())).send(data, from: "1")
        guard case .accepted = answer else { return XCTFail("\(answer)") }
        let requests = await server.requests
        XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, ["POST /repos/owner/openings/issues", "PATCH /repos/owner/openings/issues/7"])
        XCTAssertEqual(requests.map(\.token), ["Bearer ghu_0", "Bearer ghu_0"])
        let issue = try JSONDecoder().decode(OpeningGitHub.Issue.self, from: Data(requests[0].body.utf8))
        // `tools/take-contributions.py` in the database looks for exactly this.
        XCTAssertEqual(issue.title, "Opening: mal-52991 S01E04")
        let block = try XCTUnwrap(issue.body.components(separatedBy: "```json\n").last?.components(separatedBy: "\n```\n").first)
        XCTAssertEqual(Data(block.utf8), data)
        XCTAssertFalse(block.contains("\\/"), "GitHub counts every character")
    }

    func testAnExpiredLoginIsRenewed() async throws {
        let renewed = #"{"access_token":"ghu_2","expires_in":28800,"refresh_token":"ghr_2"}"#
        // It says so itself, or GitHub does.
        for (login, before) in [(login(expiresIn: -5), []), (login(), [(401, "{}")])] {
            let server = Server(before + [(200, renewed), (201, #"{"number":7}"#), (200, "{}")]), kept = Kept(login)
            let answer = await gitHub(server, kept).send(try contribution(), from: "1")
            guard case .accepted = answer else { return XCTFail("\(answer)") }
            XCTAssertEqual(kept.login?.token, "ghu_2")
            XCTAssertEqual(kept.login?.refreshToken, "ghr_2")
            XCTAssertEqual(kept.login?.userName, "viewer")
            let requests = await server.requests
            XCTAssertEqual(requests[before.count].body, "client_id=Iv23.id&grant_type=refresh_token&refresh_token=ghr_0")
            XCTAssertEqual(requests.last?.token, "Bearer ghu_2")
        }
    }

    func testWithoutALoginItWaits() async throws {
        let data = try contribution()
        func sent(_ answers: [(Int, String)], _ kept: Kept) async -> OpeningShare.Answer { await gitHub(Server(answers), kept).send(data, from: "1") }
        func waits(_ answer: OpeningShare.Answer, line: UInt = #line) {
            guard case .notNow = answer else { return XCTFail("\(answer)", line: line) }
        }
        waits(await sent([], Kept()))
        // The permission was taken back at GitHub.
        let gone = Kept(login(expiresIn: -5))
        waits(await sent([(200, #"{"error":"bad_refresh_token"}"#)], gone))
        XCTAssertNil(gone.login)
        // No connection is no reason to sign out.
        for answers in [[], [(503, "")], [(429, "")]] as [[(Int, String)]] {
            let kept = Kept(login(expiresIn: -5))
            waits(await sent(answers, kept))
            XCTAssertNotNil(kept.login)
        }
        for status in [0, 403, 429, 500] { waits(await sent([(status, "{}")], Kept(login()))) }
        for status in [404, 410, 422] {
            guard case .refused = await sent([(status, "{}")], Kept(login())) else { return XCTFail("\(status)") }
        }
    }

    /// Profile ids come back with somebody else: a late answer mustn't leave them the old account.
    func testAnAnswerAfterSigningOutBringsNothingBack() async throws {
        let kept = Kept(login(expiresIn: -5)), server = Server([(200, tokenAnswer)])
        let renewing = OpeningGitHub(place: place, store: kept.store, logins: kept.logins, fetch: { request in
            kept.signOut()
            return try await server.answer(request)
        })
        guard case .notNow = await renewing.send(try contribution(), from: "1") else { return XCTFail("sent") }
        XCTAssertNil(kept.login)

        let answers = Server([(200, codeAnswer), (200, tokenAnswer), (200, #"{"login":"viewer","id":1}"#)])
        let signingIn = OpeningGitHub(place: place, store: kept.store, logins: kept.logins, fetch: { request in
            if request.url?.path == "/user" { kept.signOut() }
            return try await answers.answer(request)
        }, pause: { _ in })
        let code = try await signingIn.code()
        do {
            _ = try await signingIn.signIn(with: code, for: "1")
            XCTFail("signed in")
        } catch {}
        XCTAssertNil(kept.login)
    }

    func testOneProfilesFindingIsNeverSentFromAnother() async throws {
        let server = Server([]), kept = Kept(login())
        guard case .notNow = await gitHub(server, kept).send(try contribution(), from: "2") else { return XCTFail("sent") }
        let requests = await server.requests
        XCTAssertEqual(requests, [])
    }

    func testWhatGitHubWouldNotTakeIsNotSent() async throws {
        let server = Server([])
        let answer = await gitHub(server, Kept(login())).send(try contribution(signature: Data(count: 60_000)), from: "1")
        guard case .refused = answer else { return XCTFail("\(answer)") }
        let requests = await server.requests
        XCTAssertEqual(requests, [])
        // Two usual fingerprints wouldn't fit together, so each goes alone.
        var one = try JSONDecoder().decode(OpeningContribution.self, from: contribution())
        one.themes.append(one.themes[0])
        XCTAssertEqual(one.parts.map(\.themes.count), [0, 1, 1])
        XCTAssertEqual(one.parts.map { $0.opening != nil }, [true, false, false])
    }
}
