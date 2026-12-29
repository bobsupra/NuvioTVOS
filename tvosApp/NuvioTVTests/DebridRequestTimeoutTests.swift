import XCTest
@testable import NuvioTV

/// A debrid host that stays silent must not hold the source picker for the system's default of 60 s.
final class DebridRequestTimeoutTests: XCTestCase {
    private static let hash = "0123456789abcdef0123456789abcdef01234567"
    private let request = DebridRequest(
        infoHash: hash, fileIdx: nil, sources: [], filename: nil, season: nil, episode: nil
    )

    override func setUp() async throws {
        try await super.setUp()
        DebridTimeoutURLProtocol.reset()
        await LocalDebridService.resetRealDebridAvailabilityCacheForTesting()
    }

    override func tearDown() async throws {
        DebridTimeoutURLProtocol.reset()
        await LocalDebridService.resetRealDebridAvailabilityCacheForTesting()
        try await super.tearDown()
    }

    func testRealDebridLinkRequestsWaitFifteenSeconds() async {
        DebridTimeoutURLProtocol.answers = [
            "addMagnet": #"{"id":"T"}"#,
            "info/T": #"{"status":"downloaded","links":["https://rd.test/l"],"files":[{"id":1,"path":"/film.mkv","bytes":9}]}"#,
            "unrestrict/link": #"{"download":"https://rd.test/film.mkv"}"#
        ]
        await assertResolves(RealDebridResolver(session: Self.session()), requests: 5)
    }

    func testTorboxLinkRequestsWaitFifteenSeconds() async {
        DebridTimeoutURLProtocol.answers = [
            "createtorrent": #"{"success":true,"data":{"torrent_id":7}}"#,
            "mylist": #"{"success":true,"data":{"files":[{"id":1,"name":"film.mkv","size":9}]}}"#,
            "requestdl": #"{"success":true,"data":"https://tb.test/film.mkv"}"#
        ]
        await assertResolves(TorboxResolver(session: Self.session()), requests: 3)
    }

    func testPremiumizeLinkRequestWaitsFifteenSeconds() async {
        DebridTimeoutURLProtocol.answers = [
            "directdl": #"{"status":"success","content":[{"path":"film.mkv","size":9,"link":"https://pm.test/film.mkv"}]}"#
        ]
        await assertResolves(PremiumizeResolver(session: Self.session()), requests: 1)
    }

    func testCacheChecksWaitEightSeconds() async {
        let service = LocalDebridService(session: Self.session())
        for provider in [DebridProviderKind.realDebrid, .torbox, .premiumize] {
            DebridTimeoutURLProtocol.reset()
            _ = await service.checkCached(provider: provider, apiKey: "key", hashes: [Self.hash])
            XCTAssertEqual(DebridTimeoutURLProtocol.timeouts, [8], provider.rawValue)
        }
    }

    private func assertResolves(
        _ provider: DebridProvider, requests: Int, file: StaticString = #filePath, line: UInt = #line
    ) async {
        let result = await provider.resolve(request, apiKey: "key")
        guard case .success = result else { return XCTFail("\(result)", file: file, line: line) }
        XCTAssertEqual(
            DebridTimeoutURLProtocol.timeouts, Array(repeating: 15, count: requests), file: file, line: line
        )
    }

    private static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DebridTimeoutURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

/// Records each request's time limit and answers with the body whose key is in the URL.
private final class DebridTimeoutURLProtocol: URLProtocol {
    static var answers: [String: String] = [:]
    static var timeouts: [TimeInterval] = []

    static func reset() {
        answers = [:]
        timeouts = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.timeouts.append(request.timeoutInterval)
        let body = Self.answers.first { url.path.contains($0.key) }?.value ?? "{}"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
