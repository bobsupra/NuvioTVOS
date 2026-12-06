import XCTest
@testable import NuvioTV

final class IPTVSportsHubTests: XCTestCase {
    func testParseESPNScoreboardAndMatchChannelsByBroadcastAndEPG() throws {
        let json = """
        {
          "events": [
            {
              "id": "401",
              "name": "Boston Celtics at Los Angeles Lakers",
              "shortName": "BOS @ LAL",
              "date": "2026-06-01T23:30:00Z",
              "competitions": [
                {
                  "status": {
                    "type": {
                      "state": "in",
                      "shortDetail": "Q3 04:12"
                    }
                  },
                  "competitors": [
                    {
                      "homeAway": "home",
                      "score": "88",
                      "team": {
                        "displayName": "Los Angeles Lakers",
                        "abbreviation": "LAL"
                      }
                    },
                    {
                      "homeAway": "away",
                      "score": "91",
                      "team": {
                        "displayName": "Boston Celtics",
                        "abbreviation": "BOS"
                      }
                    }
                  ],
                  "geoBroadcasts": [
                    {
                      "media": {
                        "shortName": "ESPN"
                      }
                    }
                  ]
                }
              ]
            }
          ]
        }
        """

        let events = IPTVSportsChannelMatcher.parseESPNScoreboard(data: Data(json.utf8), league: .nba)
        XCTAssertEqual(events.count, 1)
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event.state, .live)
        XCTAssertEqual(event.homeTeam, "Los Angeles Lakers")
        XCTAssertEqual(event.awayTeam, "Boston Celtics")
        XCTAssertEqual(event.homeScore, "88")
        XCTAssertEqual(event.awayScore, "91")
        XCTAssertEqual(event.broadcasts, ["ESPN"])

        let srcID = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let epgChannel = IPTVBaseChannel(
            id: "ch-epg", sourceID: srcID, sourceName: "Provider", rawChannelID: "1",
            name: "TSN 4 HD", logoURL: nil, group: "Sports", category: "Sports",
            guideID: "\(srcID.uuidString)|tsn4", brandColorIndex: 0, logoText: "TSN",
            streamURL: URL(string: "https://example.test/tsn4.m3u8")
        )
        let broadcastChannel = IPTVBaseChannel(
            id: "ch-espn", sourceID: srcID, sourceName: "Provider", rawChannelID: "2",
            name: "US: ESPN FHD", logoURL: nil, group: "Sports", category: "Sports",
            guideID: nil, brandColorIndex: 1, logoText: "ESP",
            streamURL: URL(string: "https://example.test/espn.m3u8")
        )
        let unrelated = IPTVBaseChannel(
            id: "ch-news", sourceID: srcID, sourceName: "Provider", rawChannelID: "3",
            name: "CNN International", logoURL: nil, group: "News", category: "News",
            guideID: nil, brandColorIndex: 2, logoText: "CNN",
            streamURL: URL(string: "https://example.test/cnn.m3u8")
        )

        let guide: [String: [IPTVProgramme]] = [
            "\(srcID.uuidString)|tsn4": [
                IPTVProgramme(
                    channelID: "\(srcID.uuidString)|tsn4",
                    title: "NBA Basketball: Celtics at Lakers",
                    start: now.addingTimeInterval(-1800),
                    end: now.addingTimeInterval(3600)
                )
            ]
        ]

        let matched = IPTVSportsChannelMatcher.match(
            events: events,
            channels: [unrelated, broadcastChannel, epgChannel],
            guideByChannel: guide,
            now: now
        )
        XCTAssertEqual(matched.count, 1)
        XCTAssertEqual(matched[0].matchedChannels.map(\.id), ["ch-epg", "ch-espn"])
    }

    func testMalformedJSONDegradesGracefully() {
        XCTAssertTrue(IPTVSportsChannelMatcher.parseESPNScoreboard(data: Data("{bad".utf8), league: .nfl).isEmpty)
    }
}
