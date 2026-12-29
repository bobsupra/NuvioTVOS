import UIKit
import XCTest
@testable import NuvioTV

/// Each cache of decoded images gives its images back on the system's memory warning, and an
/// image asked for again afterwards is loaded again: a new object, not the one kept before.
@MainActor
final class ImageCacheMemoryWarningTests: XCTestCase {
    private let source = FileManager.default.temporaryDirectory
        .appendingPathComponent("ImageCacheMemoryWarningTests-\(UUID().uuidString).png")
    private let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
        UIColor.red.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }

    override func setUpWithError() throws {
        try XCTUnwrap(picture.pngData()).write(to: source)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: source)
    }

    private func postMemoryWarning() {
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    func testAvatarsAreReleasedAndLoadedAgain() async throws {
        let cache = ProfileAvatarCache.shared
        let loaded = await cache.fetchImage(for: source)
        let first = try XCTUnwrap(loaded)
        XCTAssertTrue(cache.image(for: source) === first)

        postMemoryWarning()
        XCTAssertEqual(ProfileAvatarCache.telemetryMetrics().count, 0)
        let reloaded = await cache.fetchImage(for: source)
        XCTAssertFalse(try XCTUnwrap(reloaded) === first)
    }

    func testAnimatedPicturesAreReleasedAndLoadedAgain() async throws {
        let cache = AnimatedGIFCache.shared
        let loaded = await cache.load(url: source)
        let first = try XCTUnwrap(loaded)
        XCTAssertTrue(cache.image(for: source) === first)

        postMemoryWarning()
        XCTAssertNil(cache.image(for: source))
        let reloaded = await cache.load(url: source)
        XCTAssertFalse(try XCTUnwrap(reloaded) === first)
    }

    func testChannelLogosAreReleasedAndLoadedAgain() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LogoURLProtocolStub.self]
        LogoURLProtocolStub.body = try Data(contentsOf: source)
        let cache = IPTVLogoImageCache(session: URLSession(configuration: configuration))
        let url = try XCTUnwrap(URL(string: "https://logos.invalid/channel.png"))
        let first = await cache.loadImage(for: url, maxPixelSize: 96)
        XCTAssertNotNil(first)
        XCTAssertTrue(cache.cachedImage(for: url) === first)

        postMemoryWarning()
        XCTAssertNil(cache.cachedImage(for: url))
        let reloaded = await cache.loadImage(for: url, maxPixelSize: 96)
        XCTAssertNotNil(reloaded)
    }

    func testStreamBadgesAreReleasedAndLoadedAgain() async {
        let store = StreamBadgeImageStore(directory: nil)
        let first = await store.image(for: source)
        XCTAssertNotNil(first)
        XCTAssertTrue(store.cachedImage(for: source) === first)

        postMemoryWarning()
        XCTAssertNil(store.cachedImage(for: source))
        let reloaded = await store.image(for: source)
        XCTAssertNotNil(reloaded)
    }

    func testBlurredBackdropsAreReleasedAndDrawnAgain() async throws {
        let drawn = await TvDetailsBlurredBackdrop.image(for: source, from: picture)
        let first = try XCTUnwrap(drawn)
        let kept = await TvDetailsBlurredBackdrop.image(for: source, from: picture)
        XCTAssertTrue(kept === first)

        postMemoryWarning()
        let redrawn = await TvDetailsBlurredBackdrop.image(for: source, from: picture)
        XCTAssertFalse(try XCTUnwrap(redrawn) === first)
    }
}

private final class LogoURLProtocolStub: URLProtocol {
    static var body = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
