import XCTest
@testable import NuvioTV

final class IPTVAddonClientTests: XCTestCase {
    private final class MockURLProtocol: URLProtocol {
        nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
        nonisolated(unsafe) static var requestedURLs: [String] = []
        private static let lock = NSLock()

        static func reset() {
            lock.lock()
            handler = nil
            requestedURLs = []
            lock.unlock()
        }

        static func recordedURLs() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return requestedURLs
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.lock.lock()
            if let url = request.url?.absoluteString {
                Self.requestedURLs.append(url)
            }
            let currentHandler = Self.handler
            Self.lock.unlock()

            guard let currentHandler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            do {
                let (response, data) = try currentHandler(request)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func httpResponse(url: URL, statusCode: Int = 200) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
    }

    func testManifestParsingAndCatalogFiltering() throws {
        let json = """
        {
          "id": "org.pengu.play",
          "name": "Pengu Play",
          "logo": "https://pengu.example/logo.png",
          "behaviorHints": { "epgProvider": true },
          "catalogs": [
            {
              "id": "pengu_tv",
              "type": "tv",
              "name": "⚡Live Channels (tv)",
              "extra": [
                { "name": "genre", "isRequired": true, "options": ["USA", "UK", "USA"] },
                { "name": "date", "isRequired": false },
                { "name": "limit", "isRequired": false }
              ]
            },
            {
              "id": "pengu_search",
              "type": "tv",
              "name": "Search Channels",
              "extra": [{ "name": "search", "isRequired": true }]
            },
            {
              "id": "pengu_replays",
              "type": "tv",
              "name": "Sports Replays"
            },
            {
              "id": "pengu_movies",
              "type": "movie",
              "name": "Movies"
            },
            {
              "id": "legacy_live",
              "type": "channel",
              "name": "Legacy News (channel)",
              "extraSupported": ["genre"],
              "genres": ["World", "Business"]
            }
          ]
        }
        """
        let manifest = try IPTVAddonProtocol.parseManifest(Data(json.utf8))
        XCTAssertTrue(manifest.isEPGProvider)
        XCTAssertEqual(manifest.name, "Pengu Play")

        let manifestURL = try XCTUnwrap(URL(string: "https://pengu.example/cfg/manifest.json?key=1"))
        let choices = IPTVAddonProtocol.choices(from: manifest, manifestURL: manifestURL)
        XCTAssertEqual(choices.count, 2)

        XCTAssertEqual(choices[0].catalogID, "pengu_tv")
        XCTAssertEqual(choices[0].listName, "Live Channels")
        XCTAssertEqual(choices[0].addonName, "Pengu Play")
        XCTAssertTrue(choices[0].hasGuide)

        XCTAssertEqual(choices[1].catalogID, "legacy_live")
        XCTAssertEqual(choices[1].listName, "Legacy News")
        XCTAssertFalse(choices[1].hasGuide)

        let penguCatalog = try XCTUnwrap(manifest.catalogs.first(where: { $0.id == "pengu_tv" }))
        XCTAssertEqual(penguCatalog.genreOptions, ["USA", "UK"])

        let legacyCatalog = try XCTUnwrap(manifest.catalogs.first(where: { $0.id == "legacy_live" }))
        XCTAssertEqual(legacyCatalog.genreOptions, ["World", "Business"])
    }

    func testURLConstructionPreservesConfigPathAndQuery() throws {
        let manifest = try XCTUnwrap(URL(string: "https://addon.example/user-cfg/manifest.json?token=abc"))
        let catalog = try XCTUnwrap(IPTVAddonProtocol.catalogURL(
            manifestURL: manifest,
            type: "tv",
            catalogID: "live:main",
            extra: [("genre", "US Sports"), ("skip", "200")]
        ))
        XCTAssertEqual(
            catalog.absoluteString,
            "https://addon.example/user-cfg/catalog/tv/live%3Amain/genre=US%20Sports&skip=200.json?token=abc"
        )

        let stream = try XCTUnwrap(IPTVAddonProtocol.streamURL(
            manifestURL: manifest,
            type: "tv",
            metaID: "ch:espn/hd"
        ))
        XCTAssertEqual(
            stream.absoluteString,
            "https://addon.example/user-cfg/stream/tv/ch%3Aespn%2Fhd.json?token=abc"
        )
    }

