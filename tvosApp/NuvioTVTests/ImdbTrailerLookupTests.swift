import XCTest
@testable import NuvioTV

/// A title IMDb has no answer for is left alone for five minutes, so a lookup that was only
/// cancelled (the viewer left Details, or opened the fullscreen trailer) must not count as one.
final class ImdbTrailerLookupTests: XCTestCase {
    private var resolver: YouTubeTrailerResolver!

    override func setUp() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImdbStub.self]
        resolver = YouTubeTrailerResolver(session: URLSession(configuration: configuration))
    }

    override func tearDown() {
        ImdbStub.onRequest = nil
    }

    func testCancelledLookupIsAskedAgain() async {
        let resolver = resolver!
        let started = expectation(description: "request started")
        ImdbStub.onRequest = { _ in started.fulfill() }
        let lookup = Task { await resolver.resolveImdbTrailer(imdbId: "tt1234567", preferredLanguage: "en-US") }
        await fulfillment(of: [started], timeout: 5)
        lookup.cancel()
        let cancelled = await lookup.value
        XCTAssertNil(cancelled)

        ImdbStub.onRequest = { $0.answer(200, Self.trailer) }
        let source = await resolver.resolveImdbTrailer(imdbId: "tt1234567", preferredLanguage: "en-US")

        XCTAssertEqual(source?.videoUrl, "https://imdb.test/trailer.mp4")
    }

    func testFailedLookupIsNotAskedAgainRightAway() async {
        ImdbStub.onRequest = { $0.answer(503, "") }
        let failed = await resolver.resolveImdbTrailer(imdbId: "tt1234567", preferredLanguage: "en-US")
        XCTAssertNil(failed)

        ImdbStub.onRequest = { $0.answer(200, Self.trailer) }
        let source = await resolver.resolveImdbTrailer(imdbId: "tt1234567", preferredLanguage: "en-US")

        XCTAssertNil(source)
    }

    private static let trailer = """
    {"data":{"title":{"id":"tt1234567","latestTrailer":{"id":"vi1","name":{"value":"Official Trailer"},
    "playbackURLs":[{"url":"https://imdb.test/trailer.mp4","videoMimeType":"MP4","videoDefinition":"DEF_1080p"}]}}}}
    """
}

/// Hands each request to `onRequest`; one it does not answer stays pending until cancelled.
private final class ImdbStub: URLProtocol {
    static var onRequest: ((ImdbStub) -> Void)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.onRequest?(self) }
    override func stopLoading() {}

    func answer(_ status: Int, _ body: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
