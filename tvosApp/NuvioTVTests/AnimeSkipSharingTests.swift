import XCTest
@testable import NuvioTV

/// The player asks Anime Skip when an episode loads and again once the length is known.
final class AnimeSkipSharingTests: XCTestCase {
    private var service: AnimeSkipService!

    override func setUp() {
        super.setUp()
        HeldAnimeSkipAnswers.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeldAnimeSkipAnswers.self]
        service = AnimeSkipService(session: URLSession(configuration: configuration))
    }

    func testTwoLookupsOfAnEpisodeAreOneRequestOfEachKind() async {
        let first = await lookUp(1, shows: 1)
        let second = await lookUp(1, shows: 2)
        HeldAnimeSkipAnswers.answer(.shows)
        await waitForRequests(.episodes, 2)
        HeldAnimeSkipAnswers.answer(.episodes)
        let starts = await [first.value, second.value]
        XCTAssertEqual(starts, [10, 10])
        XCTAssertEqual(HeldAnimeSkipAnswers.count(.shows), 1)
        XCTAssertEqual(HeldAnimeSkipAnswers.count(.episodes), 1)
    }

    func testTheRequestsOutliveTheCallerThatStartedThem() async {
        let first = await lookUp(1, shows: 1)
        first.cancel()
        let second = await lookUp(1, shows: 2)
        HeldAnimeSkipAnswers.answer(.shows)
        HeldAnimeSkipAnswers.answer(.episodes)
        let start = await second.value
        XCTAssertEqual(start, 10)
        XCTAssertEqual(HeldAnimeSkipAnswers.count(.shows), 1)
        XCTAssertEqual(HeldAnimeSkipAnswers.count(.episodes), 1)
    }

    func testACancelledCallerAsksNothingMore() async {
        let lookup = await lookUp(1, shows: 1)
        lookup.cancel()
        HeldAnimeSkipAnswers.answer(.shows)
        HeldAnimeSkipAnswers.answer(.episodes)
        _ = await lookup.value
        XCTAssertEqual(HeldAnimeSkipAnswers.count(.episodes), 0)
    }

    func testAnotherShowOrClientIDGetsItsOwnRequests() async {
        let first = await lookUp(1, shows: 1)
        let otherShow = await lookUp(2, shows: 2)
        let otherClient = await lookUp(1, clientID: "other", shows: 3)
        HeldAnimeSkipAnswers.answer(.shows)
        HeldAnimeSkipAnswers.answer(.episodes)
        let starts = await [first.value, otherShow.value, otherClient.value]
        XCTAssertEqual(starts, [10, 20, 10])
        XCTAssertEqual(HeldAnimeSkipAnswers.count(.shows), 3)
        XCTAssertEqual(HeldAnimeSkipAnswers.count(.episodes), 3)
    }

    /// A failure is not an answer: the next lookup asks again.
    func testAFailedRequestIsNotKept() async {
        HeldAnimeSkipAnswers.answer(.shows, status: 500)
        HeldAnimeSkipAnswers.answer(.episodes, status: 500)
        let withoutShows = await lookUp(1, shows: 1).value
        HeldAnimeSkipAnswers.answer(.shows)
        let withoutEpisodes = await lookUp(1, shows: 2).value
        HeldAnimeSkipAnswers.answer(.episodes)
        let start = await lookUp(1, shows: 2).value
        XCTAssertEqual([withoutShows, withoutEpisodes, start], [nil, nil, 10])
        XCTAssertEqual(HeldAnimeSkipAnswers.count(.shows), 2)
        XCTAssertEqual(HeldAnimeSkipAnswers.count(.episodes), 2)
    }

    /// The first request hung and gave up: the second lookup of the episode is the last one.
    func testTheSecondLookupAsksForItselfOnceASharedRequestFailed() async {
        let first = await lookUp(1, shows: 1)
        first.cancel()
        let second = await lookUp(1, shows: 2)
        await waitLonger(.shows, 1)
        HeldAnimeSkipAnswers.failWaiting()
        await waitLonger(.shows, 2)
        HeldAnimeSkipAnswers.answer(.shows)
        HeldAnimeSkipAnswers.answer(.episodes)
        let start = await second.value
        XCTAssertEqual(start, 10)
        XCTAssertEqual(HeldAnimeSkipAnswers.count(.shows), 2)
    }

    func testAFewShowsAreKept() async {
        HeldAnimeSkipAnswers.answer(.shows)
        HeldAnimeSkipAnswers.answer(.episodes)
        for show in [1, 2, 3, 4, 5, 6, 1, 7, 1] { _ = await lookUp(show, shows: 1).value }
        XCTAssertEqual(HeldAnimeSkipAnswers.count(.shows), 7)
        XCTAssertEqual(HeldAnimeSkipAnswers.count(.episodes), 8)
    }

    /// Starts a lookup, whose value is the opening's start, and leaves it a bounded time to make the `shows`th request for show ids.
    private func lookUp(_ aniListID: Int, clientID: String = "client", shows: Int) async -> Task<Double?, Never> {
        let lookup = Task { [service] in
            await service!.intervals(aniListID: aniListID, episode: 1, duration: nil, clientID: clientID).first?.startTime
        }
        await waitForRequests(.shows, shows)
        return lookup
    }

    private func waitLonger(_ kind: HeldAnimeSkipAnswers.Kind, _ count: Int) async {
        for _ in 0..<500 where HeldAnimeSkipAnswers.count(kind) < count { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func waitForRequests(_ kind: HeldAnimeSkipAnswers.Kind, _ count: Int) async {
        for _ in 0..<50 where HeldAnimeSkipAnswers.count(kind) < count {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Holds the answers of each kind until the test gives them, then answers at once. A show's opening starts at 10 times its number.
private final class HeldAnimeSkipAnswers: URLProtocol {
    enum Kind { case shows, episodes }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var received: [Kind] = []
    nonisolated(unsafe) private static var waiting: [(kind: Kind, request: HeldAnimeSkipAnswers)] = []
    nonisolated(unsafe) private static var statuses: [Kind: Int] = [:]

    static func count(_ kind: Kind) -> Int { lock.withLock { received.filter { $0 == kind }.count } }

    static func reset() {
        lock.withLock { (received, waiting, statuses) = ([], [], [:]) }
    }

    static func answer(_ kind: Kind, status: Int = 200) {
        let held = lock.withLock {
            statuses[kind] = status
            defer { waiting.removeAll { $0.kind == kind } }
            return waiting.filter { $0.kind == kind }
        }
        for (_, request) in held { request.answer(kind, status: status) }
    }

    /// Fails the requests waiting now; the next ones are held.
    static func failWaiting() {
        let held = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        for (kind, request) in held { request.answer(kind, status: 500) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let kind: Kind = query.contains("findShowsByExternalId") ? .shows : .episodes
        let status = Self.lock.withLock {
            Self.received.append(kind)
            if Self.statuses[kind] == nil { Self.waiting.append((kind, self)) }
            return Self.statuses[kind]
        }
        if let status { answer(kind, status: status) }
    }

    /// A URL protocol gets the body as a stream.
    private lazy var query: String = {
        let stream = request.httpBodyStream!
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let length = stream.read(&bytes, maxLength: bytes.count)
        return String(decoding: bytes.prefix(max(0, length)), as: UTF8.self)
    }()

    private func answer(_ kind: Kind, status: Int) {
        let show = Int(query.filter(\.isNumber))!
        let body = kind == .shows
            ? #"{"data":{"findShowsByExternalId":[{"id":"show\#(show)"}]}}"#
            : #"{"data":{"findEpisodesByShowId":[{"number":"1","timestamps":[{"at":\#(show * 10),"type":{"name":"Intro"}},{"at":90,"type":{"name":"Canon"}}]}]}}"#
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
