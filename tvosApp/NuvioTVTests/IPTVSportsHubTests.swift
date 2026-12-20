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

    func testConfidentMatchRequiresBothGuideAndEPGAndWorksForUpcomingEvents() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let upcomingStart = now.addingTimeInterval(7200)
        let sourceID = UUID()

        let liveEvent = IPTVSportsEvent(
            id: "nba:live-1",
            league: .nba,
            name: "Boston Celtics at Los Angeles Lakers",
            shortName: "BOS @ LAL",
            homeTeam: "Los Angeles Lakers",
            awayTeam: "Boston Celtics",
            homeAbbrev: "LAL",
            awayAbbrev: "BOS",
            homeScore: "94",
            awayScore: "90",
            homeLogoURL: nil,
            awayLogoURL: nil,
            statusText: "Q4",
            state: .live,
            startDate: now.addingTimeInterval(-3600),
            broadcasts: ["Fox Sports 1"]
        )
        let upcomingConfident = IPTVSportsEvent(
            id: "nba:up-1",
            league: .nba,
            name: "Miami Heat at Denver Nuggets",
            shortName: "MIA @ DEN",
            homeTeam: "Denver Nuggets",
            awayTeam: "Miami Heat",
            homeAbbrev: "DEN",
            awayAbbrev: "MIA",
            homeScore: nil,
            awayScore: nil,
            homeLogoURL: nil,
            awayLogoURL: nil,
            statusText: "10:00 PM",
            state: .upcoming,
            startDate: upcomingStart,
            broadcasts: ["ESPN"]
        )
        let upcomingGuideOnly = IPTVSportsEvent(
            id: "nba:up-0",
            league: .nba,
            name: "Phoenix Suns at Dallas Mavericks",
            shortName: "PHX @ DAL",
            homeTeam: "Dallas Mavericks",
            awayTeam: "Phoenix Suns",
            homeAbbrev: "DAL",
            awayAbbrev: "PHX",
            homeScore: nil,
            awayScore: nil,
            homeLogoURL: nil,
            awayLogoURL: nil,
            statusText: "9:30 PM",
            state: .upcoming,
            startDate: upcomingStart.addingTimeInterval(-1800),
            broadcasts: ["ESPN"]
        )

        let fs1Channel = IPTVBaseChannel(
            id: "fs1",
            sourceID: sourceID,
            sourceName: "US Sports",
            rawChannelID: "fs1",
            name: "FS1 HD",
            logoURL: nil,
            group: "Sports",
            category: "Sports",
            guideID: "fs1.epg",
            brandColorIndex: 0,
            logoText: "FS1",
            streamURL: URL(string: "https://example.test/fs1.m3u8")
        )
        let epgOnlyChannel = IPTVBaseChannel(
            id: "tnt",
            sourceID: sourceID,
            sourceName: "US Sports",
            rawChannelID: "tnt",
            name: "TNT East",
            logoURL: nil,
            group: "Sports",
            category: "Sports",
            guideID: "tnt.epg",
            brandColorIndex: 1,
            logoText: "TNT",
            streamURL: URL(string: "https://example.test/tnt.m3u8")
        )
        let espnChannel = IPTVBaseChannel(
            id: "espn",
            sourceID: sourceID,
            sourceName: "US Sports",
            rawChannelID: "espn",
            name: "ESPN",
            logoURL: nil,
            group: "Sports",
            category: "Sports",
            guideID: "espn.epg",
            brandColorIndex: 2,
            logoText: "ESPN",
            streamURL: URL(string: "https://example.test/espn.m3u8")
        )

        let guide: [String: [IPTVProgramme]] = [
            "fs1.epg": [
                IPTVProgramme(
                    channelID: "fs1.epg",
                    title: "NBA: Boston Celtics vs Los Angeles Lakers",
                    start: now.addingTimeInterval(-3600),
                    end: now.addingTimeInterval(3600)
                )
            ],
            "tnt.epg": [
                IPTVProgramme(
                    channelID: "tnt.epg",
                    title: "Boston Celtics vs Los Angeles Lakers",
                    start: now.addingTimeInterval(-3600),
                    end: now.addingTimeInterval(3600)
                )
            ],
            "espn.epg": [
                IPTVProgramme(
                    channelID: "espn.epg",
                    title: "Miami Heat at Denver Nuggets",
                    start: upcomingStart,
                    end: upcomingStart.addingTimeInterval(7200)
                )
            ]
        ]

        let matched = IPTVSportsChannelMatcher.match(
            events: [liveEvent, upcomingGuideOnly, upcomingConfident],
            channels: [epgOnlyChannel, fs1Channel, espnChannel],
            guideByChannel: guide,
            now: now
        )

        let liveResult = matched.first { $0.event.id == liveEvent.id }
        XCTAssertNotNil(liveResult)
        XCTAssertTrue(liveResult?.hasConfidentMatch == true)
        XCTAssertEqual(liveResult?.channelMatches.first?.channel.id, fs1Channel.id)
        XCTAssertEqual(liveResult?.channelMatches.first?.confidence, .confident)
        XCTAssertEqual(liveResult?.channelMatches.first?.matchedBroadcast, "Fox Sports 1")
        XCTAssertEqual(liveResult?.channelMatches.first?.matchedProgrammeTitle, "NBA: Boston Celtics vs Los Angeles Lakers")
        XCTAssertEqual(liveResult?.channelMatches.last?.channel.id, epgOnlyChannel.id)
        XCTAssertEqual(liveResult?.channelMatches.last?.confidence, .epg)

        let upcomingResult = matched.first { $0.event.id == upcomingConfident.id }
        XCTAssertEqual(upcomingResult?.hasConfidentMatch, true)
        XCTAssertEqual(upcomingResult?.channelMatches.first?.confidence, .confident)

        let guideOnlyResult = matched.first { $0.event.id == upcomingGuideOnly.id }
        XCTAssertEqual(guideOnlyResult?.hasConfidentMatch, false)
        XCTAssertEqual(guideOnlyResult?.channelMatches.first?.confidence, .guide)

        let sorted = IPTVSportsChannelMatcher.sortMatchedEvents(matched, preferences: .defaults)
        XCTAssertEqual(sorted.map(\.event.id), [liveEvent.id, upcomingConfident.id, upcomingGuideOnly.id])
    }

    func testParseESPNScoreboardTeamColors() throws {
        let json = """
        {
          "events": [
            {
              "id": "402",
              "name": "Miami Dolphins at Denver Broncos",
              "shortName": "MIA @ DEN",
              "date": "2026-12-06T21:05:00Z",
              "competitions": [
                {
                  "status": {
                    "type": {
                      "state": "in",
                      "shortDetail": "Halftime"
                    }
                  },
                  "competitors": [
                    {
                      "homeAway": "home",
                      "score": "20",
                      "team": {
                        "displayName": "Denver Broncos",
                        "abbreviation": "DEN",
                        "color": "0a2343",
                        "alternateColor": "fc4c02"
                      }
                    },
                    {
                      "homeAway": "away",
                      "score": "3",
                      "team": {
                        "displayName": "Miami Dolphins",
                        "abbreviation": "MIA",
                        "color": "008e97",
                        "alternateColor": "fc4c02"
                      }
                    }
                  ],
                  "geoBroadcasts": [
                    {
                      "media": {
                        "shortName": "Fox"
                      }
                    }
                  ]
                }
              ]
            }
          ]
        }
        """

        let events = IPTVSportsChannelMatcher.parseESPNScoreboard(data: Data(json.utf8), league: .nfl)
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event.homeColorHex, "0a2343")
        XCTAssertEqual(event.homeAlternateColorHex, "fc4c02")
        XCTAssertEqual(event.awayColorHex, "008e97")
        XCTAssertEqual(event.awayAlternateColorHex, "fc4c02")
    }

    func testTeamColorResolverSplitsAndFallbacks() {
        // Distinct usable colors are preserved and overly bright colors are tone-mapped into matte range.
        let bright = IPTVSportsTeamColorResolver.resolveSplitColors(
            awayPrimaryHex: "0085ca",
            awayAlternateHex: "000000",
            homePrimaryHex: "4f2683",
            homeAlternateHex: "ffc62f",
            league: .nfl
        )
        let awayHSB = IPTVSportsTeamColorResolver.rgbToHSB(bright.away)
        let homeHSB = IPTVSportsTeamColorResolver.rgbToHSB(bright.home)
        XCTAssertLessThanOrEqual(awayHSB.b, 0.661)
        XCTAssertGreaterThanOrEqual(homeHSB.b, 0.239)
        XCTAssertGreaterThan(awayHSB.b, 0.4)
        XCTAssertTrue(bright.away.blue > bright.away.red)
        XCTAssertTrue(bright.home.red > bright.home.green && bright.home.blue > bright.home.green)

        // Near-white primary falls back to usable alternate color.
        let whitePrimary = IPTVSportsTeamColorResolver.resolveTeamPanelColor(
            primaryHex: "ffffff",
            alternateHex: "cc0000"
        )
        XCTAssertNotNil(whitePrimary)
        if let whitePrimary {
            XCTAssertGreaterThan(whitePrimary.red, 0.7)
            XCTAssertLessThan(whitePrimary.green, 0.1)
        }

        // Ultra-dark primary with vibrant chromatic alternate prefers alternate (e.g. Broncos),
        // while regular dark navy stays navy (e.g. Patriots).
        let broncos = IPTVSportsTeamColorResolver.resolveTeamPanelColor(
            primaryHex: "0a2343",
            alternateHex: "fc4c02"
        )
        XCTAssertNotNil(broncos)
        if let broncos {
            XCTAssertGreaterThan(broncos.red, 0.9)
            XCTAssertLessThan(broncos.blue, 0.1)
        }

        let patriots = IPTVSportsTeamColorResolver.resolveTeamPanelColor(
            primaryHex: "002a5c",
            alternateHex: "c60c30"
        )
        XCTAssertNotNil(patriots)
        if let patriots {
            XCTAssertGreaterThan(patriots.blue, patriots.red)
        }

        // Identical away and home colors are separated so the 50/50 split stays visible.
        let identical = IPTVSportsTeamColorResolver.resolveSplitColors(
            awayPrimaryHex: "00338d",
            awayAlternateHex: "d50a0a",
            homePrimaryHex: "00338d",
            homeAlternateHex: nil,
            league: .nfl
        )
        let dr = identical.away.red - identical.home.red
        let dg = identical.away.green - identical.home.green
        let db = identical.away.blue - identical.home.blue
        XCTAssertGreaterThan(sqrt(dr * dr + dg * dg + db * db), 0.05)

        // Nil or malformed hexes fall back cleanly to distinct league colors.
        let malformed = IPTVSportsTeamColorResolver.resolveSplitColors(
            awayPrimaryHex: "not-a-hex",
            awayAlternateHex: nil,
            homePrimaryHex: nil,
            homeAlternateHex: "12",
            league: .nba
        )
        XCTAssertNotEqual(malformed.away, malformed.home)
    }

    func testCardFormattingLiveStatusAndFooter() {
        XCTAssertEqual(IPTVSportsCardFormatting.liveStatusText("Halftime"), "HALFTIME")
        XCTAssertEqual(IPTVSportsCardFormatting.liveStatusText("5:53 - 2nd"), "5:53 · 2ND")
        XCTAssertEqual(IPTVSportsCardFormatting.liveStatusText("  "), "LIVE")

        XCTAssertEqual(
            IPTVSportsCardFormatting.footerText(
                league: .nfl,
                broadcast: "Fox",
                matchedChannelName: nil,
                extraChannelCount: 0
            ),
            "NFL · FOX"
        )
        XCTAssertEqual(
            IPTVSportsCardFormatting.footerText(
                league: .nfl,
                broadcast: "CBS",
                matchedChannelName: nil,
                extraChannelCount: 0
            ),
            "NFL · CBS"
        )
        XCTAssertEqual(
            IPTVSportsCardFormatting.footerText(
                league: .nfl,
                broadcast: "Fox",
                matchedChannelName: "FOX HD",
                extraChannelCount: 1
            ),
            "NFL · FOX HD +1"
        )
        XCTAssertEqual(
            IPTVSportsCardFormatting.footerText(
                league: .nfl,
                broadcast: nil,
                matchedChannelName: nil,
                extraChannelCount: 0
            ),
            "NFL"
        )
    }

    func testESPNEventIDStripsLeaguePrefix() {
        let prefixed = IPTVSportsEvent(
            id: "nfl:401873103",
            league: .nfl,
            name: "Miami Dolphins at Denver Broncos",
            shortName: "MIA @ DEN",
            homeTeam: "Denver Broncos",
            awayTeam: "Miami Dolphins",
            homeAbbrev: "DEN",
            awayAbbrev: "MIA",
            homeScore: "20",
            awayScore: "3",
            homeLogoURL: nil,
            awayLogoURL: nil,
            statusText: "Halftime",
            state: .live,
            startDate: Date(),
            broadcasts: ["Fox"]
        )
        XCTAssertEqual(prefixed.espnEventID, "401873103")

        let unprefixed = IPTVSportsEvent(
            id: "401999",
            league: .nba,
            name: "Game",
            shortName: "GM",
            homeTeam: "Home",
            awayTeam: "Away",
            homeAbbrev: "HOM",
            awayAbbrev: "AWY",
            homeScore: nil,
            awayScore: nil,
            homeLogoURL: nil,
            awayLogoURL: nil,
            statusText: "",
            state: .upcoming,
            startDate: Date(),
            broadcasts: []
        )
        XCTAssertEqual(unprefixed.espnEventID, "401999")
    }

    func testParseESPNSummaryNFLStatsDrivesAndHeader() throws {
        let json = """
        {
          "header": {
            "competitions": [
              {
                "status": {
                  "type": {
                    "state": "in",
                    "shortDetail": "Halftime"
                  }
                },
                "competitors": [
                  {
                    "homeAway": "away",
                    "score": "3",
                    "team": { "abbreviation": "MIA" }
                  },
                  {
                    "homeAway": "home",
                    "score": "20",
                    "team": { "abbreviation": "DEN" }
                  }
                ]
              }
            ]
          },
          "boxscore": {
            "teams": [
              {
                "homeAway": "away",
                "team": { "abbreviation": "MIA" },
                "statistics": [
                  { "name": "firstDowns", "label": "1st Downs", "displayValue": "7" },
                  { "name": "thirdDownEff", "label": "3rd down efficiency", "displayValue": "2-7" },
                  { "name": "totalYards", "label": "Total Yards", "displayValue": "128" },
                  { "name": "netPassingYards", "label": "Passing", "displayValue": "91" },
                  { "name": "rushingYards", "label": "Rushing", "displayValue": "37" },
                  { "name": "turnovers", "label": "Turnovers", "displayValue": "1" },
                  { "name": "interceptions", "label": "Interceptions thrown", "displayValue": "1" },
                  { "name": "interceptions", "label": "Interceptions thrown", "displayValue": "99" }
                ]
              },
              {
                "homeAway": "home",
                "team": { "abbreviation": "DEN" },
                "statistics": [
                  { "name": "firstDowns", "label": "1st Downs", "displayValue": "13" },
                  { "name": "thirdDownEff", "label": "3rd down efficiency", "displayValue": "4-7" },
                  { "name": "totalYards", "label": "Total Yards", "displayValue": "236" },
                  { "name": "netPassingYards", "label": "Passing", "displayValue": "161" },
                  { "name": "rushingYards", "label": "Rushing", "displayValue": "75" },
                  { "name": "turnovers", "label": "Turnovers", "displayValue": "0" },
                  { "name": "interceptions", "label": "Interceptions thrown", "displayValue": "0" }
                ]
              }
            ]
          },
          "drives": {
            "previous": [
              {
                "plays": [
                  {
                    "id": "p1",
                    "clock": { "displayValue": "14:10" },
                    "period": { "number": 2 },
                    "text": "R.Harvey 5 yd run TOUCHDOWN.",
                    "awayScore": 3,
                    "homeScore": 20,
                    "scoringPlay": true
                  }
                ]
              }
            ],
            "current": {
              "plays": [
                {
                  "id": "p2",
                  "clock": { "displayValue": "12:32" },
                  "period": { "number": 3 },
                  "text": "B.Nix pass incomplete short left.",
                  "awayScore": 3,
                  "homeScore": 20,
                  "scoringPlay": false
                }
              ]
            }
          }
        }
        """

        let summary = IPTVSportsChannelMatcher.parseESPNSummary(
            data: Data(json.utf8),
            league: .nfl,
            awayAbbrev: "MIA",
            homeAbbrev: "DEN"
        )

        XCTAssertEqual(summary.liveAwayScore, "3")
        XCTAssertEqual(summary.liveHomeScore, "20")
        XCTAssertEqual(summary.liveStatusText, "Halftime")

        XCTAssertEqual(
            summary.stats.prefix(6).map { "\($0.label):\($0.awayValue)-\($0.homeValue)" },
            [
                "Total yards:128-236",
                "Passing yards:91-161",
                "Rushing yards:37-75",
                "First downs:7-13",
                "Third downs:2/7-4/7",
                "Turnovers:1-0"
            ]
        )
        XCTAssertEqual(summary.stats.last?.awayValue, "1")

        XCTAssertEqual(summary.plays.count, 2)
        let latest = try XCTUnwrap(summary.plays.first)
        XCTAssertEqual(latest.id, "p2")
        XCTAssertEqual(latest.period, "Q3")
        XCTAssertEqual(latest.clock, "12:32")
        XCTAssertEqual(latest.awayScore, "3")
        XCTAssertEqual(latest.homeScore, "20")
        XCTAssertFalse(latest.isScoringPlay)

        let earlier = try XCTUnwrap(summary.plays.last)
        XCTAssertEqual(earlier.id, "p1")
        XCTAssertEqual(earlier.period, "Q2")
        XCTAssertTrue(earlier.isScoringPlay)
    }

    func testParseESPNSummarySoccerStatsAndKeyEvents() throws {
        let json = """
        {
          "boxscore": {
            "teams": [
              {
                "homeAway": "away",
                "team": { "abbreviation": "FUL" },
                "statistics": [
                  { "name": "possessionPct", "label": "Possession", "displayValue": "51.2" },
                  { "name": "totalShots", "label": "SHOTS", "displayValue": "11" },
                  { "name": "wonCorners", "label": "Corner Kicks", "displayValue": "4" }
                ]
              },
              {
                "homeAway": "home",
                "team": { "abbreviation": "EVE" },
                "statistics": [
                  { "name": "possessionPct", "label": "Possession", "displayValue": "48.8" },
                  { "name": "totalShots", "label": "SHOTS", "displayValue": "20" },
                  { "name": "wonCorners", "label": "Corner Kicks", "displayValue": "11" }
                ]
              }
            ]
          },
          "keyEvents": [
            {
              "id": "k1",
              "clock": { "displayValue": "32'" },
              "type": { "text": "Yellow Card" },
              "text": "Yellow Card for Fulham."
            },
            {
              "id": "k2",
              "clock": { "displayValue": "68'" },
              "type": { "text": "Goal" },
              "text": "Goal! Everton 1, Fulham 1."
            }
          ]
        }
        """

        let summary = IPTVSportsChannelMatcher.parseESPNSummary(
            data: Data(json.utf8),
            league: .premierLeague,
            awayAbbrev: "FUL",
            homeAbbrev: "EVE"
        )

        XCTAssertEqual(
            summary.stats.map { "\($0.label):\($0.awayValue)-\($0.homeValue)" },
            [
                "Possession:51.2%-48.8%",
                "Shots:11-20",
                "Corner kicks:4-11"
            ]
        )

        XCTAssertEqual(summary.plays.count, 2)
        let goal = try XCTUnwrap(summary.plays.first)
        XCTAssertEqual(goal.clock, "68'")
        XCTAssertEqual(goal.period, "Goal")
        XCTAssertTrue(goal.isScoringPlay)

        let card = try XCTUnwrap(summary.plays.last)
        XCTAssertFalse(card.isScoringPlay)
    }

    func testSearchChannelsMatchesNameEPGAndExcludesUnplayable() {
        let srcID = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let unplayableFox = IPTVBaseChannel(
            id: "fox-dead",
            sourceID: srcID,
            sourceName: "US",
            rawChannelID: "0",
            name: "FOX",
            logoURL: nil,
            group: "Sports",
            category: "Sports",
            guideID: nil,
            brandColorIndex: 0,
            logoText: "FOX",
            streamURL: nil
        )
        let containsFox = IPTVBaseChannel(
            id: "us-fox",
            sourceID: srcID,
            sourceName: "US",
            rawChannelID: "1",
            name: "US: Fox Sports 1",
            logoURL: nil,
            group: "Sports",
            category: "Sports",
            guideID: nil,
            brandColorIndex: 1,
            logoText: "FS1",
            streamURL: URL(string: "https://example.test/fs1.m3u8")
        )
        let exactFox = IPTVBaseChannel(
            id: "fox-exact",
            sourceID: srcID,
            sourceName: "US",
            rawChannelID: "2",
            name: "FOX",
            logoURL: nil,
            group: "Broadcast",
            category: "Broadcast",
            guideID: nil,
            brandColorIndex: 2,
            logoText: "FOX",
            streamURL: URL(string: "https://example.test/fox.m3u8")
        )
        let epgBroncos = IPTVBaseChannel(
            id: "tsn-epg",
            sourceID: srcID,
            sourceName: "CA",
            rawChannelID: "3",
            name: "TSN 2",
            logoURL: nil,
            group: "Sports",
            category: "Sports",
            guideID: "tsn2.epg",
            brandColorIndex: 3,
            logoText: "TSN",
            streamURL: URL(string: "https://example.test/tsn2.m3u8")
        )

        let guide: [String: [IPTVProgramme]] = [
            "tsn2.epg": [
                IPTVProgramme(
                    channelID: "tsn2.epg",
                    title: "NFL: Miami Dolphins at Denver Broncos",
                    start: now.addingTimeInterval(-1800),
                    end: now.addingTimeInterval(3600)
                )
            ]
        ]

        let foxResults = IPTVSportsChannelMatcher.searchChannels(
            query: "fox",
            in: [unplayableFox, containsFox, exactFox, epgBroncos],
            guideByChannel: guide,
            now: now
        )
        XCTAssertEqual(foxResults.map(\.id), ["fox-exact", "us-fox"])

        let epgResults = IPTVSportsChannelMatcher.searchChannels(
            query: "broncos",
            in: [unplayableFox, containsFox, exactFox, epgBroncos],
            guideByChannel: guide,
            now: now
        )
        XCTAssertEqual(epgResults.map(\.id), ["tsn-epg"])
    }

    func testChannelMatcherRejectsFalsePositiveBroadcastAndSubstringMatches() {
        let srcID = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        func makeChannel(
            id: String,
            name: String,
            sourceName: String = "US",
            group: String = "Sports",
            category: String = "Sports",
            guideID: String? = nil
        ) -> IPTVBaseChannel {
            IPTVBaseChannel(
                id: id,
                sourceID: srcID,
                sourceName: sourceName,
                rawChannelID: id,
                name: name,
                logoURL: nil,
                group: group,
                category: category,
                guideID: guideID,
                brandColorIndex: 0,
                logoText: "TV",
                streamURL: URL(string: "https://example.test/\(id).m3u8")
            )
        }

        // 1. Basketball matchup "CB San..." must NOT match CBS, while real CBS affiliates and dedicated NFL stream DO match.
        let panthersVikings = IPTVSportsEvent(
            id: "nfl:panthers-vikings",
            league: .nfl,
            name: "Carolina Panthers at Minnesota Vikings",
            shortName: "CAR @ MIN",
            homeTeam: "Minnesota Vikings",
            awayTeam: "Carolina Panthers",
            homeAbbrev: "MIN",
            awayAbbrev: "CAR",
            homeScore: "20",
            awayScore: "0",
            homeLogoURL: nil,
            awayLogoURL: nil,
            statusText: "Halftime",
            state: .live,
            startDate: now.addingTimeInterval(-3600),
            broadcasts: ["CBS"]
        )

        let basketballFalsePositive = makeChannel(
            id: "rigas-cbsan",
            name: "⏱️ Rīgas Zeļļi vs CB San Pablo Burgos",
            sourceName: "Basketball",
            group: "Basketball",
            category: "Basketball"
        )
        let cbsSportsNetwork = makeChannel(id: "cbssn", name: "CBS Sports Network")
        let cbsEast = makeChannel(id: "cbs-east", name: "US: CBS East HD")
        let cbsGlued = makeChannel(id: "cbs-glued", name: "CBSHD")
        let dedicatedNFL = makeChannel(id: "nfl-direct", name: "NFL: Panthers vs Vikings")

        let cbsMatched = IPTVSportsChannelMatcher.match(
            events: [panthersVikings],
            channels: [basketballFalsePositive, cbsSportsNetwork, cbsEast, cbsGlued, dedicatedNFL],
            guideByChannel: [:],
            now: now
        )
        XCTAssertEqual(
            Set(cbsMatched.first?.matchedChannels.map(\.id) ?? []),
            Set(["cbs-east", "cbs-glued", "nfl-direct"])
        )

        // 2. FOX News must NOT match FOX; ESPN 2 must NOT match ESPN; FOX 5 New York HD and US: ESPN FHD DO match.
        let foxNews = makeChannel(id: "fox-news", name: "FOX News HD")
        let fox5 = makeChannel(id: "fox-5", name: "FOX 5 New York HD")
        let espn2 = makeChannel(id: "espn-2", name: "US: ESPN 2 HD")
        let espnMain = makeChannel(id: "espn-main", name: "US: ESPN FHD")

        let dolphinsBroncos = IPTVSportsEvent(
            id: "nfl:mia-den",
            league: .nfl,
            name: "Miami Dolphins at Denver Broncos",
            shortName: "MIA @ DEN",
            homeTeam: "Denver Broncos",
            awayTeam: "Miami Dolphins",
            homeAbbrev: "DEN",
            awayAbbrev: "MIA",
            homeScore: "20",
            awayScore: "3",
            homeLogoURL: nil,
            awayLogoURL: nil,
            statusText: "Halftime",
            state: .live,
            startDate: now.addingTimeInterval(-3600),
            broadcasts: ["FOX"]
        )
        let foxMatched = IPTVSportsChannelMatcher.match(
            events: [dolphinsBroncos],
            channels: [foxNews, fox5],
            guideByChannel: [:],
            now: now
        )
        XCTAssertEqual(foxMatched.first?.matchedChannels.map(\.id), ["fox-5"])

        let nbaOnESPN = IPTVSportsEvent(
            id: "nba:phx-hou",
            league: .nba,
            name: "Phoenix Suns at Houston Rockets",
            shortName: "PHX @ HOU",
            homeTeam: "Houston Rockets",
            awayTeam: "Phoenix Suns",
            homeAbbrev: "HOU",
            awayAbbrev: "PHX",
            homeScore: "80",
            awayScore: "75",
            homeLogoURL: nil,
            awayLogoURL: nil,
            statusText: "Q4",
            state: .live,
            startDate: now.addingTimeInterval(-3600),
            broadcasts: ["ESPN"]
        )
        let espnMatched = IPTVSportsChannelMatcher.match(
            events: [nbaOnESPN],
            channels: [espn2, espnMain],
            guideByChannel: [:],
            now: now
        )
        XCTAssertEqual(espnMatched.first?.matchedChannels.map(\.id), ["espn-main"])

        // 3. Word-boundary team matching: "Movie Theatre" must NOT match "Miami Heat".
        let theatreChannel = makeChannel(id: "theatre-ch", name: "Cinema HD", guideID: "theatre.epg")
        let miamiHeatGame = IPTVSportsEvent(
            id: "nba:mia-bos",
            league: .nba,
            name: "Miami Heat at Boston Celtics",
            shortName: "MIA @ BOS",
            homeTeam: "Boston Celtics",
            awayTeam: "Miami Heat",
            homeAbbrev: "BOS",
            awayAbbrev: "MIA",
            homeScore: "50",
            awayScore: "48",
            homeLogoURL: nil,
            awayLogoURL: nil,
            statusText: "Q2",
            state: .live,
            startDate: now.addingTimeInterval(-1800),
            broadcasts: []
        )
        let theatreGuide: [String: [IPTVProgramme]] = [
            "theatre.epg": [
                IPTVProgramme(
                    channelID: "theatre.epg",
                    title: "Movie Theatre Classics",
                    start: now.addingTimeInterval(-900),
                    end: now.addingTimeInterval(3600)
                )
            ]
        ]
        let heatMatched = IPTVSportsChannelMatcher.match(
            events: [miamiHeatGame],
            channels: [theatreChannel],
            guideByChannel: theatreGuide,
            now: now
        )
        XCTAssertTrue(heatMatched.first?.matchedChannels.isEmpty == true)
    }

    func testParseESPNDateFormatsWithoutSeconds() throws {
        let minuteOnly = try XCTUnwrap(IPTVSportsChannelMatcher.parseESPNDate("2026-12-08T01:15Z"))
        let withSeconds = try XCTUnwrap(IPTVSportsChannelMatcher.parseESPNDate("2026-12-08T01:15:00Z"))
        let withFractional = try XCTUnwrap(IPTVSportsChannelMatcher.parseESPNDate("2026-12-08T01:15:00.250Z"))

        XCTAssertEqual(minuteOnly.timeIntervalSince1970, withSeconds.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(withFractional.timeIntervalSince1970, withSeconds.timeIntervalSince1970 + 0.25, accuracy: 0.001)
        XCTAssertNil(IPTVSportsChannelMatcher.parseESPNDate(""))
        XCTAssertNil(IPTVSportsChannelMatcher.parseESPNDate("not-a-date"))

        let json = """
        {
          "events": [
            {
              "id": "g2",
              "name": "Dallas Cowboys at Seattle Seahawks",
              "shortName": "DAL @ SEA",
              "date": "2026-12-08T01:15Z",
              "competitions": [
                {
                  "status": { "type": { "state": "pre", "shortDetail": "12/7 - 8:15 PM EST" } },
                  "competitors": []
                }
              ]
            },
            {
              "id": "g1",
              "name": "Charlotte Hornets at Toronto Raptors",
              "shortName": "CHA @ TOR",
              "date": "2026-12-08T00:00Z",
              "competitions": [
                {
                  "status": { "type": { "state": "pre", "shortDetail": "12/7 - 7:00 PM EST" } },
                  "competitors": []
                }
              ]
            }
          ]
        }
        """

        let events = IPTVSportsChannelMatcher.parseESPNScoreboard(data: Data(json.utf8), league: .nba)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0].startDate.timeIntervalSince1970 - events[1].startDate.timeIntervalSince1970, 4500, accuracy: 0.001)
    }

    func testNewLeaguesBoxingSuperLigSaudiProLeagueAndMLS() throws {
        XCTAssertEqual(IPTVSportsLeague.mls.displayName, "MLS")
        XCTAssertEqual(IPTVSportsLeague.mls.espnPath, "soccer/usa.1")
        XCTAssertEqual(IPTVSportsLeague.superLig.displayName, "Süper Lig")
        XCTAssertEqual(IPTVSportsLeague.superLig.espnPath, "soccer/tur.1")
        XCTAssertEqual(IPTVSportsLeague.saudiProLeague.displayName, "Saudi Pro League")
        XCTAssertEqual(IPTVSportsLeague.saudiProLeague.espnPath, "soccer/ksa.1")
        XCTAssertEqual(IPTVSportsLeague.boxing.displayName, "Boxing")
        XCTAssertNil(IPTVSportsLeague.boxing.espnPath)

        let tsdbJSON = """
        {
          "events": [
            {
              "idEvent": "2607373",
              "strTimestamp": "2026-12-19T17:00:00",
              "strEvent": "Anthony Cacace vs Nick Ball",
              "dateEvent": "2026-12-19",
              "strTime": "17:00:00",
              "strStatus": ""
            }
          ]
        }
        """

        let openBoxingJSON = """
        [
          {
            "boutId": 7283,
            "date": "2026-12-19",
            "boxers": {
              "boxerA": { "name": { "first": "Anthony", "last": "Cacace", "short": "Cacace" } },
              "boxerB": { "name": { "first": "Nick", "last": "Ball", "short": "Ball" } }
            },
            "status": "SCHEDULED",
            "weight": { "class": "Super Featherweight" },
            "titles": [{ "org": { "name": { "short": "WBA Super" } } }]
          },
          {
            "boutId": 7296,
            "date": "2027-01-09",
            "boxers": {
              "boxerA": { "name": { "first": "Oscar", "last": "Collazo", "short": "Collazo" } },
              "boxerB": { "name": "Joey Canoy" }
            },
            "status": "SCHEDULED",
            "weight": { "class": "Minimumweight" },
            "titles": []
          }
        ]
        """

        let tsdbEvents = IPTVSportsChannelMatcher.parseTheSportsDBBoxing(data: Data(tsdbJSON.utf8))
        XCTAssertEqual(tsdbEvents.count, 1)
        XCTAssertEqual(tsdbEvents[0].awayTeam, "Anthony Cacace")
        XCTAssertEqual(tsdbEvents[0].homeTeam, "Nick Ball")
        XCTAssertEqual(tsdbEvents[0].state, .upcoming)

        let obEvents = IPTVSportsChannelMatcher.parseOpenBoxingScheduled(data: Data(openBoxingJSON.utf8))
        XCTAssertEqual(obEvents.count, 2)
        XCTAssertEqual(obEvents[0].statusText, "WBA Super · Super Featherweight")
        XCTAssertEqual(obEvents[1].homeTeam, "Joey Canoy")

        let merged = IPTVSportsChannelMatcher.mergeBoxingEvents(tsdb: tsdbEvents, openBoxing: obEvents)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].id, "boxing:tsdb:2607373")
        XCTAssertEqual(merged[1].id, "boxing:ob:7296")

        // Boxing fighter EPG / channel matching works cleanly without conflicting combat tags.
        let srcID = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let boxingChannel = IPTVBaseChannel(
            id: "dazn-box",
            sourceID: srcID,
            sourceName: "Boxing",
            rawChannelID: "1",
            name: "DAZN Boxing: Cacace vs Ball",
            logoURL: nil,
            group: "Boxing",
            category: "Sports",
            guideID: nil,
            brandColorIndex: 0,
            logoText: "DAZN",
            streamURL: URL(string: "https://example.test/boxing.m3u8")
        )
        let matchedBoxing = IPTVSportsChannelMatcher.match(
            events: [merged[0]],
            channels: [boxingChannel],
            guideByChannel: [:],
            now: now
        )
        XCTAssertEqual(matchedBoxing.first?.matchedChannels.map(\.id), ["dazn-box"])

        // New leagues work in IPTVSportsPreferencesStore reordering & toggling.
        var prefs = IPTVSportsPreferences.defaults
        while prefs.enabledRankedLeagues.first != .superLig {
            prefs = IPTVSportsPreferencesStore.moving(.superLig, delta: -1, in: prefs)
        }
        XCTAssertEqual(prefs.enabledRankedLeagues.first, .superLig)
        prefs = IPTVSportsPreferencesStore.toggling(.saudiProLeague, in: prefs)
        XCTAssertFalse(prefs.isEnabled(.saudiProLeague))
        XCTAssertTrue(prefs.filterBarLeagues.contains(.boxing))
    }

    func testParseESPNSummarySoccerFormationsLineupsAndCoordinates() {
        for soccerLeague in [
            IPTVSportsLeague.mls, .premierLeague, .championsLeague, .laLiga,
            .serieA, .bundesliga, .superLig, .saudiProLeague
        ] {
            XCTAssertTrue(soccerLeague.isSoccer)
        }
        for nonSoccer in [
            IPTVSportsLeague.all, .nfl, .nba, .nhl, .mlb, .ufc, .boxing, .f1, .pdcDarts
        ] {
            XCTAssertFalse(nonSoccer.isSoccer)
        }

        let json: [String: Any] = [
            "rosters": [
                [
                    "homeAway": "away",
                    "formation": "4-2-3-1",
                    "team": [
                        "displayName": "Al Nassr",
                        "abbreviation": "NSR"
                    ],
                    "roster": [
                        [
                            "starter": true, "jersey": "24", "formationPlace": "1",
                            "athlete": ["id": "a1", "displayName": "Bento", "shortName": "Bento"],
                            "position": ["abbreviation": "G", "displayName": "Goalkeeper"],
                            "stats": [["name": "saves", "value": 3]]
                        ],
                        [
                            "starter": true, "jersey": "12", "formationPlace": "2",
                            "athlete": ["id": "a2", "displayName": "Nawaf Boushal", "shortName": "N. Boushal"],
                            "position": ["abbreviation": "RB", "displayName": "Right Back"]
                        ],
                        [
                            "starter": true, "jersey": "83", "formationPlace": "3",
                            "athlete": ["id": "a3", "displayName": "Salem Al Najdi", "shortName": "S. Al Najdi"],
                            "position": ["abbreviation": "LB", "displayName": "Left Back"]
                        ],
                        [
                            "starter": true, "jersey": "11", "formationPlace": "4",
                            "athlete": ["id": "a4", "displayName": "Sidney Costa", "shortName": "S. Costa"],
                            "position": ["abbreviation": "LM", "displayName": "Left Midfielder"],
                            "stats": [["name": "totalGoals", "value": 1]]
                        ],
                        [
                            "starter": true, "jersey": "3", "formationPlace": "5",
                            "athlete": ["id": "a5", "displayName": "Mohamed Simakan", "shortName": "M. Simakan"],
                            "position": ["abbreviation": "CD-R", "displayName": "Center Right Defender"],
                            "plays": [["clock": ["displayValue": "8'"], "scoringPlay": true, "didScore": true, "ownGoal": false]]
                        ],
                        [
                            "starter": true, "jersey": "4", "formationPlace": "6",
                            "athlete": ["id": "a6", "displayName": "Nader Al Sharari", "shortName": "N. Al Sharari"],
                            "position": ["abbreviation": "CD-L", "displayName": "Center Left Defender"]
                        ],
                        [
                            "starter": true, "jersey": "20", "formationPlace": "7",
                            "athlete": ["id": "a7", "displayName": "Ângelo Gabriel", "shortName": "Ângelo Gabriel"],
                            "position": ["abbreviation": "AM-R", "displayName": "Attacking Midfielder Right"],
                            "stats": [["name": "goalAssists", "value": 2]],
                            "plays": [["clock": ["displayValue": "8'"], "scoringPlay": true, "didAssist": true]]
                        ],
                        [
                            "starter": true, "jersey": "56", "formationPlace": "8",
                            "athlete": ["id": "a8", "displayName": "Rakan Al Ghamdi", "shortName": "R. Al Ghamdi"],
                            "position": ["abbreviation": "RM", "displayName": "Right Midfielder"]
                        ],
                        [
                            "starter": true, "jersey": "7", "formationPlace": "9",
                            "athlete": ["id": "a9", "displayName": "Cristiano Ronaldo", "shortName": "C. Ronaldo"],
                            "position": ["abbreviation": "F", "displayName": "Forward"],
                            "stats": [["name": "totalShots", "value": 4], ["name": "shotsOnTarget", "value": 2]]
                        ],
                        [
                            "starter": true, "jersey": "79", "formationPlace": "10",
                            "athlete": ["id": "a10", "displayName": "João Félix", "shortName": "J. Félix"],
                            "position": ["abbreviation": "AM", "displayName": "Attacking Midfielder"],
                            "subbedOut": true,
                            "plays": [["clock": ["displayValue": "71'"], "substitution": true, "yellowCard": true]]
                        ],
                        [
                            "starter": true, "jersey": "10", "formationPlace": "11",
                            "athlete": ["id": "a11", "displayName": "Sadio Mané", "shortName": "S. Mané"],
                            "position": ["abbreviation": "AM-L", "displayName": "Attacking Midfielder Left"]
                        ],
                        [
                            "starter": false, "jersey": "29", "formationPlace": "0",
                            "athlete": ["id": "a12", "displayName": "Abdulrahman Ghareeb", "shortName": "A. Ghareeb"],
                            "position": ["abbreviation": "SUB", "displayName": "Substitute"],
                            "subbedIn": true,
                            "plays": [["clock": ["displayValue": "71'"], "substitution": true]]
                        ],
                        [
                            "starter": false, "jersey": "2", "formationPlace": "0",
                            "athlete": ["id": "a13", "displayName": "Sultan Al-Ghannam", "shortName": "S. Al-Ghannam"],
                            "position": ["abbreviation": "SUB", "displayName": "Substitute"]
                        ]
                    ]
                ],
                [
                    "homeAway": "home",
                    "formation": "4-4-2",
                    "team": [
                        "displayName": "Al Fayha",
                        "abbreviation": "FAY"
                    ],
                    "roster": [
                        ["starter": true, "jersey": "52", "formationPlace": "1", "athlete": ["id": "h1", "displayName": "O. Mosquera", "shortName": "O. Mosquera"], "position": ["abbreviation": "G"]],
                        ["starter": true, "jersey": "22", "formationPlace": "2", "athlete": ["id": "h2", "displayName": "M. Al Baqawi", "shortName": "M. Al Baqawi"], "position": ["abbreviation": "RB"]],
                        ["starter": true, "jersey": "77", "formationPlace": "3", "athlete": ["id": "h3", "displayName": "R. Enad", "shortName": "R. Enad"], "position": ["abbreviation": "LB"]],
                        ["starter": true, "jersey": "21", "formationPlace": "5", "athlete": ["id": "h5", "displayName": "Z. Al Sahafi", "shortName": "Z. Al Sahafi"], "position": ["abbreviation": "CD-R"]],
                        ["starter": true, "jersey": "25", "formationPlace": "6", "athlete": ["id": "h6", "displayName": "O. Colley", "shortName": "O. Colley"], "position": ["abbreviation": "CD-L"]],
                        ["starter": true, "jersey": "6", "formationPlace": "11", "athlete": ["id": "h11", "displayName": "A. Al Hussain", "shortName": "A. Al Hussain"], "position": ["abbreviation": "LM"]],
                        ["starter": true, "jersey": "5", "formationPlace": "8", "athlete": ["id": "h8", "displayName": "Hugo Moura", "shortName": "Hugo Moura"], "position": ["abbreviation": "CM-L"]],
                        ["starter": true, "jersey": "30", "formationPlace": "4", "athlete": ["id": "h4", "displayName": "A. Semedo", "shortName": "A. Semedo"], "position": ["abbreviation": "CM-R"]],
                        ["starter": true, "jersey": "40", "formationPlace": "7", "athlete": ["id": "h7", "displayName": "Yago Souza", "shortName": "Yago Souza"], "position": ["abbreviation": "RM"]],
                        ["starter": true, "jersey": "10", "formationPlace": "9", "athlete": ["id": "h9", "displayName": "F. Sakala", "shortName": "F. Sakala"], "position": ["abbreviation": "CF-L"]],
                        ["starter": true, "jersey": "17", "formationPlace": "10", "athlete": ["id": "h10", "displayName": "Lázaro", "shortName": "Lázaro"], "position": ["abbreviation": "CF-R"]]
                    ]
                ]
            ]
        ]
        let data = try! JSONSerialization.data(withJSONObject: json)

        let summary = IPTVSportsChannelMatcher.parseESPNSummary(
            data: data,
            league: .saudiProLeague,
            awayAbbrev: "NSR",
            homeAbbrev: "FAY"
        )

        XCTAssertEqual(summary.awayFormation?.formation, "4-2-3-1")
        XCTAssertEqual(summary.homeFormation?.formation, "4-4-2")
        XCTAssertEqual(summary.awayFormation?.starters.count, 11)
        XCTAssertEqual(summary.awayFormation?.substitutes.count, 2)
        XCTAssertEqual(summary.homeFormation?.starters.count, 11)

        let awayByID = Dictionary(uniqueKeysWithValues: (summary.awayFormation?.starters ?? []).map { ($0.id, $0) })
        // Line progression in 4-2-3-1: GK < Def < Pivots (LM/RM) < AM trio < Striker
        XCTAssertLessThan(awayByID["a1"]!.pitchX, awayByID["a3"]!.pitchX)
        XCTAssertLessThan(awayByID["a3"]!.pitchX, awayByID["a4"]!.pitchX)
        XCTAssertLessThan(awayByID["a4"]!.pitchX, awayByID["a10"]!.pitchX)
        XCTAssertLessThan(awayByID["a10"]!.pitchX, awayByID["a9"]!.pitchX)
        XCTAssertEqual(awayByID["a4"]!.pitchX, awayByID["a8"]!.pitchX, accuracy: 0.001)
        XCTAssertEqual(awayByID["a11"]!.pitchX, awayByID["a7"]!.pitchX, accuracy: 0.001)

        // Left-to-right wing ordering (LB < CD-L < CD-R < RB; AM-L < AM < AM-R)
        XCTAssertLessThan(awayByID["a3"]!.pitchY, awayByID["a6"]!.pitchY)
        XCTAssertLessThan(awayByID["a6"]!.pitchY, awayByID["a5"]!.pitchY)
        XCTAssertLessThan(awayByID["a5"]!.pitchY, awayByID["a2"]!.pitchY)
        XCTAssertLessThan(awayByID["a11"]!.pitchY, awayByID["a10"]!.pitchY)
        XCTAssertLessThan(awayByID["a10"]!.pitchY, awayByID["a7"]!.pitchY)

        // Assist does NOT inflate goalCount; didScore and totalGoals work accurately
        XCTAssertEqual(awayByID["a5"]?.goalCount, 1)
        XCTAssertEqual(awayByID["a7"]?.goalCount, 0)
        XCTAssertEqual(awayByID["a7"]?.assistCount, 2)
        XCTAssertEqual(awayByID["a10"]?.yellowCards, 1)
        XCTAssertEqual(awayByID["a10"]?.subbedOut, true)
        XCTAssertEqual(awayByID["a10"]?.subClock, "71'")

        // Subbed-in substitute is sorted before unused bench players
        XCTAssertEqual(summary.awayFormation?.substitutes.first?.id, "a12")
        XCTAssertEqual(summary.awayFormation?.substitutes.first?.subbedIn, true)
        XCTAssertEqual(summary.awayFormation?.substitutes.first?.subClock, "71'")

        // Non-soccer league ignores soccer formation parsing
        let nflSummary = IPTVSportsChannelMatcher.parseESPNSummary(
            data: data,
            league: .nfl,
            awayAbbrev: "NSR",
            homeAbbrev: "FAY"
        )
        XCTAssertNil(nflSummary.awayFormation)
        XCTAssertNil(nflSummary.homeFormation)
    }

    func testCombatPromotionalArtworkAndMainEventFighterExtraction() {
        // 1. Boxing TSDB promotional artwork extraction + OpenBoxing metadata merge
        let tsdbBoxingJSON: [String: Any] = [
            "events": [
                [
                    "idEvent": "2409001",
                    "strEvent": "Anthony Cacace vs Nick Ball",
                    "dateEvent": "2026-12-19",
                    "strTimestamp": "2026-12-19T21:00:00",
                    "strStatus": "NS",
                    "strPoster": "https://r2.thesportsdb.com/images/media/event/poster/cacace_ball.jpg",
                    "strThumb": "https://r2.thesportsdb.com/images/media/event/thumb/cacace_ball_thumb.jpg"
                ]
            ]
        ]
        let obBoxingJSON: [[String: Any]] = [
            [
                "boutId": 7283,
                "date": "2026-12-19",
                "status": "SCHEDULED",
                "weight": ["class": "Super Featherweight"],
                "titles": [["org": ["name": ["short": "WBA Super"]]]],
                "boxers": [
                    "boxerA": ["name": ["first": "Anthony", "last": "Cacace", "short": "Cacace"]],
                    "boxerB": ["name": ["first": "Nick", "last": "Ball", "short": "Ball"]]
                ]
            ]
        ]
        let tsdbBoxing = IPTVSportsChannelMatcher.parseTheSportsDBBoxing(data: try! JSONSerialization.data(withJSONObject: tsdbBoxingJSON))
        let obBoxing = IPTVSportsChannelMatcher.parseOpenBoxingScheduled(data: try! JSONSerialization.data(withJSONObject: obBoxingJSON))
        let mergedBoxing = IPTVSportsChannelMatcher.mergeBoxingEvents(tsdb: tsdbBoxing, openBoxing: obBoxing)

        XCTAssertEqual(mergedBoxing.count, 1)
        XCTAssertEqual(mergedBoxing.first?.artworkURL?.absoluteString, "https://r2.thesportsdb.com/images/media/event/thumb/cacace_ball_thumb.jpg")
        XCTAssertEqual(mergedBoxing.first?.statusText, "WBA Super · Super Featherweight")

        // 2. UFC main event selection + athlete headshots + promo artwork enrichment
        let ufcScoreboardJSON: [String: Any] = [
            "events": [
                [
                    "id": "600062421",
                    "name": "UFC Fight Night: Rodriguez vs. Garcia",
                    "shortName": "UFC Fight Night",
                    "date": "2026-12-19T23:00Z",
                    "competitions": [
                        [
                            "id": "prelim-1",
                            "type": ["abbreviation": "W Strawweight"],
                            "broadcasts": [["names": ["ESPN+"]]],
                            "status": ["type": ["state": "pre", "shortDetail": "Scheduled"]],
                            "competitors": [
                                ["id": "3102702", "order": 1, "athlete": ["fullName": "Sam Hughes", "shortName": "S. Hughes"]],
                                ["id": "4348673", "order": 2, "athlete": ["fullName": "Karolina Kowalkiewicz", "shortName": "K. Kowalkiewicz"]]
                            ]
                        ],
                        [
                            "id": "main-1",
                            "type": ["abbreviation": "Featherweight"],
                            "status": ["type": ["state": "pre", "shortDetail": "Scheduled"]],
                            "competitors": [
                                ["id": "3023804", "order": 2, "athlete": ["displayName": "Steve Garcia", "shortName": "S. Garcia"]],
                                ["id": "3155420", "order": 1, "athlete": ["displayName": "Yair Rodriguez", "shortName": "Y. Rodriguez"]]
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let ufcParsed = IPTVSportsChannelMatcher.parseESPNScoreboard(
            data: try! JSONSerialization.data(withJSONObject: ufcScoreboardJSON),
            league: .ufc
        )
        XCTAssertEqual(ufcParsed.count, 1)
        XCTAssertEqual(ufcParsed.first?.homeTeam, "Steve Garcia")
        XCTAssertEqual(ufcParsed.first?.awayTeam, "Yair Rodriguez")
        XCTAssertEqual(ufcParsed.first?.homeLogoURL?.absoluteString, "https://a.espncdn.com/i/headshots/mma/players/full/3023804.png")
        XCTAssertEqual(ufcParsed.first?.awayLogoURL?.absoluteString, "https://a.espncdn.com/i/headshots/mma/players/full/3155420.png")
        XCTAssertEqual(ufcParsed.first?.broadcasts, ["ESPN+"])
        XCTAssertEqual(ufcParsed.first?.statusText, "Featherweight")

        let ufcNewsJSON: [String: Any] = [
            "articles": [
                [
                    "headline": "Yair Rodriguez vs. Steve Garcia headlines UFC Fight Night",
                    "description": "Featherweight contenders square off in main event.",
                    "images": [
                        ["url": "https://a.espncdn.com/photo/2026/1218/ufc_rodriguez_garcia_16x9.jpg"]
                    ]
                ]
            ]
        ]
        let ufcEnrichedFromNews = IPTVSportsChannelMatcher.enrichUFCEvents(
            ufcParsed,
            tsdbData: nil,
            newsData: try! JSONSerialization.data(withJSONObject: ufcNewsJSON)
        )
        XCTAssertEqual(
            ufcEnrichedFromNews.first?.artworkURL?.absoluteString,
            "https://a.espncdn.com/photo/2026/1218/ufc_rodriguez_garcia_16x9.jpg"
        )

        let ufcTSDBJSON: [String: Any] = [
            "events": [
                [
                    "strEvent": "UFC Fight Night 296 Rodríguez vs Garcia",
                    "dateEvent": "2026-12-19",
                    "strThumb": "https://r2.thesportsdb.com/images/media/event/thumb/ufc_fn_296.jpg"
                ]
            ]
        ]
        let ufcEnrichedFromTSDB = IPTVSportsChannelMatcher.enrichUFCEvents(
            ufcParsed,
            tsdbData: try! JSONSerialization.data(withJSONObject: ufcTSDBJSON),
            newsData: try! JSONSerialization.data(withJSONObject: ufcNewsJSON)
        )
        XCTAssertEqual(
            ufcEnrichedFromTSDB.first?.artworkURL?.absoluteString,
            "https://r2.thesportsdb.com/images/media/event/thumb/ufc_fn_296.jpg"
        )
    }

    func testPDCDartsParsingDeduplicationAndChannelMatching() throws {
        XCTAssertEqual(IPTVSportsLeague.pdcDarts.displayName, "PDC Darts")
        XCTAssertNil(IPTVSportsLeague.pdcDarts.espnPath)
        XCTAssertFalse(IPTVSportsLeague.pdcDarts.isCombat)
        XCTAssertFalse(IPTVSportsLeague.pdcDarts.isSoccer)

        // 1. Day event with session matchups in strResult (scheduled + completed)
        let richDayJSON: [String: Any] = [
            "events": [
                [
                    "idEvent": "2654327",
                    "idLeague": "4554",
                    "strLeague": "PDC Darts",
                    "strLeagueBadge": "https://r2.thesportsdb.com/images/media/league/badge/pdc.png",
                    "strEvent": "Paddy Power World Darts Championship Round 2 Day 1",
                    "dateEvent": "2026-12-20",
                    "strTime": "00:00:00",
                    "strStatus": "",
                    "strVenue": "Alexandra Palace",
                    "strThumb": "https://r2.thesportsdb.com/images/media/event/thumb/wc_day1.jpg",
                    "strResult": "Afternoon Session (1230 GMT)\r\n1 Man Lok Leung 3-0 Richard Veenstra (3-0, 3-1, 3-2)\r\nCor Dekker v Ian White\r\n\r\nEvening Session (1900 GMT)\r\nLuke Littler v Adam Sevada"
                ],
                [
                    "idEvent": "9999999",
                    "idLeague": "9999",
                    "strLeague": "Other League",
                    "strEvent": "Ignored Event",
                    "dateEvent": "2026-12-20"
                ]
            ]
        ]

        // Duplicate sparse payload for the same event ID should lose to the richer payload.
        let sparseDuplicateJSON: [String: Any] = [
            "events": [
                [
                    "idEvent": "2654327",
                    "idLeague": "4554",
                    "strLeague": "PDC Darts",
                    "strLeagueBadge": "https://r2.thesportsdb.com/images/media/league/badge/pdc.png",
                    "strEvent": "Paddy Power World Darts Championship Round 2 Day 1",
                    "dateEvent": "2026-12-20",
                    "strTime": "00:00:00",
                    "strStatus": "",
                    "strResult": ""
                ],
                [
                    "idEvent": "2654329",
                    "idLeague": "4554",
                    "strLeague": "PDC Darts",
                    "strLeagueBadge": "https://r2.thesportsdb.com/images/media/league/badge/pdc.png",
                    "strEvent": "Paddy Power World Darts Championship Round 2 Day 2",
                    "dateEvent": "2026-12-21",
                    "strTime": "00:00:00",
                    "strStatus": "",
                    "strVenue": "Alexandra Palace",
                    "strResult": ""
                ]
            ]
        ]

        let parsed = IPTVSportsChannelMatcher.parseTheSportsDBPDCDartsPayloads([
            try JSONSerialization.data(withJSONObject: sparseDuplicateJSON),
            try JSONSerialization.data(withJSONObject: richDayJSON)
        ])

        XCTAssertEqual(parsed.count, 4)

        let completed = try XCTUnwrap(parsed.first { $0.awayTeam == "Man Lok Leung" })
        XCTAssertEqual(completed.state, .final)
        XCTAssertEqual(completed.awayScore, "3")
        XCTAssertEqual(completed.homeScore, "0")
        XCTAssertEqual(completed.statusText, "3-0, 3-1, 3-2")

        let afternoon = try XCTUnwrap(parsed.first { $0.awayTeam == "Cor Dekker" })
        XCTAssertEqual(afternoon.state, .upcoming)
        XCTAssertEqual(afternoon.homeTeam, "Ian White")
        XCTAssertEqual(afternoon.statusText, "Afternoon Session")
        XCTAssertEqual(afternoon.artworkURL?.absoluteString, "https://r2.thesportsdb.com/images/media/event/thumb/wc_day1.jpg")
        XCTAssertEqual(afternoon.startDate, ISO8601DateFormatter().date(from: "2026-12-20T12:30:00Z"))

        let evening = try XCTUnwrap(parsed.first { $0.awayTeam == "Luke Littler" })
        XCTAssertEqual(evening.state, .upcoming)
        XCTAssertEqual(evening.homeTeam, "Adam Sevada")
        XCTAssertEqual(evening.statusText, "Evening Session")
        XCTAssertEqual(evening.startDate, ISO8601DateFormatter().date(from: "2026-12-20T19:00:00Z"))

        let fallbackDay = try XCTUnwrap(parsed.first { $0.id == "pdcDarts:tsdb:2654329" })
        XCTAssertEqual(fallbackDay.state, .upcoming)
        XCTAssertEqual(fallbackDay.awayTeam, "")
        XCTAssertEqual(fallbackDay.homeAbbrev, "PDC")
        XCTAssertEqual(fallbackDay.homeLogoURL?.absoluteString, "https://r2.thesportsdb.com/images/media/league/badge/pdc.png")
        XCTAssertEqual(fallbackDay.statusText, "Alexandra Palace")
        XCTAssertEqual(fallbackDay.startDate, ISO8601DateFormatter().date(from: "2026-12-21T12:30:00Z"))

        // 2. Channel matching & conflicting sport tag isolation
        let srcID = UUID()
        let dartsChannel = IPTVBaseChannel(
            id: "ch-darts", sourceID: srcID, sourceName: "UK Sports", rawChannelID: "1",
            name: "UK: Sky Sports Darts HD", logoURL: nil, group: "Sports", category: "Sports",
            guideID: "sky.darts", brandColorIndex: 0, logoText: "DAR",
            streamURL: URL(string: "https://example.test/darts.m3u8")
        )
        let dartsNewsChannel = IPTVBaseChannel(
            id: "ch-darts-news", sourceID: srcID, sourceName: "UK Sports", rawChannelID: "2",
            name: "Sky Sports Darts News", logoURL: nil, group: "News", category: "News",
            guideID: nil, brandColorIndex: 1, logoText: "NEW",
            streamURL: URL(string: "https://example.test/news.m3u8")
        )
        let mainEventChannel = IPTVBaseChannel(
            id: "ch-main", sourceID: srcID, sourceName: "UK Sports", rawChannelID: "3",
            name: "Sky Sports Main Event HD", logoURL: nil, group: "Sports", category: "Sports",
            guideID: "sky.main", brandColorIndex: 2, logoText: "SKM",
            streamURL: URL(string: "https://example.test/main.m3u8")
        )

        let eveningStart = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-20T19:00:00Z"))
        let day2Start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T12:30:00Z"))
        let guide: [String: [IPTVProgramme]] = [
            "sky.darts": [
                IPTVProgramme(
                    channelID: "sky.darts",
                    title: "World Darts Championship: Luke Littler vs Adam Sevada",
                    start: eveningStart,
                    end: eveningStart.addingTimeInterval(3600)
                ),
                IPTVProgramme(
                    channelID: "sky.darts",
                    title: "World Darts Championship Live",
                    start: day2Start,
                    end: day2Start.addingTimeInterval(3600)
                )
            ],
            "sky.main": [
                IPTVProgramme(
                    channelID: "sky.main",
                    title: "PDC Darts: World Darts Championship",
                    start: day2Start,
                    end: day2Start.addingTimeInterval(3600)
                )
            ]
        ]

        let matched = IPTVSportsChannelMatcher.match(
            events: [evening, fallbackDay],
            channels: [dartsChannel, dartsNewsChannel, mainEventChannel],
            guideByChannel: guide,
            now: eveningStart
        )

        let eveningMatch = try XCTUnwrap(matched.first { $0.event.id == evening.id })
        XCTAssertEqual(eveningMatch.channelMatches.first?.channel.id, dartsChannel.id)
        XCTAssertEqual(eveningMatch.channelMatches.first?.confidence, .confident)
        XCTAssertFalse(eveningMatch.matchedChannels.contains { $0.id == dartsNewsChannel.id })

        let day2Match = try XCTUnwrap(matched.first { $0.event.id == fallbackDay.id })
        XCTAssertEqual(day2Match.channelMatches.first?.channel.id, dartsChannel.id)
        XCTAssertEqual(day2Match.channelMatches.first?.confidence, .confident)
        XCTAssertTrue(day2Match.channelMatches.contains { $0.channel.id == mainEventChannel.id && $0.confidence == .epg })

        // Non-darts events must still reject darts-tagged channels.
        let nflEvent = IPTVSportsEvent(
            id: "nfl:test-darts-conflict",
            league: .nfl,
            name: "Away at Home",
            shortName: "AWY @ HOM",
            homeTeam: "Home Team",
            awayTeam: "Away Team",
            homeAbbrev: "HOM",
            awayAbbrev: "AWY",
            homeScore: nil,
            awayScore: nil,
            homeLogoURL: nil,
            awayLogoURL: nil,
            statusText: "Scheduled",
            state: .upcoming,
            startDate: eveningStart,
            broadcasts: ["Sky Sports"]
        )
        let nflMatched = IPTVSportsChannelMatcher.match(
            events: [nflEvent],
            channels: [dartsChannel],
            guideByChannel: [:],
            now: eveningStart
        )
        XCTAssertTrue(nflMatched.first?.matchedChannels.isEmpty == true)

        // EPG discovery includes PDC/Darts programmes.
        XCTAssertTrue(IPTVChannelFilter.isSportsEventTitle("PDC World Darts Championship"))
        XCTAssertFalse(IPTVChannelFilter.isSportsEventTitle("Darts Highlights"))
    }

    func testPDCDartsAPIKeyStoreAndV2LivescoreMerge() throws {
        final class InMemoryKeyStorage: IPTVPDCDartsAPIKeyStorage, @unchecked Sendable {
            private let lock = NSLock()
            private var values: [String: String] = [:]

            func read(profileID: String) -> String? {
                lock.withLock { values[profileID] }
            }

            func write(_ apiKey: String, profileID: String) {
                lock.withLock { values[profileID] = apiKey }
            }

            func remove(profileID: String) {
                lock.withLock { values.removeValue(forKey: profileID) }
            }
        }

        let storage = InMemoryKeyStorage()
        XCTAssertNil(IPTVPDCDartsAPIKeyStore.load(profileID: "profile-a", storage: storage))

        IPTVPDCDartsAPIKeyStore.save("  tsdb-v2-secret  ", profileID: "profile-a", storage: storage)
        XCTAssertEqual(IPTVPDCDartsAPIKeyStore.load(profileID: "profile-a", storage: storage), "tsdb-v2-secret")
        XCTAssertNil(IPTVPDCDartsAPIKeyStore.load(profileID: "profile-b", storage: storage))

        // Saving whitespace removes the stored key cleanly.
        IPTVPDCDartsAPIKeyStore.save("   ", profileID: "profile-a", storage: storage)
        XCTAssertNil(IPTVPDCDartsAPIKeyStore.load(profileID: "profile-a", storage: storage))

        IPTVPDCDartsAPIKeyStore.save("key-1", profileID: "profile-a", storage: storage)
        IPTVPDCDartsAPIKeyStore.remove(profileID: "profile-a", storage: storage)
        XCTAssertNil(IPTVPDCDartsAPIKeyStore.load(profileID: "profile-a", storage: storage))

        // Parse TSDB v2 livescore payload (filters strictly to PDC Darts).
        let liveJSON: [String: Any] = [
            "livescore": [
                [
                    "idEvent": "2999001",
                    "idLeague": "4554",
                    "strLeague": "PDC Darts",
                    "strEvent": "Luke Littler vs Adam Sevada",
                    "strHomeTeam": "Adam Sevada",
                    "strAwayTeam": "Luke Littler",
                    "intHomeScore": 1,
                    "intAwayScore": 2,
                    "strStatus": "Live",
                    "strProgress": "Set 4",
                    "dateEvent": "2026-12-20",
                    "strEventTime": "19:00:00"
                ],
                [
                    "idEvent": "2999002",
                    "idLeague": "4554",
                    "strLeague": "PDC Darts",
                    "strEvent": "Michael van Gerwen vs Gerwyn Price",
                    "strHomeTeam": "Michael van Gerwen",
                    "strAwayTeam": "Gerwyn Price",
                    "intHomeScore": "3",
                    "intAwayScore": "2",
                    "strStatus": "Live",
                    "strProgress": "Leg 9",
                    "dateEvent": "2026-12-20",
                    "strEventTime": "20:15:00"
                ],
                [
                    "idEvent": "8888001",
                    "idLeague": "4328",
                    "strLeague": "English Premier League",
                    "strEvent": "Arsenal vs Chelsea",
                    "intHomeScore": 1,
                    "intAwayScore": 0,
                    "strStatus": "Live"
                ]
            ]
        ]

        let liveEvents = IPTVSportsChannelMatcher.parseTheSportsDBV2PDCDartsLivescores(
            data: try JSONSerialization.data(withJSONObject: liveJSON)
        )
        XCTAssertEqual(liveEvents.count, 2)
        XCTAssertEqual(liveEvents[0].state, .live)
        XCTAssertEqual(liveEvents[0].awayScore, "2")
        XCTAssertEqual(liveEvents[0].homeScore, "1")
        XCTAssertEqual(liveEvents[0].statusText, "Set 4")

        // Null livescore degrades cleanly.
        XCTAssertTrue(
            IPTVSportsChannelMatcher.parseTheSportsDBV2PDCDartsLivescores(
                data: Data(#"{"livescore":null}"#.utf8)
            ).isEmpty
        )

        // Merging replaces matching scheduled card (preserving v1 artwork) and keeps unmatched live + upcoming cards.
        let scheduledMatch = IPTVSportsEvent(
            id: "pdcDarts:tsdb:2654327:m1",
            league: .pdcDarts,
            name: "Luke Littler vs Adam Sevada",
            shortName: "Luke Littler vs Adam Sevada",
            homeTeam: "Adam Sevada",
            awayTeam: "Luke Littler",
            homeAbbrev: "SEVA",
            awayAbbrev: "LITT",
            homeScore: nil,
            awayScore: nil,
            homeLogoURL: nil,
            awayLogoURL: nil,
            artworkURL: URL(string: "https://r2.thesportsdb.com/images/media/event/thumb/wc_day1.jpg"),
            statusText: "Evening Session",
            state: .upcoming,
            startDate: try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-20T19:00:00Z")),
            broadcasts: []
        )
        let otherUpcoming = IPTVSportsEvent(
            id: "pdcDarts:tsdb:2654329",
            league: .pdcDarts,
            name: "World Darts Championship Day 2",
            shortName: "World Darts Championship Day 2",
            homeTeam: "World Darts Championship Day 2",
            awayTeam: "",
            homeAbbrev: "PDC",
            awayAbbrev: "",
            homeScore: nil,
            awayScore: nil,
            homeLogoURL: nil,
            awayLogoURL: nil,
            statusText: "Alexandra Palace",
            state: .upcoming,
            startDate: try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T12:30:00Z")),
            broadcasts: []
        )

        let merged = IPTVSportsChannelMatcher.mergePDCDartsEvents(
            schedule: [scheduledMatch, otherUpcoming],
            live: liveEvents
        )
        XCTAssertEqual(merged.count, 3)
        let mergedLittler = try XCTUnwrap(merged.first { $0.awayTeam == "Luke Littler" })
        XCTAssertEqual(mergedLittler.state, .live)
        XCTAssertEqual(mergedLittler.awayScore, "2")
        XCTAssertEqual(mergedLittler.homeScore, "1")
        XCTAssertEqual(mergedLittler.statusText, "Set 4")
        XCTAssertEqual(mergedLittler.artworkURL?.absoluteString, "https://r2.thesportsdb.com/images/media/event/thumb/wc_day1.jpg")
        XCTAssertTrue(merged.contains { $0.homeTeam == "Michael van Gerwen" && $0.state == .live })
        XCTAssertTrue(merged.contains { $0.id == otherUpcoming.id && $0.state == .upcoming })
    }
}