    func testStreamParsingFiltersDonationsNotPlayableAndExtractsProxyHeaders() throws {
        let json = """
        {
          "streams": [
            {
              "name": "Support Us on Patreon",
              "url": "https://cdn.example/donate.m3u8"
            },
            {
              "name": "Not Playable Notice",
              "url": "https://cdn.example/notice.m3u8",
              "behaviorHints": { "notPlayable": true }
            },
            {
              "name": "Primary HD",
              "url": "https://cdn.example/live/ch1.m3u8",
              "behaviorHints": {
                "proxyHeaders": {
                  "request": {
                    "Referer": "https://origin.example/",
                    "User-Agent": "CustomAgent/1.0"
                  }
                }
              }
            },
            {
              "name": "Duplicate HD",
              "url": "https://cdn.example/live/ch1.m3u8"
            },
            {
              "name": "Backup Stream",
              "url": "https://backup.example/live/ch1.ts"
            }
          ]
        }
        """
        let links = try IPTVAddonProtocol.parseStreams(Data(json.utf8))
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(links[0].url.absoluteString, "https://cdn.example/live/ch1.m3u8")
        XCTAssertEqual(links[0].headers, ["Referer": "https://origin.example/", "User-Agent": "CustomAgent/1.0"])
        XCTAssertEqual(links[1].url.absoluteString, "https://backup.example/live/ch1.ts")
        XCTAssertEqual(links[1].headers, [:])
    }

    func testDiscoveryFindsCompatibleCatalogsAndSkipsFailures() async throws {
        let penguURL = try XCTUnwrap(URL(string: "https://pengu.example/manifest.json"))
        let movieURL = try XCTUnwrap(URL(string: "https://movies.example/manifest.json"))
        let brokenURL = try XCTUnwrap(URL(string: "https://broken.example/manifest.json"))

        MockURLProtocol.handler = { request in
            let url = request.url!
            switch url.host {
            case "pengu.example":
                let body = """
                {
                  "id": "pengu",
                  "name": "Pengu Play",
                  "behaviorHints": { "epgProvider": true },
                  "catalogs": [
                    { "id": "channels", "type": "tv", "name": "Channels - TV", "extra": [{ "name": "date" }] }
                  ]
                }
                """
                return (self.httpResponse(url: url), Data(body.utf8))
            case "movies.example":
                let body = """
                { "id": "movies", "name": "MovieDB", "catalogs": [{ "id": "top", "type": "movie", "name": "Top" }] }
                """
                return (self.httpResponse(url: url), Data(body.utf8))
            default:
                return (self.httpResponse(url: url, statusCode: 500), Data())
            }
        }

        let choices = await IPTVAddonDiscovery.discoverChannelLists(
            manifestURLs: [brokenURL, penguURL, movieURL],
            session: makeMockSession()
        )
        XCTAssertEqual(choices.count, 1)
        XCTAssertEqual(choices[0].addonName, "Pengu Play")
        XCTAssertEqual(choices[0].catalogID, "channels")
        XCTAssertTrue(choices[0].hasGuide)

        let source = IPTVSource(
            id: UUID(),
            name: choices[0].suggestedSourceName,
            playlistURL: "HTTPS://PENGU.EXAMPLE/manifest.json",
            kind: .addon,
            addonCatalogID: "channels",
            addonCatalogType: "TV",
            addonName: "Pengu Play"
        )
        XCTAssertTrue(choices[0].matches(source))
    }

