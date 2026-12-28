import os
import SwiftUI
import XCTest
@testable import NuvioTV

/// Details shows a logo that is already decoded in memory (Home usually has it) in its first
/// frame, and loads any other one through the same cache.
@MainActor
final class DetailsLogoFirstFrameTests: XCTestCase {
    private var window: UIWindow!

    override func setUp() async throws {
        LogoStub.requests.withLock { $0 = 0 }
        URLProtocol.registerClass(LogoStub.self)
        BackdropImageCache.shared.purge()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
    }

    override func tearDown() async throws {
        window.isHidden = true
        window = nil
        URLProtocol.unregisterClass(LogoStub.self)
        BackdropImageCache.shared.purge()
    }

    func testALogoInMemoryIsInTheFirstFrameAndNotRequestedAgain() async throws {
        let held = await BackdropImageCache.shared.image(for: URL(string: "https://logo.test/a.png")!, minimumBytes: 0)
        XCTAssertNotNil(held)

        show("https://logo.test/a.png")
        XCTAssertTrue(try showsLogo(), "The first frame shows the title's name")
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertTrue(try showsLogo())
        }
        XCTAssertEqual(LogoStub.requests.withLock { $0 }, 1, "Only Home's own request")
    }

    func testALogoNotInMemoryIsLoadedThroughTheCacheUnderTheName() async throws {
        show("https://logo.test/a.png")
        XCTAssertFalse(try showsLogo())
        for _ in 0..<100 where try !showsLogo() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(try showsLogo())
        XCTAssertNotNil(BackdropImageCache.shared.cachedImage(for: URL(string: "https://logo.test/a.png")!))
        XCTAssertEqual(LogoStub.requests.withLock { $0 }, 1)

        // The full metadata can bring another address: the earlier logo does not stand in for it.
        show("https://logo.test/missing.png")
        for _ in 0..<100 where LogoStub.requests.withLock({ $0 }) < 2 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(LogoStub.requests.withLock { $0 }, 2)
        XCTAssertFalse(try showsLogo())
    }

    private func show(_ logo: String) {
        let page = TvDetailsLogo(meta: NuvioMeta(id: "synthetic:logo", name: "Film", logoUrl: logo, type: "movie"))
        if let host = window.rootViewController as? UIHostingController<TvDetailsLogo> {
            host.rootView = page
        } else {
            window.rootViewController = UIHostingController(rootView: page)
            window.isHidden = false
        }
    }

    /// The stub's logo is plain red and the title's name is white: the screen averaged to one pixel tells them apart.
    private func showsLogo() throws -> Bool {
        let screen = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.interpolationQuality = .high
        context?.draw(try XCTUnwrap(screen.cgImage), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Int(pixel[0]) > Int(pixel[1]) + 3
    }
}

private final class LogoStub: URLProtocol {
    static let requests = OSAllocatedUnfairLock(initialState: 0)

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "logo.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.withLock { $0 += 1 }
        let status = request.url!.lastPathComponent == "missing.png" ? 404 : 200
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: png)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
