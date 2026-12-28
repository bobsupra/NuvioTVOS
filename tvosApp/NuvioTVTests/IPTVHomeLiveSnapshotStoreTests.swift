import XCTest
@testable import NuvioTV

final class IPTVHomeLiveSnapshotStoreTests: XCTestCase {
    private let sourceID = UUID()
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testHomeItemGetsOnlyItsOwnChannelProgrammes() throws {
        let guide = cachedSourceGuide()
        let bravo = try XCTUnwrap(snapshotItems(guide: guide).first(where: { $0.id == "b" }))

        // The player's lookup expects one channel sorted by start: on the whole
        // source guide it lands on the first channel's programme.
        XCTAssertEqual(IPTVChannelGuideLookup.currentProgramme(in: guide, at: now)?.title, "Alpha Now")

        let programmes = IPTVHomeLiveSnapshotStore.programmes(for: bravo, in: guide)
        XCTAssertEqual(programmes.map(\.title), ["Bravo Earlier", "Bravo Now", "Bravo Next"])
        XCTAssertEqual(IPTVChannelGuideLookup.currentProgramme(in: programmes, at: now)?.title, "Bravo Now")
        XCTAssertEqual(IPTVChannelGuideLookup.upcomingProgrammes(in: programmes, at: now, limit: 1).first?.title, "Bravo Next")
    }

    func testHomeItemMatchedByNameGetsItsProgrammes() throws {
        let guide = cachedSourceGuide()
        let charlie = try XCTUnwrap(snapshotItems(guide: guide).first(where: { $0.id == "c" }))

        let programmes = IPTVHomeLiveSnapshotStore.programmes(for: charlie, in: guide)
        XCTAssertEqual(programmes.map(\.title), ["Charlie Now"])
    }

    func testItemStoredBeforeGuideKeysGetsNoProgrammes() throws {
        let stored = """
        {"id":"b","sourceID":"\(sourceID.uuidString)","sourceName":"","rawChannelID":"b","name":"Bravo","group":"","isFavorite":false}
        """
        let item = try JSONDecoder().decode(IPTVHomeLiveChannelItem.self, from: Data(stored.utf8))

        XCTAssertEqual(IPTVHomeLiveSnapshotStore.programmes(for: item, in: cachedSourceGuide()), [])
    }

    private func snapshotItems(guide: [IPTVProgramme]) -> [IPTVHomeLiveChannelItem] {
        let channels = [("a", "Alpha", "alpha.tv"), ("b", "Bravo", "bravo.tv"), ("c", "Charlie", nil)].map { id, name, guideID in
            IPTVChannel(id: id, sourceID: sourceID.uuidString, name: name, streamURL: URL(string: "https://example.test/\(id)")!, guideID: guideID, logoURL: nil, group: "News")
        }
        let lineup = IPTVPreparedLineup.build(
            channels: channels,
            stalkerChannels: [],
            sourceID: sourceID,
            liveBadge: "Live",
            miscCategory: "Other"
        )
        return IPTVHomeLiveSnapshotStore.buildSnapshotItems(
            lineup: lineup,
            favorites: [],
            recentKeys: [],
            guideByChannel: Dictionary(grouping: guide, by: \.channelID),
            now: now
        )
    }

    /// One source's guide as the disk cache holds it: every channel, ordered by channel then start.
    private func cachedSourceGuide() -> [IPTVProgramme] {
        func programme(_ rawGuideID: String, _ title: String, from start: TimeInterval, to end: TimeInterval) -> IPTVProgramme {
            IPTVProgramme(
                channelID: IPTVPreparedLineup.scopedGuideID(sourceID: sourceID, rawGuideID: rawGuideID),
                title: title,
                start: now.addingTimeInterval(start),
                end: now.addingTimeInterval(end)
            )
        }
        return [
            programme("alpha.tv", "Alpha Earlier", from: -7200, to: -1800),
            programme("alpha.tv", "Alpha Now", from: -1800, to: 1800),
            programme("alpha.tv", "Alpha Next", from: 1800, to: 5400),
            programme("bravo.tv", "Bravo Earlier", from: -5400, to: -900),
            programme("bravo.tv", "Bravo Now", from: -900, to: 2700),
            programme("bravo.tv", "Bravo Next", from: 2700, to: 6300),
            programme("name:c", "Charlie Now", from: -600, to: 600)
        ]
    }
}
