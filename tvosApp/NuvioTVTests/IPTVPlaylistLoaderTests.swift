import XCTest
@testable import NuvioTV

final class IPTVPlaylistLoaderTests: XCTestCase {
    private let base = URL(string: "https://example.test/redirected/list.m3u")!

    func testValidPlaylistUsesFinalURLForRelativeStreams() throws {
        let text = "#EXTM3U\n#EXTINF:-1,News\nchannel.m3u8"
        let channels = try IPTVPlaylistLoader.parse(data: Data(text.utf8), sourceID: "fixture", baseURL: base)
        XCTAssertEqual(channels.first?.streamURL.absoluteString, "https://example.test/redirected/channel.m3u8")
    }

    func testInvalidPlaylistAndEncodingAreErrorsRatherThanEmptyResults() {
        XCTAssertThrowsError(try IPTVPlaylistLoader.parse(data: Data("server error".utf8), sourceID: "fixture", baseURL: base))
        XCTAssertThrowsError(try IPTVPlaylistLoader.parse(data: Data([0xff]), sourceID: "fixture", baseURL: base)) {
            XCTAssertEqual($0 as? IPTVPlaylistLoadError, .invalidEncoding)
        }
    }

    func testAValidEmptyPlaylistRemainsValid() throws {
        XCTAssertTrue(try IPTVPlaylistLoader.parse(data: Data("#EXTM3U".utf8), sourceID: "fixture", baseURL: base).isEmpty)
    }

    func testPlaylistGuideURLIsResolvedAndInvalidGuideIsIgnored() throws {
        let input = #"#EXTM3U url-tvg="guide.xml""#
        let result = try IPTVPlaylistLoader.parsePlaylist(data: Data(input.utf8), sourceID: "fixture", baseURL: base)
        XCTAssertEqual(result.guideURL?.absoluteString, "https://example.test/redirected/guide.xml")
        let invalid = #"#EXTM3U url-tvg="file:///tmp/guide.xml""#
        XCTAssertNil(try IPTVPlaylistLoader.parsePlaylist(data: Data(invalid.utf8), sourceID: "fixture", baseURL: base).guideURL)
    }

    func testPlaylistCollectsAndDeduplicatesAllGuideFeedsInHeaderOrder() throws {
        let input = #"#EXTM3U url-tvg="guide.xml, https://feeds.example/a.xml, file:///tmp/no.xml" x-tvg-url="https://feeds.example/a.xml, /second.xml, https://feeds.example/b.xml""#
        let result = try IPTVPlaylistLoader.parsePlaylist(data: Data(input.utf8), sourceID: "fixture", baseURL: base)
        XCTAssertEqual(result.guideURLs.map(\.absoluteString), [
            "https://example.test/redirected/guide.xml",
            "https://feeds.example/a.xml",
            "https://example.test/second.xml",
            "https://feeds.example/b.xml"
        ])
        XCTAssertEqual(result.guideURL, result.guideURLs.first)
    }

    func testMissingSourceAndOversizedPayloadAreRejected() {
        XCTAssertThrowsError(try IPTVPlaylistLoader.parse(data: Data("#EXTM3U".utf8), sourceID: " ", baseURL: base)) {
            XCTAssertEqual($0 as? IPTVPlaylistLoadError, .invalidSourceID)
        }
        let tooLarge = Data(count: IPTVPlaylistLoader.maximumBytes + 1)
        XCTAssertThrowsError(try IPTVPlaylistLoader.parse(data: tooLarge, sourceID: "fixture", baseURL: base)) {
            XCTAssertEqual($0 as? IPTVPlaylistLoadError, .tooLarge)
        }
    }

