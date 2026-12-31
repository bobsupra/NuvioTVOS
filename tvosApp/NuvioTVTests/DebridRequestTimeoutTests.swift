import XCTest
@testable import NuvioTV

/// A debrid host that stays silent must not hold the source picker for the system's default of
/// 60 s; a service that is only slow must still have its answer.
final class DebridRequestTimeoutTests: XCTestCase {
    private static let hash = "0123456789abcdef0123456789abcdef01234567"
    private let request = DebridRequest(
        infoHash: hash, fileIdx: nil, sources: [], filename: nil, season: nil, episode: nil
    )
    private let linkAnswers: [(kind: DebridProviderKind, answers: [String: String])] = [
        (.realDebrid, [
            "addMagnet": #"{"id":"T"}"#,
            "info/T": #"{"status":"downloaded","links":["https://rd.test/l"],"files":[{"id":1,"path":"/film.mkv","bytes":9}]}"#,
            "selectFiles": "{}",
            "unrestrict/link": #"{"download":"https://rd.test/film.mkv"}"#
        ]),
        (.torbox, [
            "createtorrent": #"{"success":true,"data":{"torrent_id":7}}"#,
            "mylist": #"{"success":true,"data":{"files":[{"id":1,"name":"film.mkv","size":9}]}}"#,
            "requestdl": #"{"success":true,"data":"https://tb.test/film.mkv"}"#
        ]),
        (.premiumize, [
            "directdl": #"{"status":"success","content":[{"path":"film.mkv","size":9,"link":"https://pm.test/film.mkv"}]}"#
        ])
    ]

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

    /// Each answer comes only once the host has answered for itself, past the time a silent one gets.
    func testASlowServiceStillGivesItsLink() async {
        for (kind, answers) in linkAnswers {
            DebridTimeoutURLProtocol.reset()
            DebridTimeoutURLProtocol.set(answers: answers, host: kind == .torbox ? .slowCutsProbe : .slow)
            let result = await resolver(kind, DebridPatience(quiet: 0, probe: 60)).resolve(request, apiKey: "key")
            guard case .success = result else { XCTFail("\(kind): \(result)"); continue }
            XCTAssertEqual(Set(DebridTimeoutURLProtocol.timeouts), [60], "\(kind): no shorter limit of its own")
            assertTheProbesCarryNoKey("\(kind)")
        }
    }

    func testASilentServiceIsGivenUp() async {
        for (kind, _) in linkAnswers {
            DebridTimeoutURLProtocol.reset()
            DebridTimeoutURLProtocol.set(answers: [:], host: .silent)
            let started = ContinuousClock.now
            let result = await resolver(kind, DebridPatience(quiet: 0, probe: 0.2)).resolve(request, apiKey: "key")
            guard case .error = result else { XCTFail("\(kind): \(result)"); continue }
            XCTAssertLessThan(ContinuousClock.now - started, .seconds(50), "\(kind)")
        }
    }

    func testASlowCacheCheckKeepsItsMarks() async {
        let answers = [
            "instantAvailability": #"{"\#(Self.hash)":{"rd":[{"1":{"filename":"film.mkv","filesize":9}}]}}"#,
            "checkcached": #"{"success":true,"data":{"\#(Self.hash)":{"name":"film.mkv","size":9}}}"#,
            "cache/check": #"{"status":"success","response":[true],"filename":["film.mkv"],"filesize":[9]}"#
        ]
        for provider in linkAnswers.map(\.kind) {
            DebridTimeoutURLProtocol.reset()
            DebridTimeoutURLProtocol.set(answers: answers, host: .slow)
            let service = LocalDebridService(session: Self.session(), patience: DebridPatience(quiet: 0, probe: 60))
            let status = await service.checkCached(provider: provider, apiKey: "key", hashes: [Self.hash])[Self.hash]
            guard case .cached = status else { XCTFail("\(provider): \(String(describing: status))"); continue }
            assertTheProbesCarryNoKey("\(provider)")
        }
    }