    func testLoadLineupDateFallbackAndCachedStreamResolution() async throws {
        let manifestURL = try XCTUnwrap(URL(string: "https://pengu.example/manifest.json"))
        MockURLProtocol.handler = { request in
            let url = request.url!
            let path = url.path
            if path == "/manifest.json" {
                let body = """
                {
                  "id": "pengu",
                  "name": "Pengu Play",
                  "behaviorHints": { "epgProvider": true },
                  "catalogs": [
                    {
                      "id": "pengu_tv",
                      "type": "tv",
                      "name": "Channels - TV",
                      "extra": [{ "name": "date" }, { "name": "limit" }]
                    }
                  ]
                }
                """
                return (self.httpResponse(url: url), Data(body.utf8))
            }
            if path.contains("/catalog/tv/pengu_tv") {
                if path.contains("date=") && path.contains("skip=0") {
                    let body = """
                    {
                      "metasDetailed": [
                        {
                          "id": "pp:bbc1",
                          "type": "tv",
                          "name": "BBC One",
                          "logo": "https://img.example/bbc1.png",
                          "genres": ["UK"]
                        },
                        {
                          "id": "pp:cnn",
                          "type": "tv",
                          "name": "CNN",
                          "poster": "https://img.example/cnn.png",
                          "genres": ["News"]
                        }
                      ]
                    }
                    """
                    return (self.httpResponse(url: url), Data(body.utf8))
                }
                return (self.httpResponse(url: url), Data(#"{"metas":[]}"#.utf8))
            }
            if path == "/stream/tv/pp%3Abbc1.json" || path == "/stream/tv/pp:bbc1.json" {
                let body = """
                {
                  "streams": [
                    {
                      "name": "Stream 1",
                      "url": "https://stream.example/bbc1-a.m3u8",
                      "behaviorHints": { "proxyHeaders": { "request": { "Referer": "https://pengu.example" } } }
                    },
                    {
                      "name": "Stream 2",
                      "url": "https://stream.example/bbc1-b.m3u8"
                    }
                  ]
                }
                """
                return (self.httpResponse(url: url), Data(body.utf8))
            }
            return (self.httpResponse(url: url, statusCode: 404), Data())
        }

        let client = try IPTVAddonClient(
            manifestURL: manifestURL,
            catalogID: "pengu_tv",
            catalogType: "tv",
            sourceID: "source-1",
            sourceName: "Pengu Play",
            session: makeMockSession(),
            pacer: nil,
            retryDelaySeconds: 0
        )
        let lineup = try await client.loadLineup()
        XCTAssertTrue(lineup.hasGuide)
        XCTAssertEqual(lineup.channels.count, 2)
        XCTAssertEqual(lineup.channels[0].name, "BBC One")
        XCTAssertEqual(lineup.channels[0].group, "UK")
        XCTAssertEqual(lineup.channels[0].guideID, "pp:bbc1")
        XCTAssertEqual(lineup.channels[1].logoURL?.absoluteString, "https://img.example/cnn.png")

        let first = try await client.resolve(lineup.channels[0], attempt: 0)
        XCTAssertEqual(first.url.absoluteString, "https://stream.example/bbc1-a.m3u8")
        XCTAssertEqual(first.headers, ["Referer": "https://pengu.example"])

        // Second attempt should come from cache without an extra network call.
        let second = try await client.resolve(lineup.channels[0], attempt: 1)
        XCTAssertEqual(second.url.absoluteString, "https://stream.example/bbc1-b.m3u8")
        let streamRequests = MockURLProtocol.recordedURLs().filter { $0.contains("/stream/") }
        XCTAssertEqual(streamRequests.count, 1)
    }

    func testNativeAddonEPGLoadsAndFiltersByWindowAndChannelIDs() async throws {
        let now = Date()
        let start1 = now.addingTimeInterval(-1800)
        let end1 = now.addingTimeInterval(1800)
        let start2 = now.addingTimeInterval(1800)
        let end2 = now.addingTimeInterval(5400)
        let iso = ISO8601DateFormatter()
        let manifestURL = try XCTUnwrap(URL(string: "https://epg.example/manifest.json"))

        MockURLProtocol.handler = { request in
            let url = request.url!
            if url.path == "/manifest.json" {
                let body = """
                {
                  "id": "pengu",
                  "name": "Pengu Play",
                  "behaviorHints": { "epgProvider": true },
                  "catalogs": [{ "id": "tv_list", "type": "tv", "name": "Live", "extra": [{ "name": "date" }] }]
                }
                """
                return (self.httpResponse(url: url), Data(body.utf8))
            }
            if url.path.contains("date=") && !url.path.contains("skip=") {
                let body = """
                {
                  "metasDetailed": [
                    {
                      "id": "ch1",
                      "type": "tv",
                      "name": "News 1",
                      "videos": [
                        { "title": "Live News", "startTime": "\(iso.string(from: start1))", "endTime": "\(iso.string(from: end1))" },
                        { "title": "Sports Desk", "startTime": \(Int(start2.timeIntervalSince1970)), "endTime": \(Int(end2.timeIntervalSince1970)) }
                      ]
                    },
                    {
                      "id": "ch_other",
                      "type": "tv",
                      "name": "Ignored Channel",
                      "videos": [
                        { "title": "Should Filter Out", "startTime": "\(iso.string(from: start1))", "endTime": "\(iso.string(from: end1))" }
                      ]
                    }
                  ]
                }
                """
                return (self.httpResponse(url: url), Data(body.utf8))
            }
            return (self.httpResponse(url: url), Data(#"{"metasDetailed":[]}"#.utf8))
        }

        let client = try IPTVAddonClient(
            manifestURL: manifestURL,
            catalogID: "tv_list",
            catalogType: "tv",
            sourceID: "src-epg",
            sourceName: "Pengu Play",
            session: makeMockSession(),
            pacer: nil,
            retryDelaySeconds: 0
        )
        let lineup = try await client.loadLineup()
        XCTAssertTrue(lineup.hasGuide)

        let window = now.addingTimeInterval(-3600)..<now.addingTimeInterval(7200)
        let batch = try await client.loadGuide(channelIDs: ["ch1"], window: window) { _ in }
        XCTAssertEqual(batch.failedFeedCount, 0)
        XCTAssertEqual(batch.programmes.map(\.channelID), ["ch1", "ch1"])
        XCTAssertEqual(batch.programmes.map(\.title), ["Live News", "Sports Desk"])
    }

    func testHostPacerAllowsLocalImmediatelyAndPacesRemote() async {
        let pacer = IPTVAddonHostPacer(maxBackgroundPerMinute: 2, windowSeconds: 60)
        let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

        for _ in 0..<5 {
            let localDelay = await pacer.reserveBackgroundSlotOrDelay(host: "192.168.1.42", now: baseTime)
            XCTAssertEqual(localDelay, 0)
        }
        let d1 = await pacer.reserveBackgroundSlotOrDelay(host: "pengu.example", now: baseTime)
        let d2 = await pacer.reserveBackgroundSlotOrDelay(host: "pengu.example", now: baseTime.addingTimeInterval(1))
        let d3 = await pacer.reserveBackgroundSlotOrDelay(host: "pengu.example", now: baseTime.addingTimeInterval(2))
        XCTAssertEqual(d1, 0)
        XCTAssertEqual(d2, 0)
        XCTAssertGreaterThan(d3, 50)

        await pacer.recordRateLimit(host: "other.example", retryAfterSeconds: 15, now: baseTime)
        let rateLimitedDelay = await pacer.reserveBackgroundSlotOrDelay(host: "other.example", now: baseTime.addingTimeInterval(5))
        XCTAssertEqual(rateLimitedDelay, 10, accuracy: 0.1)
    }

    func testPreparedLineupIncludesAddonChannelsAndGuideIDs() {
        let sourceID = UUID()
        let ch = IPTVAddonChannel(
            id: "addon-ch-1",
            metaID: "pp:1",
            metaType: "tv",
            name: "ESPN",
            logoURL: URL(string: "https://img.example/espn.png"),
            group: "Sports",
            guideID: "pp:1"
        )
        let lineup = IPTVPreparedLineup.build(
            channels: [],
            stalkerChannels: [],
            addonChannels: [ch],
            sourceID: sourceID,
            liveBadge: "Live",
            miscCategory: "Other"
        )
        XCTAssertTrue(lineup.hasGuideIDs)
        XCTAssertEqual(lineup.baseChannels.count, 1)
        XCTAssertEqual(lineup.baseChannels[0].streamURL?.scheme, IPTVAddonProtocol.channelURLScheme)
        XCTAssertEqual(lineup.baseCategoryGroups, ["Sports"])
        XCTAssertNotNil(lineup.favoriteKeys["addon-ch-1"])
    }

    func testPreparedLineupMergesMultipleSourcesWithoutIDOrGuideCollisions() {
        let sourceA = IPTVSource(
            id: UUID(),
            name: "Pengu Play",
            playlistURL: "https://pengu.example/manifest.json",
            kind: .addon,
            addonCatalogID: "tv",
            addonCatalogType: "tv"
        )
        let sourceB = IPTVSource(
            id: UUID(),
            name: "M3U Sports",
            playlistURL: "https://m3u.example/live.m3u",
            kind: .m3u
        )
        let stalkerA = IPTVSource(
            id: UUID(),
            name: "Portal A",
            playlistURL: "https://a.example/server/load.php",
            kind: .stalker,
            mac: "00:1A:79:00:00:01"
        )
        let stalkerB = IPTVSource(
            id: UUID(),
            name: "Portal B",
            playlistURL: "https://b.example/server/load.php",
            kind: .stalker,
            mac: "00:1A:79:00:00:02"
        )

        let addonChannel = IPTVAddonChannel(
            id: IPTVAddonProtocol.channelIdentity(sourceID: sourceA.id.uuidString, metaType: "tv", metaID: "espn"),
            metaID: "espn",
            metaType: "tv",
            name: "ESPN (Pengu)",
            logoURL: nil,
            group: "Sports",
            guideID: "shared-epg-id"
        )
        let m3uChannel = IPTVChannel(
            id: "m3u-ch-1",
            sourceID: sourceB.id.uuidString,
            name: "ESPN (M3U)",
            streamURL: URL(string: "https://m3u.example/espn.m3u8")!,
            guideID: "shared-epg-id",
            logoURL: nil,
            group: "Sports"
        )
        let stalkerChannelA = IPTVStalkerChannel(id: "10", name: "News A", command: "ffmpeg http://a/10", logo: nil, categoryID: "1", categoryName: "News")
        let stalkerChannelB = IPTVStalkerChannel(id: "10", name: "News B", command: "ffmpeg http://b/10", logo: nil, categoryID: "1", categoryName: "News")

        let lineup = IPTVPreparedLineup.build(
            sources: [
                IPTVPreparedSourceInput(source: sourceA, channels: [], stalkerChannels: [], addonChannels: [addonChannel]),
                IPTVPreparedSourceInput(source: sourceB, channels: [m3uChannel], stalkerChannels: [], addonChannels: []),
                IPTVPreparedSourceInput(source: stalkerA, channels: [], stalkerChannels: [stalkerChannelA], addonChannels: []),
                IPTVPreparedSourceInput(source: stalkerB, channels: [], stalkerChannels: [stalkerChannelB], addonChannels: [])
            ],
            liveBadge: "Live",
            miscCategory: "Other"
        )

        XCTAssertEqual(lineup.baseChannels.count, 4)
        XCTAssertEqual(Set(lineup.baseChannels.map(\.id)).count, 4)
        XCTAssertEqual(lineup.baseCategoryGroups, ["News", "Sports"])
        XCTAssertTrue(lineup.hasGuideIDs)

        let penguBase = lineup.baseChannels[0]
        let m3uBase = lineup.baseChannels[1]
        XCTAssertEqual(penguBase.sourceID, sourceA.id)
        XCTAssertEqual(penguBase.sourceName, "Pengu Play")
        XCTAssertEqual(m3uBase.sourceID, sourceB.id)
        XCTAssertNotEqual(penguBase.guideID, m3uBase.guideID)
        XCTAssertEqual(penguBase.guideID, IPTVPreparedLineup.scopedGuideID(sourceID: sourceA.id, rawGuideID: "shared-epg-id"))
        XCTAssertEqual(m3uBase.guideID, IPTVPreparedLineup.scopedGuideID(sourceID: sourceB.id, rawGuideID: "shared-epg-id"))

        // Both Stalker portals share raw ID "10", yet have unique base IDs and source-scoped favorite keys.
        let stalkerBaseA = lineup.baseChannels[2]
        let stalkerBaseB = lineup.baseChannels[3]
        XCTAssertNotEqual(stalkerBaseA.id, stalkerBaseB.id)
        XCTAssertEqual(stalkerBaseA.rawChannelID, "10")
        XCTAssertEqual(stalkerBaseB.rawChannelID, "10")
        XCTAssertEqual(lineup.favoriteKeys[stalkerBaseA.id], IPTVFavoritesStore.key(sourceID: stalkerA.id, channelID: "10"))
        XCTAssertEqual(lineup.favoriteKeys[stalkerBaseB.id], IPTVFavoritesStore.key(sourceID: stalkerB.id, channelID: "10"))
    }

    @MainActor
    func testLoadedCacheRetainsValidEnabledSourcesAndDropsDisabledGuides() throws {
        let now = Date()
        let sourceA = IPTVSource(id: UUID(), name: "A", playlistURL: "https://a.example/list.m3u", kind: .m3u)
        let sourceB = IPTVSource(id: UUID(), name: "B", playlistURL: "https://b.example/list.m3u", kind: .m3u)
        let payloadA = IPTVLoadedSourcePayload(
            source: sourceA,
            loadedAt: now,
            channels: [],
            stalkerChannels: [],
            stalkerClient: nil,
            addonChannels: [],
            addonClient: nil,
            addonHasGuide: false,
            guideURLs: [],
            guideNeedsSameOrigin: false
        )
        let payloadB = IPTVLoadedSourcePayload(
            source: sourceB,
            loadedAt: now,
            channels: [],
            stalkerChannels: [],
            stalkerClient: nil,
            addonChannels: [],
            addonClient: nil,
            addonHasGuide: false,
            guideURLs: [],
            guideNeedsSameOrigin: false
        )
        let keyA = IPTVPreparedLineup.scopedGuideID(sourceID: sourceA.id, rawGuideID: "ch1")
        let keyB = IPTVPreparedLineup.scopedGuideID(sourceID: sourceB.id, rawGuideID: "ch1")
        let progA = IPTVProgramme(channelID: keyA, title: "Show A", start: now, end: now.addingTimeInterval(1800))
        let progB = IPTVProgramme(channelID: keyB, title: "Show B", start: now, end: now.addingTimeInterval(1800))

        let cache = IPTVLiveView.LoadedCache()
        cache.store(.init(
            profileID: "p1",
            payloadsBySourceID: [sourceA.id: payloadA, sourceB.id: payloadB],
            guideByChannel: [keyA: [progA], keyB: [progB]],
            guideNextRefresh: now.addingTimeInterval(3600),
            guideFailures: 0,
            guideUnavailable: false
        ))

        let filtered = try XCTUnwrap(cache.validEntry(profileID: "p1", enabledSources: [sourceA], now: now))
        XCTAssertEqual(Set(filtered.payloadsBySourceID.keys), [sourceA.id])
        XCTAssertEqual(Set(filtered.guideByChannel.keys), [keyA])
        XCTAssertNotNil(filtered.guideNextRefresh)

        // Looking up an uncached source must NOT clear other cached sources.
        let sourceC = IPTVSource(id: UUID(), name: "C", playlistURL: "https://c.example/list.m3u", kind: .m3u)
        XCTAssertNil(cache.cachedPayload(profileID: "p1", source: sourceC, now: now))
        XCTAssertNil(cache.validEntry(profileID: "p1", enabledSources: [sourceC], now: now))
        XCTAssertNotNil(cache.cachedPayload(profileID: "p1", source: sourceA, now: now))
    }

    func testDiskCachePersistsLineupsGuidesInvalidatesOnConfigEditAndRespectsTTL() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("IPTVLineupDiskCacheTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let diskCache = IPTVLineupDiskCache(baseDirectory: tempDir)
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        var source = IPTVSource(
            id: UUID(),
            name: "Pengu Play",
            playlistURL: "https://pengu.example/manifest.json",
            kind: .addon,
            addonCatalogID: "tv",
            addonCatalogType: "tv"
        )
        let channel = IPTVAddonChannel(
            id: "ch-1",
            metaID: "pp:1",
            metaType: "tv",
            name: "BBC One",
            logoURL: URL(string: "https://img.example/bbc1.png"),
            group: "UK",
            guideID: "pp:1"
        )
        let scopedID = IPTVPreparedLineup.scopedGuideID(sourceID: source.id, rawGuideID: "pp:1")
        let programme = IPTVProgramme(
            channelID: scopedID,
            title: "Evening News",
            start: now.addingTimeInterval(-600),
            end: now.addingTimeInterval(3000)
        )

        diskCache.saveLineup(
            profileID: "profile-a",
            source: source,
            channels: [],
            stalkerChannels: [],
            addonChannels: [channel],
            addonHasGuide: true,
            addonSupportsLimit: true,
            guideURLs: [],
            guideNeedsSameOrigin: false,
            savedAt: now
        )
        diskCache.saveGuide(
            profileID: "profile-a",
            source: source,
            programmes: [programme],
            savedAt: now
        )

        // Fresh hit within 6 hours.
        let fresh = try XCTUnwrap(diskCache.loadLineup(profileID: "profile-a", source: source, now: now.addingTimeInterval(3600)))
        XCTAssertTrue(fresh.isFresh)
        XCTAssertEqual(fresh.snapshot.addonChannels, [channel])
        XCTAssertTrue(fresh.snapshot.addonHasGuide)
        XCTAssertTrue(fresh.snapshot.addonSupportsLimit)
        XCTAssertEqual(diskCache.loadGuide(profileID: "profile-a", source: source, now: now.addingTimeInterval(600)), [programme])

        // Profile isolation.
        XCTAssertNil(diskCache.loadLineup(profileID: "profile-b", source: source, now: now.addingTimeInterval(60)))

        // Stale-while-revalidate hit after 6h (including multi-day gaps) still loads immediately with isFresh = false.
        let stale = try XCTUnwrap(diskCache.loadLineup(profileID: "profile-a", source: source, now: now.addingTimeInterval(8 * 3600)))
        XCTAssertFalse(stale.isFresh)

        let multiDayStale = try XCTUnwrap(diskCache.loadLineup(profileID: "profile-a", source: source, now: now.addingTimeInterval(7 * 24 * 3600)))
        XCTAssertFalse(multiDayStale.isFresh)
        XCTAssertEqual(multiDayStale.snapshot.addonChannels, [channel])

        // Editing source endpoint invalidates fingerprint automatically.
        source.playlistURL = "https://pengu.example/v2/manifest.json"
        XCTAssertNil(diskCache.loadLineup(profileID: "profile-a", source: source, now: now.addingTimeInterval(60)))
        XCTAssertNil(diskCache.loadGuide(profileID: "profile-a", source: source, now: now.addingTimeInterval(60)))

        // Profile removal clears disk files.
        source.playlistURL = "https://pengu.example/manifest.json"
        diskCache.removeProfile("profile-a")
        XCTAssertNil(diskCache.loadLineup(profileID: "profile-a", source: source, now: now.addingTimeInterval(60)))
    }
}