    func testBoundedDataDownloaderAssemblesChunksEnforcesLimitAndPreservesRedirectGuard() async throws {
        final class MockURLProtocol: URLProtocol, @unchecked Sendable {
            static let lock = NSLock()
            nonisolated(unsafe) static var handler: ((URLRequest, URLProtocolClient, URLProtocol) -> Void)?

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let handler = Self.lock.withLock { Self.handler }
                guard let client, let handler else { return }
                handler(request, client, self)
            }

            override func stopLoading() {}
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let origin = try XCTUnwrap(URL(string: "https://example.test/portal"))
        let session = URLSession(configuration: config, delegate: IPTVStalkerRedirectGuard(portal: origin), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        // 1. Multi-chunk successful download
        MockURLProtocol.lock.withLock {
            MockURLProtocol.handler = { request, client, proto in
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocol(proto, didLoad: Data("hello ".utf8))
                client.urlProtocol(proto, didLoad: Data("world".utf8))
                client.urlProtocolDidFinishLoading(proto)
            }
        }
        let ok = try await IPTVBoundedDataDownloader.download(URLRequest(url: origin), in: session, maximumBytes: 64)
        XCTAssertEqual(String(data: ok.data, encoding: .utf8), "hello world")
        XCTAssertEqual(ok.httpResponse.statusCode, 200)

        // 2. Chunked stream exceeding limit throws tooLarge
        MockURLProtocol.lock.withLock {
            MockURLProtocol.handler = { request, client, proto in
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocol(proto, didLoad: Data(repeating: 0x41, count: 8))
                client.urlProtocol(proto, didLoad: Data(repeating: 0x42, count: 8))
                client.urlProtocolDidFinishLoading(proto)
            }
        }
        do {
            _ = try await IPTVBoundedDataDownloader.download(URLRequest(url: origin), in: session, maximumBytes: 12)
            XCTFail("Expected tooLarge error")
        } catch let error as IPTVBoundedDownloadError {
            XCTAssertEqual(error, .tooLarge)
        }

        // 3. Non-2xx status throws httpStatus
        MockURLProtocol.lock.withLock {
            MockURLProtocol.handler = { request, client, proto in
                let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocolDidFinishLoading(proto)
            }
        }
        do {
            _ = try await IPTVBoundedDataDownloader.download(URLRequest(url: origin), in: session, maximumBytes: 64)
            XCTFail("Expected httpStatus(403)")
        } catch let error as IPTVBoundedDownloadError {
            XCTAssertEqual(error, .httpStatus(403))
        }

        // 4. Cross-origin redirect is blocked by session's IPTVStalkerRedirectGuard
        let otherOrigin = try XCTUnwrap(URL(string: "https://other.test/leak"))
        MockURLProtocol.lock.withLock {
            MockURLProtocol.handler = { request, client, proto in
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 302,
                    httpVersion: nil,
                    headerFields: ["Location": otherOrigin.absoluteString]
                )!
                client.urlProtocol(proto, wasRedirectedTo: URLRequest(url: otherOrigin), redirectResponse: response)
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocolDidFinishLoading(proto)
            }
        }
        do {
            _ = try await IPTVBoundedDataDownloader.download(URLRequest(url: origin), in: session, maximumBytes: 64)
            XCTFail("Expected 302 status after blocked redirect")
        } catch let error as IPTVBoundedDownloadError {
            XCTAssertEqual(error, .httpStatus(302))
        }

        // 5. The authenticated session reports the same guarded decision to
        // an observing bounded download without changing the blocked result.
        final class RedirectCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var stored: (Int, Bool, String?)?
            func record(_ status: Int, _ followed: Bool, _ detail: String?) { lock.withLock { stored = (status, followed, detail) } }
            var value: (Int, Bool, String?)? { lock.withLock { stored } }
        }
        let accountSession = URLSession(configuration: config, delegate: IPTVAuthenticatedSession.RedirectGuard(), delegateQueue: nil)
        defer { accountSession.invalidateAndCancel() }
        let capture = RedirectCapture()
        let credentialURL = try XCTUnwrap(URL(string: "https://fixture-user:fixture-pass@example.test/player_api.php?username=fixture-user&password=fixture-pass"))
        do {
            _ = try await IPTVBoundedDataDownloader.download(
                URLRequest(url: credentialURL),
                in: accountSession,
                maximumBytes: 64,
                redirectObserver: { status, followed, detail in capture.record(status, followed, detail) }
            )
            XCTFail("Expected blocked account redirect")
        } catch let error as IPTVBoundedDownloadError {
            XCTAssertEqual(error, .httpStatus(302))
        }
        XCTAssertEqual(capture.value?.0, 302)
        XCTAssertEqual(capture.value?.1, false)
        XCTAssertEqual(capture.value?.2, "https://other.test (different host; credentials: no)")
        let diagnostic = IPTVXtreamLoadDiagnostic()
        if let (status, followed, detail) = capture.value {
            diagnostic.recordRedirect(step: "Login", status: status, followed: followed, detail: detail)
        }
        XCTAssertTrue(diagnostic.summary.contains("Login: HTTP 302, blocked -> https://other.test (different host; credentials: no)"))
        XCTAssertFalse(diagnostic.summary.contains("fixture-user"))
        XCTAssertFalse(diagnostic.summary.contains("fixture-pass"))
        XCTAssertFalse(diagnostic.summary.contains("example.test"))
        XCTAssertFalse(diagnostic.summary.contains("/leak"))
    }

    func testAuthenticatedSessionFollowsSameHostHTTPSUpgradeAndBlocksDowngradeChain() async throws {
        final class RedirectChainURLProtocol: URLProtocol, @unchecked Sendable {
            static let lock = NSLock()
            nonisolated(unsafe) static var handler: ((URLRequest, URLProtocolClient, URLProtocol) -> Void)?

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let handler = Self.lock.withLock { Self.handler }
                guard let client, let handler else { return }
                handler(request, client, self)
            }

            override func stopLoading() {}
        }

        final class RedirectLog: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [(Int, Bool, String?)] = []
            func record(_ status: Int, _ followed: Bool, _ detail: String?) { lock.withLock { items.append((status, followed, detail)) } }
            var values: [(Int, Bool, String?)] { lock.withLock { items } }
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RedirectChainURLProtocol.self]
        let accountSession = URLSession(configuration: config, delegate: IPTVAuthenticatedSession.RedirectGuard(), delegateQueue: nil)
        defer { accountSession.invalidateAndCancel() }

        let httpStart = try XCTUnwrap(URL(string: "http://example.test/player_api.php?username=fixture-user&password=fixture-pass"))
        let httpsUpgrade = try XCTUnwrap(URL(string: "https://example.test/player_api.php?username=fixture-user&password=fixture-pass"))
        let httpDowngrade = try XCTUnwrap(URL(string: "http://example.test/downgrade"))

        // 1. Same-host http:80 -> https:443 upgrade is followed and succeeds.
        RedirectChainURLProtocol.lock.withLock {
            RedirectChainURLProtocol.handler = { request, client, proto in
                if request.url == httpStart {
                    let response = HTTPURLResponse(
                        url: httpStart,
                        statusCode: 302,
                        httpVersion: nil,
                        headerFields: ["Location": httpsUpgrade.absoluteString]
                    )!
                    client.urlProtocol(proto, wasRedirectedTo: URLRequest(url: httpsUpgrade), redirectResponse: response)
                } else {
                    let body = Data("ok".utf8)
                    let response = HTTPURLResponse(url: httpsUpgrade, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client.urlProtocol(proto, didLoad: body)
                    client.urlProtocolDidFinishLoading(proto)
                }
            }
        }
        let upgradeLog = RedirectLog()
        let upgraded = try await IPTVBoundedDataDownloader.download(
            URLRequest(url: httpStart),
            in: accountSession,
            maximumBytes: 64,
            redirectObserver: { status, followed, detail in upgradeLog.record(status, followed, detail) }
        )
        XCTAssertEqual(String(decoding: upgraded.data, as: UTF8.self), "ok")
        XCTAssertEqual(upgradeLog.values.count, 1)
        XCTAssertEqual(upgradeLog.values.first?.0, 302)
        XCTAssertEqual(upgradeLog.values.first?.1, true)
        XCTAssertNil(upgradeLog.values.first?.2)

        // 2. A chained https -> http downgrade after an upgrade must be blocked.
        RedirectChainURLProtocol.lock.withLock {
            RedirectChainURLProtocol.handler = { request, client, proto in
                if request.url == httpStart {
                    let response = HTTPURLResponse(
                        url: httpStart,
                        statusCode: 302,
                        httpVersion: nil,
                        headerFields: ["Location": httpsUpgrade.absoluteString]
                    )!
                    client.urlProtocol(proto, wasRedirectedTo: URLRequest(url: httpsUpgrade), redirectResponse: response)
                } else {
                    let response = HTTPURLResponse(
                        url: httpsUpgrade,
                        statusCode: 302,
                        httpVersion: nil,
                        headerFields: ["Location": httpDowngrade.absoluteString]
                    )!
                    client.urlProtocol(proto, wasRedirectedTo: URLRequest(url: httpDowngrade), redirectResponse: response)
                    client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client.urlProtocolDidFinishLoading(proto)
                }
            }
        }
        let chainLog = RedirectLog()
        do {
            _ = try await IPTVBoundedDataDownloader.download(
                URLRequest(url: httpStart),
                in: accountSession,
                maximumBytes: 64,
                redirectObserver: { status, followed, detail in chainLog.record(status, followed, detail) }
            )
            XCTFail("Expected downgrade redirect to be blocked")
        } catch let error as IPTVBoundedDownloadError {
            XCTAssertEqual(error, .httpStatus(302))
        }
        XCTAssertEqual(chainLog.values.map(\.0), [302, 302])
        XCTAssertEqual(chainLog.values.map(\.1), [true, false])
        XCTAssertNil(chainLog.values[0].2)
        XCTAssertEqual(chainLog.values[1].2, "http://example.test (https→http downgrade; credentials: no)")
    }
}
