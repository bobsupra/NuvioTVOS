import XCTest
@testable import NuvioTV

final class IPTVStalkerProtocolTests: XCTestCase {
    func testNormalizesMACAndRejectsInvalidCharacters() {
        XCTAssertEqual(IPTVStalkerProtocol.normalizedMAC("00-1a-79-01-02-03"), "00:1A:79:01:02:03")
        XCTAssertNil(IPTVStalkerProtocol.normalizedMAC("00:1A:79:01:02:ZZ"))
        XCTAssertNil(IPTVStalkerProtocol.normalizedMAC("00:1A"))
    }

    func testPortalQueryEncodesCommand() throws {
        let portal = URL(string: "https://example.test/stalker_portal/server/load.php")!
        let url = try XCTUnwrap(IPTVStalkerProtocol.requestURL(portal: portal, type: "itv", action: "create_link", extra: [URLQueryItem(name: "cmd", value: "ffmpeg http://example.test/a?x=1&y=2")]))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "cmd" })?.value, "ffmpeg http://example.test/a?x=1&y=2")
        XCTAssertNil(IPTVStalkerProtocol.requestURL(portal: URL(string: "https://example.test/load.php?existing=1")!, type: "itv", action: "handshake"))
    }

    func testRecognizedClientPathsResolveToLoadEndpointAndOtherPathsStayExplicit() throws {
        let cases = [
            ("https://example.test/stalker_portal/c", "/stalker_portal/server/load.php"),
            ("https://example.test/stalker_portal/c/", "/stalker_portal/server/load.php"),
            ("https://example.test/stalker_portal/c/index.html", "/stalker_portal/server/load.php"),
            ("https://example.test/stalker_portal/server/load.php", "/stalker_portal/server/load.php"),
            ("https://example.test/custom/portal.php", "/custom/portal.php")
        ]

        for (portal, expectedPath) in cases {
            let url = try XCTUnwrap(IPTVStalkerProtocol.requestURL(
                portal: try XCTUnwrap(URL(string: portal)), type: "stb", action: "handshake"))
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.path, expectedPath, portal)
        }

        let clientPortal = try XCTUnwrap(URL(string: "https://example.test/deploy/c/index.html"))
        XCTAssertEqual(IPTVStalkerProtocol.portalEndpoints(for: clientPortal).map(\.path), [
            "/deploy/server/load.php", "/deploy/c/portal.php", "/deploy/portal.php"
        ])
        let explicit = try XCTUnwrap(URL(string: "https://example.test/deploy/custom.php"))
        XCTAssertEqual(IPTVStalkerProtocol.portalEndpoints(for: explicit), [explicit])
        XCTAssertTrue(IPTVStalkerProtocol.shouldTryHandshakeFallback(after: IPTVStalkerError.httpStatus(404)))
        XCTAssertTrue(IPTVStalkerProtocol.shouldTryHandshakeFallback(after: IPTVStalkerError.invalidResponse))
        XCTAssertFalse(IPTVStalkerProtocol.shouldTryHandshakeFallback(after: IPTVStalkerError.httpStatus(401)))
        XCTAssertFalse(IPTVStalkerProtocol.shouldTryHandshakeFallback(after: IPTVStalkerError.httpStatus(403)))
    }

    func testParsesHandshakeAndValidatesResolvedPlaybackURL() throws {
        XCTAssertEqual(try IPTVStalkerProtocol.handshakeToken(from: Data(#"{"js":{"token":"fixture"}}"#.utf8)), "fixture")
        XCTAssertEqual(try IPTVStalkerProtocol.handshakeToken(from: Data(#"{"js":{"Token":"legacy"}}"#.utf8)), "legacy")
        XCTAssertThrowsError(try IPTVStalkerProtocol.handshakeToken(from: Data(#"{"js":{"token":""}}"#.utf8)))
        XCTAssertEqual(try IPTVStalkerProtocol.playbackURL(from: Data(#"{"js":{"cmd":"ffmpeg https://example.test/live"}}"#.utf8)).host, "example.test")
        XCTAssertThrowsError(try IPTVStalkerProtocol.playbackURL(from: Data(#"{"js":{"cmd":"file:///tmp/test"}}"#.utf8)))
    }

    func testParsesChannelsAndSkipsMalformedRows() throws {
        let body = #"{"js":{"data":[{"id":42,"name":"News","cmd":"ffmpeg channel"},{"id":"2","name":"Bad"},{"id":"42","name":"Duplicate","cmd":"other"}]}}"#
        let channels = try IPTVStalkerProtocol.channels(from: Data(body.utf8))
        XCTAssertEqual(channels.count, 1)
        XCTAssertEqual(channels.first?.id, "42")
        XCTAssertEqual(channels.first?.name, "News")
        XCTAssertThrowsError(try IPTVStalkerProtocol.channels(from: Data(#"{"js":{}}"#.utf8)))
    }

    func testRedirectOriginRequiresSameHostSchemeAndPort() throws {
        let original = try XCTUnwrap(URL(string: "https://example.test/portal"))
        XCTAssertTrue(IPTVStalkerRedirectGuard.sameOrigin(original, URL(string: "https://example.test:443/other")!))
        XCTAssertFalse(IPTVStalkerRedirectGuard.sameOrigin(original, URL(string: "https://other.test/portal")!))
        XCTAssertFalse(IPTVStalkerRedirectGuard.sameOrigin(original, URL(string: "http://example.test/portal")!))
        XCTAssertFalse(IPTVStalkerRedirectGuard.sameOrigin(original, URL(string: "https://example.test:8443/portal")!))
    }

    func testPlaybackCredentialsAreNotPassedToThePlayer() {
        let headers = IPTVStalkerClient.playbackHeaders()
        XCTAssertNil(headers["Authorization"])
        XCTAssertNil(headers["Cookie"])
    }

    func testEmptyPageIsDistinguishableFromMalformedRows() throws {
        let empty = try IPTVStalkerProtocol.page(from: Data(#"{"js":{"data":[]}}"#.utf8))
        XCTAssertEqual(empty.rawCount, 0)
        let malformed = try IPTVStalkerProtocol.page(from: Data(#"{"js":{"data":[{"id":"1"}]}}"#.utf8))
        XCTAssertEqual(malformed.rawCount, 1)
        XCTAssertTrue(malformed.channels.isEmpty)
    }

    func testPageReadsOptionalPaginationMetadata() throws {
        let row = #"{"id":"1","name":"News","cmd":"ffmpeg channel"}"#
        let tenRowsText = Array(repeating: row, count: 10).joined(separator: ",")
        let underfilledBody = "{\"js\":{\"data\":[\(tenRowsText)],\"total_items\":\"100\",\"max_page_items\":100}}"
        let underfilled = try IPTVStalkerProtocol.page(from: Data(underfilledBody.utf8))
        XCTAssertEqual(underfilled.totalItems, 100)
        XCTAssertNil(underfilled.lastPage)

        var pagination = IPTVStalkerPagination()
        XCTAssertFalse(pagination.didLoad(underfilled, number: 1))
        for pageNumber in 2...9 { XCTAssertFalse(pagination.didLoad(underfilled, number: pageNumber)) }
        XCTAssertTrue(pagination.didLoad(underfilled, number: 10))

        let explicit = try IPTVStalkerProtocol.page(from: Data("{\"js\":{\"data\":[\(row)],\"total_pages\":4}}".utf8))
        XCTAssertEqual(explicit.lastPage, 4)
        var explicitPagination = IPTVStalkerPagination()
        XCTAssertFalse(explicitPagination.didLoad(explicit, number: 3))
        XCTAssertTrue(explicitPagination.didLoad(explicit, number: 4))

        let legacy = try IPTVStalkerProtocol.page(from: Data("{\"js\":{\"data\":[\(row)]}}".utf8))
        XCTAssertNil(legacy.lastPage)
    }

    func testReadsBothCommonCategoryEnvelopes() throws {
        let array = Data(#"{"js":[{"id":"7","title":"News"}]}"#.utf8)
        let wrapped = Data(#"{"js":{"data":[{"id":7,"name":"News"}]}}"#.utf8)
        XCTAssertEqual(try IPTVStalkerProtocol.categoryNames(from: array)["7"], "News")
        XCTAssertEqual(try IPTVStalkerProtocol.categoryNames(from: wrapped)["7"], "News")
        XCTAssertThrowsError(try IPTVStalkerProtocol.categoryNames(from: Data(#"{"js":{}}"#.utf8)))
    }

    func testParsesStalkerVODMoviesSeriesAndSeasons() throws {
        let sourceID = UUID()
        let basePortal = URL(string: "https://portal.example.test/server/load.php")!
        let mixedPayload = Data(#"""
        {
          "js": {
            "total_items": 2,
            "total_pages": 1,
            "data": [
              {
                "id": "101",
                "name": "FR | Interstellar (2014)",
                "cmd": "/media/file_101.mpg",
                "screenshot_uri": "/posters/101.jpg",
                "category_id": "5",
                "year": "2014",
                "rating_imdb": "8.7",
                "tmdb_id": "157336",
                "is_series": 0
              },
              {
                "id": "202",
                "name": "Dark (2017)",
                "cmd": "/media/series_202",
                "category_id": "9",
                "is_series": 1
              }
            ]
          }
        }
        """#.utf8)

        let movies = try IPTVStalkerProtocol.vodPage(
            from: mixedPayload,
            sourceID: sourceID,
            sourceName: "Stalker One",
            kind: .movie,
            categoryNames: ["5": "Sci-Fi"],
            portalBaseURL: basePortal,
            onlySeriesFlagged: false
        )
        XCTAssertEqual(movies.items.count, 1)
        XCTAssertEqual(movies.items.first?.normalizedTitle, "interstellar")
        XCTAssertEqual(movies.items.first?.year, 2014)
        XCTAssertEqual(movies.items.first?.tmdbID, 157336)
        XCTAssertEqual(movies.items.first?.category, "Sci-Fi")
        XCTAssertEqual(movies.items.first?.posterURL?.absoluteString, "https://portal.example.test/posters/101.jpg")

        let seriesFallback = try IPTVStalkerProtocol.vodPage(
            from: mixedPayload,
            sourceID: sourceID,
            sourceName: "Stalker One",
            kind: .series,
            categoryNames: ["9": "Mystery"],
            portalBaseURL: basePortal,
            onlySeriesFlagged: true
        )
        XCTAssertEqual(seriesFallback.items.count, 1)
        XCTAssertEqual(seriesFallback.items.first?.providerID, "202")
        XCTAssertEqual(seriesFallback.items.first?.category, "Mystery")

        let seasonsPayload = Data(#"""
        {
          "js": {
            "data": [
              { "id": "s1", "name": "Season 1", "season_number": 1, "cmd": "/media/s1.mpg", "series": [1, 2, 3] }
            ]
          }
        }
        """#.utf8)
        let seasons = try IPTVStalkerProtocol.stalkerSeasons(from: seasonsPayload)
        XCTAssertEqual(seasons.count, 1)
        XCTAssertEqual(seasons.first?.seasonNumber, 1)
        XCTAssertEqual(seasons.first?.inlineEpisodeNumbers, [1, 2, 3])

        let seriesItem = try XCTUnwrap(seriesFallback.items.first)
        let episodesPayload = Data(#"""
        {
          "js": {
            "data": [
              { "id": "e1", "name": "Secrets", "series_number": 1, "cmd": "/media/ep1.mpg", "time": "52m" }
            ]
          }
        }
        """#.utf8)
        let episodes = try IPTVStalkerProtocol.stalkerEpisodes(
            from: episodesPayload,
            series: seriesItem,
            seasonNumber: 1,
            portalBaseURL: basePortal
        )
        XCTAssertEqual(episodes.count, 1)
        XCTAssertEqual(episodes.first?.season, 1)
        XCTAssertEqual(episodes.first?.episode, 1)
        XCTAssertEqual(episodes.first?.stalkerCommand, "/media/ep1.mpg")
    }

    func testSanitizedJSONAndFlexibleChannelDecoding() throws {
        var bomAndWarning = Data([0xEF, 0xBB, 0xBF])
        bomAndWarning.append(Data("<br/><b>Warning</b>: undefined index<br/>{\"js\":{\"token\":987654}}".utf8))
        XCTAssertEqual(try IPTVStalkerProtocol.handshakeToken(from: bomAndWarning), "987654")

        // Object-keyed PHP map with logo:false and cmds[0].url fallback
        let objectDataPayload = Data(#"""
        {"js":{"total_items":"0","data":{"0":{"id":10,"name":"One","cmd":"","cmds":[{"url":"ffmpeg http://stream.test/1"}],"logo":false,"tv_genre_id":"3"},"1":{"id":"11","name":404,"cmd":"ffmpeg http://stream.test/2","logo":0,"category_id":8}}}}
        """#.utf8)
        let parsed = try IPTVStalkerProtocol.page(from: objectDataPayload)
        XCTAssertEqual(parsed.channels.count, 2)
        XCTAssertEqual(parsed.channels[0].command, "ffmpeg http://stream.test/1")
        XCTAssertNil(parsed.channels[0].logo)
        XCTAssertEqual(parsed.channels[0].categoryID, "3")
        XCTAssertEqual(parsed.channels[1].name, "404")
        XCTAssertNil(parsed.channels[1].logo)
        XCTAssertEqual(parsed.channels[1].categoryID, "8")

        // Direct js array of channels
        let directArrayPayload = Data(#"{"js":[{"id":"7","name":"Seven","cmd":"ffmpeg http://stream.test/7"}]}"#.utf8)
        let directPage = try IPTVStalkerProtocol.page(from: directArrayPayload)
        XCTAssertEqual(directPage.channels.map(\.id), ["7"])
    }

    func testRootURLFallbackAndBroadenedHandshakeRetry() throws {
        let rootPortal = try XCTUnwrap(URL(string: "http://vpn.mlgtext.xyz:80/"))
        XCTAssertEqual(IPTVStalkerProtocol.portalEndpoints(for: rootPortal).map(\.path), [
            "/server/load.php", "/c/portal.php", "/portal.php"
        ])
        XCTAssertTrue(IPTVStalkerProtocol.shouldTryHandshakeFallback(after: IPTVStalkerError.httpStatus(302)))
        XCTAssertTrue(IPTVStalkerProtocol.shouldTryHandshakeFallback(after: IPTVStalkerError.httpStatus(405)))
        XCTAssertTrue(IPTVStalkerProtocol.shouldTryHandshakeFallback(after: IPTVStalkerError.httpStatus(500)))
        XCTAssertTrue(IPTVStalkerProtocol.shouldTryHandshakeFallback(after: URLError(.timedOut)))
        XCTAssertFalse(IPTVStalkerProtocol.shouldTryHandshakeFallback(after: URLError(.cancelled)))
    }

    func testVODPageZeroTotalItemsMovieWithoutCmdAndOrderedCategories() throws {
        let sourceID = UUID()
        let categoriesPayload = Data(#"{"js":[{"id":"*","title":"All"},{"id":"12","title":"FR | Action"},{"id":"15","title":"EN | Comedy"}]}"#.utf8)
        let ordered = try IPTVStalkerProtocol.orderedCategories(from: categoriesPayload)
        XCTAssertEqual(ordered.map(\.id), ["12", "15"])
        XCTAssertEqual(ordered.map(\.title), ["FR | Action", "EN | Comedy"])

        let vodPayload = Data(#"""
        {
          "js": {
            "total_items": "0",
            "data": [
              { "id": "501", "name": "No Command Movie (2025)", "cat_genre_id_1": "12", "is_series": 0 }
            ]
          }
        }
        """#.utf8)
        let page = try IPTVStalkerProtocol.vodPage(
            from: vodPayload,
            sourceID: sourceID,
            sourceName: "Portal",
            kind: .movie,
            categoryNames: ["12": "FR | Action"]
        )
        XCTAssertNil(page.totalItems)
        let movie = try XCTUnwrap(page.items.first)
        XCTAssertEqual(movie.category, "FR | Action")
        XCTAssertNil(movie.stalkerCommand)
        let stream = try XCTUnwrap(IPTVVODLibraryIndex.makeMovieStream(for: movie))
        let streamURLString = try XCTUnwrap(stream.url)
        let deferredURL = try XCTUnwrap(URL(string: streamURLString))
        let parsed = try XCTUnwrap(IPTVVODLibraryIndex.parseStalkerDeferredURL(deferredURL))
        XCTAssertEqual(parsed.command, "movie_id:501")
    }

    func testRejectsEmptyStreamQueryAndResolvesXUIPlayTokenChannelsCleanly() async throws {
        // Empty stream= query parameter returned by XUI when create_link receives a full URL must be rejected.
        let brokenPayload = Data(#"{"js":{"id":null,"cmd":"ffmpeg http://portal.example.test:80/play/live.php?mac=00:1A:79:00:00:01&stream=&extension=ts&play_token=bad"}}"#.utf8)
        XCTAssertThrowsError(try IPTVStalkerProtocol.playbackURL(from: brokenPayload))

        let localhostPayload = Data(#"{"js":{"cmd":"ffrt http://localhost/ch/978705"}}"#.utf8)
        XCTAssertThrowsError(try IPTVStalkerProtocol.playbackURL(from: localhostPayload))

        let validDirectCmd = "ffmpeg http://portal.example.test:80/play/live.php?mac=00:1A:79:00:00:01&stream=978705&extension=ts&play_token=old"
        XCTAssertEqual(
            IPTVStalkerProtocol.directCommandURL(from: validDirectCmd)?.absoluteString,
            "http://portal.example.test:80/play/live.php?mac=00:1A:79:00:00:01&stream=978705&extension=ts&play_token=old"
        )
        XCTAssertNil(IPTVStalkerProtocol.directCommandURL(from: "ffrt http://localhost/ch/978705"))

        final class MockStalkerProtocol: URLProtocol, @unchecked Sendable {
            static let lock = NSLock()
            nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let fn = Self.lock.withLock { Self.handler }
                let (status, data) = fn?(request) ?? (404, Data())
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: nil
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        let lock = NSLock()
        var createLinkCommands: [String] = []
        MockStalkerProtocol.lock.withLock {
            MockStalkerProtocol.handler = { req in
                let components = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)
                let action = components?.queryItems?.first(where: { $0.name == "action" })?.value
                if action == "handshake" {
                    return (200, Data(#"{"js":{"token":"tok-1"}}"#.utf8))
                }
                if action == "get_profile" {
                    return (200, Data(#"{"js":{"id":1}}"#.utf8))
                }
                if action == "create_link" {
                    let cmd = components?.queryItems?.first(where: { $0.name == "cmd" })?.value ?? ""
                    lock.withLock { createLinkCommands.append(cmd) }
                    if cmd == "ffrt http://localhost/ch/978705" {
                        return (200, Data(#"{"js":{"id":"978705","cmd":"ffmpeg http://portal.example.test:80/play/live.php?mac=00:1A:79:00:00:01&stream=978705&extension=ts&play_token=fresh"}}"#.utf8))
                    }
                    return (200, brokenPayload)
                }
                return (404, Data())
            }
        }
        defer { MockStalkerProtocol.lock.withLock { MockStalkerProtocol.handler = nil } }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockStalkerProtocol.self]
        let session = URLSession(configuration: config)
        let client = try IPTVStalkerClient(
            portal: URL(string: "http://portal.example.test/c/")!,
            mac: "00:1A:79:00:00:01",
            session: session
        )
        let channel = IPTVStalkerChannel(
            id: "978705",
            name: "Test 4K",
            command: validDirectCmd,
            logo: nil,
            categoryID: "1"
        )
        let playback = try await client.resolve(channel)
        XCTAssertEqual(
            playback.url.absoluteString,
            "http://portal.example.test:80/play/live.php?mac=00:1A:79:00:00:01&stream=978705&extension=ts&play_token=fresh"
        )
        XCTAssertEqual(lock.withLock { createLinkCommands }, ["ffrt http://localhost/ch/978705"])
    }

    func testBaselineProfileSkipsPoisoningDeviceQueryAndIsolatesInlineSeries() async throws {
        XCTAssertTrue(IPTVStalkerProtocol.hasAcceptedProfile(from: Data(#"{"js":{"id":"7297","status":0}}"#.utf8)))
        XCTAssertTrue(IPTVStalkerProtocol.hasAcceptedProfile(from: Data(#"{"js":{"id":0}}"#.utf8)))
        XCTAssertFalse(IPTVStalkerProtocol.hasAcceptedProfile(from: Data(#"{"js":{"id":null,"status":1}}"#.utf8)))
        XCTAssertFalse(IPTVStalkerProtocol.hasAcceptedProfile(from: Data()))

        final class MockPortalProtocol: URLProtocol, @unchecked Sendable {
            static let lock = NSLock()
            nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let fn = Self.lock.withLock { Self.handler }
                let (status, data) = fn?(request) ?? (404, Data())
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: nil
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        let lock = NSLock()
        var sessionInvalidated = false
        var profileQueries: [[URLQueryItem]] = []
        MockPortalProtocol.lock.withLock {
            MockPortalProtocol.handler = { req in
                let components = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)
                let items = components?.queryItems ?? []
                let type = items.first(where: { $0.name == "type" })?.value
                let action = items.first(where: { $0.name == "action" })?.value
                if action == "handshake" {
                    lock.withLock { sessionInvalidated = false }
                    return (200, Data(#"{"js":{"token":"tok-clean"}}"#.utf8))
                }
                if action == "get_profile" {
                    lock.withLock { profileQueries.append(items) }
                    let forbiddenKeys = Set(["ver", "stb_type", "image_version"])
                    if items.contains(where: { forbiddenKeys.contains($0.name) }) {
                        lock.withLock { sessionInvalidated = true }
                        return (200, Data(#"{"js":{"id":null,"status":1}}"#.utf8))
                    }
                    return (200, Data(#"{"js":{"id":"7297","status":0}}"#.utf8))
                }
                if lock.withLock({ sessionInvalidated }) {
                    return (200, Data())
                }
                if type == "itv" && action == "get_all_channels" {
                    return (200, Data(#"{"js":{"total_items":1,"data":[{"id":"95","name":"Channel 95","censored":"","cmd":"http://stream.example.test:8000/live/u/p/95.ts","tv_genre_id":"76"}]}}"#.utf8))
                }
                if type == "itv" && action == "get_genres" {
                    return (200, Data(#"{"js":[{"id":"*","title":"All"},{"id":"76","title":"Greece"}]}"#.utf8))
                }
                if type == "itv" && action == "create_link" {
                    return (200, Data())
                }
                if type == "series" {
                    return (200, Data())
                }
                if type == "vod" && action == "get_ordered_list" {
                    return (200, Data(#"""
                    {
                      "js": {
                        "total_items": 500,
                        "total_pages": 36,
                        "data": [
                          { "id": "60398", "name": "Target Show", "is_series": 1, "series": [1, 2, 3], "cmd": "eyJ0ZXN0IjoxfQ==" },
                          { "id": "60406", "name": "Unrelated Show", "is_series": 1, "series": [1, 2], "cmd": "eyJ0ZXN0IjoyfQ==" }
                        ]
                      }
                    }
                    """#.utf8))
                }
                return (404, Data())
            }
        }
        defer { MockPortalProtocol.lock.withLock { MockPortalProtocol.handler = nil } }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockPortalProtocol.self]
        let client = try IPTVStalkerClient(
            portal: URL(string: "http://portal.example.test:8000/c")!,
            mac: "00:1A:79:00:00:01",
            session: URLSession(configuration: config)
        )

        let channels = try await client.loadChannels()
        XCTAssertEqual(channels.count, 1)
        XCTAssertEqual(channels.first?.id, "95")
        XCTAssertEqual(channels.first?.categoryName, "Greece")

        let recordedProfiles = lock.withLock { profileQueries }
        XCTAssertEqual(recordedProfiles.count, 1)
        XCTAssertFalse(recordedProfiles[0].contains(where: { ["ver", "stb_type", "image_version"].contains($0.name) }))

        let playback = try await client.resolve(channels[0])
        XCTAssertEqual(playback.url.absoluteString, "http://stream.example.test:8000/live/u/p/95.ts")

        let series = IPTVVODItem(
            id: "stalker:test:series:60398",
            sourceID: UUID(),
            sourceName: "Portal",
            sourceKind: .stalker,
            kind: .series,
            providerID: "60398",
            name: "Target Show",
            normalizedTitle: "target show",
            year: nil,
            tmdbID: nil,
            posterURL: nil,
            backdropURL: nil,
            category: nil,
            rating: nil,
            plot: nil,
            containerExtension: nil,
            streamURL: nil,
            stalkerCommand: "eyJ0ZXN0IjoxfQ=="
        )
        let details = try await client.loadSeriesDetails(series)
        XCTAssertEqual(details.seasons, [1])
        XCTAssertEqual(details.episodesBySeason[1]?.map(\.episode), [1, 2, 3])
    }

    func testFallsBackToLegacyMAGProfileWhenBaselineProfileRejected() async throws {
        final class FallbackProfileProtocol: URLProtocol, @unchecked Sendable {
            static let lock = NSLock()
            nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let fn = Self.lock.withLock { Self.handler }
                let (status, data) = fn?(request) ?? (404, Data())
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: nil
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        let lock = NSLock()
        var profileAttempts: [[String: String]] = []
        FallbackProfileProtocol.lock.withLock {
            FallbackProfileProtocol.handler = { req in
                let items = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let action = items.first(where: { $0.name == "action" })?.value
                if action == "handshake" {
                    return (200, Data(#"{"js":{"token":"tok-legacy"}}"#.utf8))
                }
                if action == "get_profile" {
                    let map = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
                    lock.withLock { profileAttempts.append(map) }
                    if map["stb_type"] == "MAG250" {
                        return (200, Data(#"{"js":{"id":"88"}}"#.utf8))
                    }
                    return (200, Data(#"{"js":{"id":null}}"#.utf8))
                }
                if action == "get_all_channels" {
                    let attempts = lock.withLock { profileAttempts.count }
                    guard attempts == 2 else { return (200, Data()) }
                    return (200, Data(#"{"js":{"data":[{"id":"1","name":"Legacy Channel","cmd":"http://stream.example.test/1.ts"}]}}"#.utf8))
                }
                if action == "get_genres" {
                    return (200, Data(#"{"js":[]}"#.utf8))
                }
                return (404, Data())
            }
        }
        defer { FallbackProfileProtocol.lock.withLock { FallbackProfileProtocol.handler = nil } }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FallbackProfileProtocol.self]
        let client = try IPTVStalkerClient(
            portal: URL(string: "http://legacy.example.test/c/")!,
            mac: "00:1A:79:00:00:01",
            session: URLSession(configuration: config)
        )
        let channels = try await client.loadChannels()
        XCTAssertEqual(channels.map(\.name), ["Legacy Channel"])
        let attempts = lock.withLock { profileAttempts }
        XCTAssertEqual(attempts.count, 2)
        XCTAssertNil(attempts[0]["stb_type"])
        XCTAssertEqual(attempts[1]["stb_type"], "MAG250")
    }
}
