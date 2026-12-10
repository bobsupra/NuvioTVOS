import XCTest
@testable import NuvioTV

final class IPTVChannelGroupingTests: XCTestCase {
    func testCanonicalKeyStripsCountryPrefixesAndQualitySuffixes() {
        XCTAssertEqual(IPTVChannelNameNormalizer.canonicalKey(for: "US: ESPN 2 FHD"), "espn2")
        XCTAssertEqual(IPTVChannelNameNormalizer.canonicalKey(for: "[UK] ESPN 2 [HD]"), "espn2")
        XCTAssertEqual(IPTVChannelNameNormalizer.canonicalKey(for: "ESPN 2 (4K) Backup"), "espn2")
        XCTAssertEqual(IPTVChannelNameNormalizer.canonicalKey(for: "BBC One UHD"), "bbcone")
        XCTAssertEqual(IPTVChannelNameNormalizer.canonicalKey(for: "UK | BBC One 1080p"), "bbcone")
        XCTAssertNotEqual(IPTVChannelNameNormalizer.canonicalKey(for: "ESPN 1"), IPTVChannelNameNormalizer.canonicalKey(for: "ESPN 2"))
    }

    func testGroupingSelectsHighestQualityAndAttachesBackups() {
        let s1 = UUID()
        let s2 = UUID()
        let s3 = UUID()

        let sd = IPTVBaseChannel(
            id: "c1", sourceID: s1, sourceName: "Provider A", rawChannelID: "1",
            name: "US: ESPN SD", logoURL: nil, group: "Sports", category: "Sports",
            guideID: nil, brandColorIndex: 0, logoText: "ESP",
            streamURL: URL(string: "https://a.example/espn_sd.m3u8")
        )
        let fhd = IPTVBaseChannel(
            id: "c2", sourceID: s2, sourceName: "Provider B", rawChannelID: "2",
            name: "ESPN FHD", logoURL: URL(string: "https://cdn.example/espn.png"), group: "Sports", category: "Sports",
            guideID: "\(s2.uuidString)|espn.us", brandColorIndex: 1, logoText: "ESP",
            streamURL: URL(string: "https://b.example/espn_fhd.ts")
        )
        let uhd = IPTVBaseChannel(
            id: "c3", sourceID: s3, sourceName: "Provider C", rawChannelID: "3",
            name: "ESPN [4K]", logoURL: nil, group: "Sports", category: "Sports",
            guideID: nil, brandColorIndex: 2, logoText: "ESP",
            streamURL: URL(string: "https://c.example/espn_4k.m3u8")
        )
        let distinct = IPTVBaseChannel(
            id: "c4", sourceID: s1, sourceName: "Provider A", rawChannelID: "4",
            name: "NBA TV HD", logoURL: nil, group: "Sports", category: "Sports",
            guideID: nil, brandColorIndex: 3, logoText: "NBA",
            streamURL: URL(string: "https://a.example/nbatv.m3u8")
        )

        let grouped = IPTVChannelGrouping.group([sd, fhd, uhd, distinct], enabled: true)
        XCTAssertEqual(grouped.count, 2)
        XCTAssertEqual(grouped[0].id, "c3")
        XCTAssertEqual(grouped[0].backups.map(\.id), ["c2", "c1"])
        XCTAssertEqual(grouped[0].memberSourceIDs, Set([s1, s2, s3]))
        XCTAssertEqual(grouped[0].guideID, "\(s2.uuidString)|espn.us")
        XCTAssertEqual(grouped[0].logoURL, URL(string: "https://cdn.example/espn.png"))
        XCTAssertEqual(grouped[1].id, "c4")
        XCTAssertTrue(grouped[1].backups.isEmpty)

        let ungrouped = IPTVChannelGrouping.group([sd, fhd, uhd, distinct], enabled: false)
        XCTAssertEqual(ungrouped.map(\.id), ["c1", "c2", "c3", "c4"])
    }
}
