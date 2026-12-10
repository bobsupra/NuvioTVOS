import XCTest
@testable import NuvioTV

final class IPTVPhoneSetupServerTests: XCTestCase {
    func testGetRootServesSetupHTML() {
        let req = PluginHTTPServerCore.Request(
            method: "GET",
            path: "/",
            query: [:],
            body: Data(),
            basePath: "/abc123"
        )
        let res = IPTVPhoneSetupServer.handleRequest(req) { _ in }
        XCTAssertEqual(res.status, 200)
        XCTAssertTrue(res.contentType.contains("text/html"))
        let html = String(data: res.body, encoding: .utf8) ?? ""
        XCTAssertTrue(html.contains("/abc123/api/source"))
    }

    func testPostValidXtreamWithCustomEPGProducesSource() throws {
        let receivedLock = NSLock()
        nonisolated(unsafe) var received: IPTVSource?
        let payload: [String: Any] = [
            "kind": "xtream",
            "name": "Living Room TV",
            "url": "https://provider.example:8443",
            "username": "alice",
            "password": "secret",
            "transport": "hls",
            "customEPGURL": "https://epg.example/guide.xml.gz",
            "epgTimeOffsetHours": -2.0,
            "customUserAgent": "TiviMate/4.7"
        ]
        let req = PluginHTTPServerCore.Request(
            method: "POST",
            path: "/api/source",
            query: [:],
            body: try JSONSerialization.data(withJSONObject: payload),
            basePath: "/tok"
        )
        let res = IPTVPhoneSetupServer.handleRequest(req) { source in
            receivedLock.withLock { received = source }
        }
        XCTAssertEqual(res.status, 200)
        let source = try XCTUnwrap(receivedLock.withLock { received })
        XCTAssertEqual(source.name, "Living Room TV")
        XCTAssertEqual(source.kind, .xtream)
        XCTAssertEqual(source.transportPreference, .hls)
        XCTAssertEqual(source.customEPGURL, "https://epg.example/guide.xml.gz")
        XCTAssertEqual(source.epgTimeOffsetHours, -2.0)
        XCTAssertEqual(source.customUserAgent, "TiviMate/4.7")
    }

    func testPostRejectsInvalidURLOrMissingCredentials() throws {
        let badURLReq = PluginHTTPServerCore.Request(
            method: "POST",
            path: "/api/source",
            query: [:],
            body: try JSONSerialization.data(withJSONObject: [
                "kind": "m3u",
                "name": "Bad",
                "url": "file:///tmp/list.m3u"
            ]),
            basePath: "/tok"
        )
        XCTAssertEqual(IPTVPhoneSetupServer.handleRequest(badURLReq) { _ in }.status, 400)

        let badXtreamReq = PluginHTTPServerCore.Request(
            method: "POST",
            path: "/api/source",
            query: [:],
            body: try JSONSerialization.data(withJSONObject: [
                "kind": "xtream",
                "name": "Missing Auth",
                "url": "https://provider.example:8443"
            ]),
            basePath: "/tok"
        )
        XCTAssertEqual(IPTVPhoneSetupServer.handleRequest(badXtreamReq) { _ in }.status, 400)
    }
}