    func testASilentCacheCheckLeavesTheSourcesUnmarked() async {
        for provider in linkAnswers.map(\.kind) {
            DebridTimeoutURLProtocol.reset()
            DebridTimeoutURLProtocol.set(answers: [:], host: .silent)
            let service = LocalDebridService(session: Self.session(), patience: DebridPatience(quiet: 0, probe: 0.2))
            let started = ContinuousClock.now
            let status = await service.checkCached(provider: provider, apiKey: "key", hashes: [Self.hash])[Self.hash]
            guard case .unknown = status else { XCTFail("\(provider): \(String(describing: status))"); continue }
            XCTAssertLessThan(ContinuousClock.now - started, .seconds(50), "\(provider)")
        }
    }

    private func assertTheProbesCarryNoKey(_ kind: String) {
        let probes = DebridTimeoutURLProtocol.probes
        XCTAssertFalse(probes.isEmpty, kind)
        for probe in probes {
            XCTAssertNil(probe.url?.query, kind)
            XCTAssertNil(probe.value(forHTTPHeaderField: "Authorization"), kind)
        }
    }

    func testASilentHostHoldsALinkFifteenSecondsAndACheckEight() {
        XCTAssertEqual([RealDebridResolver().patience, TorboxResolver().patience, PremiumizeResolver().patience], [.link, .link, .link])
        XCTAssertEqual(LocalDebridService().patience, .cacheCheck)
        XCTAssertEqual(DebridPatience.link.quiet + DebridPatience.link.probe, 15)
        XCTAssertEqual(DebridPatience.cacheCheck.quiet + DebridPatience.cacheCheck.probe, 8)
    }

    private func resolver(_ kind: DebridProviderKind, _ patience: DebridPatience) -> DebridProvider {
        switch kind {
        case .realDebrid: return RealDebridResolver(session: Self.session(), patience: patience)
        case .torbox: return TorboxResolver(session: Self.session(), patience: patience)
        default: return PremiumizeResolver(session: Self.session(), patience: patience)
        }
    }

    private static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DebridTimeoutURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

/// Holds each request to the service. A slow host answers the probe, or cuts it, then the request
/// held, with the body whose key is in the URL; a silent one answers nothing.
private final class DebridTimeoutURLProtocol: URLProtocol, @unchecked Sendable {
    enum Host { case slow, slowCutsProbe, silent }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [String: String] = [:]
    nonisolated(unsafe) private static var host = Host.silent
    nonisolated(unsafe) private static var held: [DebridTimeoutURLProtocol] = []
    /// The probe can come in before the request itself.
    nonisolated(unsafe) private static var answeredProbes = 0
    nonisolated(unsafe) private static var recordedTimeouts: [TimeInterval] = []
    nonisolated(unsafe) private static var recordedProbes: [URLRequest] = []

    static var probes: [URLRequest] { lock.withLock { recordedProbes } }
    static var timeouts: [TimeInterval] { lock.withLock { recordedTimeouts } }
    static func set(answers: [String: String], host: Host) { lock.withLock { (self.answers, self.host) = (answers, host) } }
    static func reset() { lock.withLock { (answers, host, held, answeredProbes, recordedTimeouts, recordedProbes) = ([:], .silent, [], 0, [], []) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let isProbe = request.httpMethod == "HEAD"
        let (answersNow, service): (Bool, DebridTimeoutURLProtocol?) = Self.lock.withLock {
            if isProbe { Self.recordedProbes.append(request) } else { Self.recordedTimeouts.append(request.timeoutInterval) }
            guard Self.host != .silent else { return (false, nil) }
            if isProbe {
                if Self.held.isEmpty { Self.answeredProbes += 1; return (true, nil) }
                return (true, Self.held.removeFirst())
            }
            if Self.answeredProbes > 0 { Self.answeredProbes -= 1; return (true, nil) }
            Self.held.append(self)
            return (false, nil)
        }
        if answersNow { answer() }
        service?.answer()
    }

    private func answer() {
        let url = request.url!
        let (body, isCut) = Self.lock.withLock {
            (Self.answers.first { url.path.contains($0.key) }?.value ?? "", request.httpMethod == "HEAD" && Self.host == .slowCutsProbe)
        }
        if isCut {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { Self.lock.withLock { Self.held.removeAll { $0 === self } } }
}
