import XCTest
@testable import NuvioTV

/// A CloudStream extension's links as streams: which are kept, in what order, and how the
/// CloudStream log describes them (`CS3Streams.usable`, `describe`).
final class CS3LinksTests: XCTestCase {
    private func link(_ url: String, quality: Int? = nil, extra: [String: Any] = [:]) -> [String: Any] {
        var link: [String: Any] = ["url": url, "name": "Server"]
        if let quality { link["quality"] = NSNumber(value: quality) }
        return link.merging(extra) { _, new in new }
    }

    func testKeptLinksAreByQualityWithoutDuplicatesOrUnplayableOnes() {
        var result = CS3Streams.Links()
        result.links = [
            link("https://a.example/720.m3u8", quality: 720),
            link("magnet:?xt=urn:btih:abc"),
            link("https://b.example/unknown.mp4", quality: 400),
            link("https://c.example/1080.m3u8", quality: 1080),
            link("https://a.example/720.m3u8", quality: 720),
            link("https://d.example/drm.mpd", quality: 2160, extra: ["drm": ["kid": "k"]]),
            link("https://e.example/also-720.mp4", quality: 720)
        ]
        let usable = CS3Streams.usable(result)
        XCTAssertEqual(usable.links.map { $0.link["url"] as? String }, [
            "https://c.example/1080.m3u8",
            "https://a.example/720.m3u8",
            "https://e.example/also-720.mp4",
            "https://b.example/unknown.mp4"
        ])
        XCTAssertEqual(usable.notHTTP, 1)
        XCTAssertEqual(usable.drm, 1)
        XCTAssertEqual(usable.duplicates, 1)
    }

    func testADubLabelStaysWithItsLink() {
        var result = CS3Streams.Links()
        result.links = [link("https://a.example/sub.m3u8", quality: 720), link("https://a.example/dub.m3u8", quality: 1080)]
        result.labels = ["SUB", "DUB"]
        let usable = CS3Streams.usable(result)
        XCTAssertEqual(usable.links.map { $0.label }, ["DUB", "SUB"])
    }

    func testTheLogDescribesALinksServerTypeAndHeaders() {
        let described = CS3Streams.describe(link(
            "https://megacloud.example/master.m3u8",
            quality: 1080,
            extra: ["type": "M3U8", "referer": "https://megacloud.example/", "headers": ["Origin": "x", "Referer": "y"], "source": "HD-1"]
        ))
        XCTAssertEqual(described, "1080p · M3U8 · megacloud.example · Referer megacloud.example · headers Origin · “HD-1”")
    }
}
