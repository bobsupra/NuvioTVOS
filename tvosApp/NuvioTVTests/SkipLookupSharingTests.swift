import XCTest
@testable import NuvioTV

/// The player looks an episode's skip segments up when it loads and again once the length is known.
final class SkipLookupSharingTests: XCTestCase {
    private var service: IntroDBSkipService!

    override func setUp() {
        super.setUp()
        HeldSkipAnswers.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeldSkipAnswers.self]
        service = IntroDBSkipService(session: URLSession(configuration: configuration))
    }

    func testTwoLookupsOfAnEpisodeAreOneRequest() async {
        let first = await lookUp(episode: 1, requests: 1)
        let second = await lookUp(episode: 1, requests: 2)
        HeldSkipAnswers.answerAll()
        let starts = await [first.value, second.value]
        XCTAssertEqual(starts, [10, 10])
        XCTAssertEqual(HeldSkipAnswers.requests.count, 1)
    }

    func testTheRequestOutlivesTheCallerThatStartedIt() async {
        let first = await lookUp(episode: 1, requests: 1)
        first.cancel()
        let second = await lookUp(episode: 1, requests: 2)
        HeldSkipAnswers.answerAll()
        let start = await second.value
        XCTAssertEqual(start, 10)
        XCTAssertEqual(HeldSkipAnswers.requests.count, 1)
    }

    func testAnotherEpisodeGetsItsOwnRequest() async {
        let first = await lookUp(episode: 1, requests: 1)
        let other = await lookUp(episode: 2, requests: 2)
        HeldSkipAnswers.answerAll()
        let starts = await [first.value, other.value]
        XCTAssertEqual(starts, [10, 20])
        XCTAssertEqual(HeldSkipAnswers.requests.count, 2)
    }

    /// A failure is not an answer: the next lookup asks again.
    func testAFailedRequestIsNotKept() async {
        let first = await lookUp(episode: 1, requests: 1)
        HeldSkipAnswers.answerAll(status: 500)
        let failed = await first.value
        XCTAssertNil(failed)
        HeldSkipAnswers.reset()
        let second = await lookUp(episode: 1, requests: 1)
        HeldSkipAnswers.answerAll()
        let start = await second.value
        XCTAssertEqual(start, 10)
    }

    /// The first request hung and gave up: the second lookup of the episode is the last one, and
    /// its failure left the episode without its skip button.
    func testTheSecondLookupAsksForItselfOnceTheSharedRequestFailed() async {
        let first = await lookUp(episode: 1, requests: 1)
        first.cancel()
        let second = await lookUp(episode: 1, requests: 2)
        for _ in 0..<500 where HeldSkipAnswers.requests.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
        HeldSkipAnswers.failWaiting()
        for _ in 0..<500 where HeldSkipAnswers.requests.count < 2 { try? await Task.sleep(for: .milliseconds(20)) }
        HeldSkipAnswers.answerAll()
        let start = await second.value
        XCTAssertEqual(start, 10)
        XCTAssertEqual(HeldSkipAnswers.requests.count, 2)
    }

    /// A slow answer must still give the episode its Skip button.
    func testASlowAnswerIsWaitedFor() async {
        let lookup = await lookUp(episode: 1, requests: 1)
        HeldSkipAnswers.answerAll()
        _ = await lookup.value
        XCTAssertEqual(HeldSkipAnswers.requests.first?.timeoutInterval, 60)
    }

    /// Starts a lookup, whose value is the intro's start, and leaves it a bounded time to make the `requests`th request.
    private func lookUp(episode: Int, requests: Int) async -> Task<Double?, Never> {
        let lookup = Task { [service] in
            await service!.intervals(imdbId: "tt1234567", season: 1, episode: episode).first?.startTime
        }
        for _ in 0..<50 where HeldSkipAnswers.requests.count < requests {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return lookup
    }
}

/// Holds the answers until the test gives them, then answers at once. An episode's intro starts at 10 times its number.
private final class HeldSkipAnswers: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var received: [URLRequest] = []
    nonisolated(unsafe) private static var waiting: [HeldSkipAnswers] = []
    nonisolated(unsafe) private static var status: Int?

    static var requests: [URLRequest] { lock.withLock { received } }

    static func reset() {
        lock.withLock { (received, waiting, status) = ([], [], nil) }
    }

    static func answerAll(status: Int = 200) {
        let held = lock.withLock {
            self.status = status
            return waiting
        }
        for request in held { request.answer(status: status) }
    }

    /// Fails the requests waiting now; the next ones are held.
    static func failWaiting() {
        let held = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        for request in held { request.answer(status: 500) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let status = Self.lock.withLock {
            Self.received.append(request)
            if Self.status == nil { Self.waiting.append(self) }
            return Self.status
        }
        if let status { answer(status: status) }
    }

    private func answer(status: Int) {
        let episode = request.url!.query()!.contains("episode=2") ? 2 : 1
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"intro":{"start_sec":\#(episode * 10),"end_sec":90}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
