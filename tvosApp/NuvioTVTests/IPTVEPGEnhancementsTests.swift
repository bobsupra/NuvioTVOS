import XCTest
@testable import NuvioTV

final class IPTVEPGEnhancementsTests: XCTestCase {
    private final class MemoryStorage: IPTVSourceStorage {
        var data: [String: Data] = [:]
        func read(profileID: String) throws -> Data? { data[profileID] }
        func write(_ value: Data, profileID: String) throws { data[profileID] = value }
        func remove(profileID: String) throws { data.removeValue(forKey: profileID) }
    }

    func testXMLTVNameMatchingAndTimeOffsetShift() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <channel id="xml-espn2">
            <display-name>US: ESPN 2 [HD]</display-name>
          </channel>
          <programme start="20260601100000 +0000" stop="20260601110000 +0000" channel="xml-espn2">
            <title>SportsCenter</title>
          </programme>
        </tv>
        """
        let formatter = ISO8601DateFormatter()
        let baseStart = try XCTUnwrap(formatter.date(from: "2026-06-01T10:00:00Z"))
        let baseEnd = try XCTUnwrap(formatter.date(from: "2026-06-01T11:00:00Z"))
        let window = baseStart.addingTimeInterval(-3600)..<baseEnd.addingTimeInterval(3 * 3600)

        let normalized = IPTVChannelNameNormalizer.normalizeForEPG("ESPN 2 FHD")
        let programmes = try IPTVXMLTV.parse(
            Data(xml.utf8),
            channelIDs: [],
            window: window,
            channelNamesByID: [normalized: ["name:stk-42"]],
            timeOffsetSeconds: 2 * 3600
        )

        XCTAssertEqual(programmes.count, 1)
        XCTAssertEqual(programmes[0].channelID, "name:stk-42")
        XCTAssertEqual(programmes[0].title, "SportsCenter")
        XCTAssertEqual(programmes[0].start, baseStart.addingTimeInterval(2 * 3600))
        XCTAssertEqual(programmes[0].end, baseEnd.addingTimeInterval(2 * 3600))
    }

    func testSourceStoreValidatesCustomEPGURLAndClampsOffset() throws {
        let storage = MemoryStorage()
        let store = IPTVSourceStore(storage: storage)

        var bad = IPTVSource(id: UUID(), name: "Test", playlistURL: "https://example.test/list.m3u")
        bad.customEPGURL = "file:///tmp/epg.xml"
        XCTAssertThrowsError(try store.save([bad], profileID: "p1"))

        var good = IPTVSource(
            id: UUID(),
            name: "Test",
            playlistURL: "https://example.test/list.m3u",
            customEPGURL: " https://epg.example.test/guide.xml.gz ",
            epgTimeOffsetHours: 18,
            customUserAgent: " CustomAgent/2.0 ",
            epgNameMatchingEnabled: false
        )
        try store.save([good], profileID: "p1")
        let loaded = try store.load(profileID: "p1")
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].customEPGURL, "https://epg.example.test/guide.xml.gz")
        XCTAssertEqual(loaded[0].epgTimeOffsetHours, 12.0)
        XCTAssertEqual(loaded[0].customUserAgent, "CustomAgent/2.0")
        XCTAssertFalse(loaded[0].epgNameMatchingEnabled)

        good.epgTimeOffsetHours = 0
        try store.save([good], profileID: "p1")
        XCTAssertNil(try store.load(profileID: "p1")[0].epgTimeOffsetHours)
    }

    func testDiskCacheFingerprintChangesWhenEPGOrUserAgentChanges() {
        var source = IPTVSource(
            id: UUID(),
            name: "Stream",
            playlistURL: "https://example.test/list.m3u"
        )
        let f1 = IPTVLineupDiskCache.fingerprint(for: source)
        source.customEPGURL = "https://epg.example.test/xml"
        let f2 = IPTVLineupDiskCache.fingerprint(for: source)
        source.epgTimeOffsetHours = -3
        let f3 = IPTVLineupDiskCache.fingerprint(for: source)
        source.customUserAgent = "TiviMate/4.7"
        let f4 = IPTVLineupDiskCache.fingerprint(for: source)
        source.epgNameMatchingEnabled = false
        let f5 = IPTVLineupDiskCache.fingerprint(for: source)

        XCTAssertEqual(Set([f1, f2, f3, f4, f5]).count, 5)
    }
}
