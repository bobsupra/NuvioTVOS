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

    func testSportsPreferencesToggleMovePersistenceAndSortingByUserRank() throws {
        let suite = "iptv-sports-prefs-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let profileID = "profile-a"
        var prefs = IPTVSportsPreferencesStore.load(defaults: defaults, profileID: profileID)
        XCTAssertEqual(prefs, .defaults)
        XCTAssertEqual(prefs.filterBarLeagues.first, .all)

        // Move F1 up into #1 rank and disable NHL and MLB
        prefs = IPTVSportsPreferencesStore.toggling(.nhl, in: prefs)
        prefs = IPTVSportsPreferencesStore.toggling(.mlb, in: prefs)
        XCTAssertFalse(prefs.isEnabled(.nhl))
        XCTAssertFalse(prefs.isEnabled(.mlb))
        XCTAssertEqual(Array(prefs.settingsDisplayOrder.suffix(2)), [.mlb, .nhl])

        while prefs.enabledRankedLeagues.first != .f1 {
            prefs = IPTVSportsPreferencesStore.moving(.f1, delta: -1, in: prefs)
        }
        // Moving above rank 0 is a no-op
        let clampedTop = IPTVSportsPreferencesStore.moving(.f1, delta: -1, in: prefs)
        XCTAssertEqual(clampedTop, prefs)

        // Move NBA right behind F1 at #2
        while prefs.enabledRankedLeagues[1] != .nba {
            prefs = IPTVSportsPreferencesStore.moving(.nba, delta: -1, in: prefs)
        }

        IPTVSportsPreferencesStore.save(prefs, defaults: defaults, profileID: profileID)
        let reloaded = IPTVSportsPreferencesStore.load(defaults: defaults, profileID: profileID)
        XCTAssertEqual(reloaded, prefs)
        XCTAssertEqual(reloaded.enabledRankedLeagues.prefix(2), [.f1, .nba])
        XCTAssertEqual(reloaded.filterBarLeagues.prefix(3), [.all, .f1, .nba])

        // Re-enabling NHL puts it at the end of enabled leagues cleanly
        let reenabled = IPTVSportsPreferencesStore.toggling(.nhl, in: reloaded)
        XCTAssertTrue(reenabled.isEnabled(.nhl))
        XCTAssertEqual(reenabled.enabledRankedLeagues.last, .nhl)
        XCTAssertEqual(reenabled.settingsDisplayOrder.last, .mlb)

        // Sorting matched events excludes disabled leagues and ranks live F1 ahead of earlier NBA,
        // and NBA ahead of NFL, even within the same live state.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let ch = IPTVBaseChannel(
            id: "ch1", sourceID: UUID(), sourceName: "S", rawChannelID: "1", name: "Sports 1",
            logoURL: nil, group: "Sports", category: "Sports", guideID: nil, brandColorIndex: 0,
            logoText: "SP1", streamURL: URL(string: "https://example.test/1.m3u8")
        )
        let nbaEarly = IPTVSportsMatchedEvent(
            event: IPTVSportsEvent(
                id: "nba-1", league: .nba, name: "NBA Early", shortName: "NBA",
                homeTeam: "A", awayTeam: "B", homeAbbrev: "A", awayAbbrev: "B",
                homeScore: "10", awayScore: "12", homeLogoURL: nil, awayLogoURL: nil,
                statusText: "Q1", state: .live, startDate: now.addingTimeInterval(-3600), broadcasts: []
            ),
            matchedChannels: [ch]
        )
        let f1Live = IPTVSportsMatchedEvent(
            event: IPTVSportsEvent(
                id: "f1-1", league: .f1, name: "F1 Grand Prix", shortName: "F1",
                homeTeam: "Race", awayTeam: "", homeAbbrev: "F1", awayAbbrev: "",
                homeScore: nil, awayScore: nil, homeLogoURL: nil, awayLogoURL: nil,
                statusText: "Lap 20", state: .live, startDate: now.addingTimeInterval(-600), broadcasts: []
            ),
            matchedChannels: []
        )
        let nflUpcoming = IPTVSportsMatchedEvent(
            event: IPTVSportsEvent(
                id: "nfl-1", league: .nfl, name: "NFL Later", shortName: "NFL",
                homeTeam: "C", awayTeam: "D", homeAbbrev: "C", awayAbbrev: "D",
                homeScore: nil, awayScore: nil, homeLogoURL: nil, awayLogoURL: nil,
                statusText: "7:00 PM", state: .upcoming, startDate: now.addingTimeInterval(1800), broadcasts: []
            ),
            matchedChannels: [ch]
        )
        let nbaUpcoming = IPTVSportsMatchedEvent(
            event: IPTVSportsEvent(
                id: "nba-2", league: .nba, name: "NBA Upcoming", shortName: "NBA2",
                homeTeam: "E", awayTeam: "F", homeAbbrev: "E", awayAbbrev: "F",
                homeScore: nil, awayScore: nil, homeLogoURL: nil, awayLogoURL: nil,
                statusText: "8:00 PM", state: .upcoming, startDate: now.addingTimeInterval(3600), broadcasts: []
            ),
            matchedChannels: []
        )
        let disabledNHL = IPTVSportsMatchedEvent(
            event: IPTVSportsEvent(
                id: "nhl-1", league: .nhl, name: "NHL Hidden", shortName: "NHL",
                homeTeam: "G", awayTeam: "H", homeAbbrev: "G", awayAbbrev: "H",
                homeScore: "1", awayScore: "0", homeLogoURL: nil, awayLogoURL: nil,
                statusText: "P1", state: .live, startDate: now, broadcasts: []
            ),
            matchedChannels: [ch]
        )

        let sorted = IPTVSportsChannelMatcher.sortMatchedEvents(
            [nflUpcoming, disabledNHL, nbaEarly, nbaUpcoming, f1Live],
            preferences: reloaded
        )
        XCTAssertEqual(sorted.map(\.event.id), ["f1-1", "nba-1", "nba-2", "nfl-1"])

        // When only a single league remains enabled, `.all` pill is omitted cleanly
        var onlyOne = IPTVSportsPreferences.defaults
        for league in IPTVSportsLeague.fetchableLeagues where league != .ufc {
            onlyOne = IPTVSportsPreferencesStore.toggling(league, in: onlyOne)
        }
        XCTAssertEqual(onlyOne.filterBarLeagues, [.ufc])

        IPTVSportsPreferencesStore.removeAll(defaults: defaults, profileID: profileID)
        XCTAssertEqual(IPTVSportsPreferencesStore.load(defaults: defaults, profileID: profileID), .defaults)
    }
}
