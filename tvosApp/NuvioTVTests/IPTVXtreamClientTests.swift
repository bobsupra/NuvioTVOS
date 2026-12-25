import XCTest
@testable import NuvioTV

final class IPTVXtreamClientTests: XCTestCase {
    func testAPIURLPreservesServerPathPortAndEscapesCredentials() throws {
        let credentials = IPTVXtreamCredentials(server: URL(string: "https://example.test:8443/provider")!, username: "user&one", password: "p=a/ss")
        let url = try XCTUnwrap(IPTVXtreamClient.apiURL(credentials: credentials, action: "get_live_streams"))
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.port, 8443)
        XCTAssertEqual(parts.path, "/provider/player_api.php")
        XCTAssertEqual(parts.queryItems?.first(where: { $0.name == "username" })?.value, "user&one")
        XCTAssertEqual(parts.queryItems?.first(where: { $0.name == "password" })?.value, "p=a/ss")
        let guide = try XCTUnwrap(IPTVXtreamClient.guideURL(credentials: credentials))
        let guideParts = try XCTUnwrap(URLComponents(url: guide, resolvingAgainstBaseURL: false))
        XCTAssertEqual(guideParts.path, "/provider/xmltv.php")
        XCTAssertEqual(guideParts.queryItems?.first(where: { $0.name == "password" })?.value, "p=a/ss")
    }

    func testLiveURLKeepsCredentialsInsidePathComponents() throws {
        let credentials = IPTVXtreamCredentials(server: URL(string: "https://example.test/base")!, username: "user/name", password: "p?word")
        let url = try XCTUnwrap(IPTVXtreamClient.liveURL(credentials: credentials, streamID: "42"))
        XCTAssertEqual(url.absoluteString, "https://example.test/base/live/user%2Fname/p%3Fword/42.ts")
        XCTAssertNil(IPTVXtreamClient.liveURL(credentials: credentials, streamID: "../other"))
        let hls = IPTVXtreamCredentials(server: credentials.server, username: credentials.username, password: credentials.password, output: .hls)
        XCTAssertEqual(IPTVXtreamClient.liveURL(credentials: hls, streamID: "42")?.pathExtension, "m3u8")
    }

    func testRejectsInvalidServerOrMissingCredentials() {
        let server = URL(string: "https://example.test/?token=abc")!
        let credentials = IPTVXtreamCredentials(server: server, username: "user", password: "password")
        XCTAssertNil(IPTVXtreamClient.apiURL(credentials: credentials, action: nil))
        XCTAssertNil(IPTVXtreamClient.liveURL(credentials: credentials, streamID: "1"))
    }

    func testAccountRedirectRejectsAnotherOrigin() throws {
        let source = try XCTUnwrap(URL(string: "https://example.test/player_api.php?username=fixture"))
        let destination = try XCTUnwrap(URL(string: "https://other.test/player_api.php"))
        let task = URLSession.shared.dataTask(with: source)
        let response = try XCTUnwrap(HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil, headerFields: nil))
        var returned: URLRequest?
        IPTVAuthenticatedSession.RedirectGuard().urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: destination)) { returned = $0 }
        XCTAssertNil(returned)
    }

    func testAccountRedirectAllowsOnlyDefaultPortHTTPSUpgradeOnSameHost() throws {
        let http = try XCTUnwrap(URL(string: "http://example.test/player_api.php?username=fixture"))
        let http80 = try XCTUnwrap(URL(string: "http://example.test:80/player_api.php?username=fixture"))
        let https = try XCTUnwrap(URL(string: "https://example.test/player_api.php?username=fixture"))
        let https443 = try XCTUnwrap(URL(string: "https://example.test:443/player_api.php?username=fixture"))
        let otherHost = try XCTUnwrap(URL(string: "https://other.test/player_api.php?username=fixture"))
        let http8080 = try XCTUnwrap(URL(string: "http://example.test:8080/player_api.php?username=fixture"))
        let https8443 = try XCTUnwrap(URL(string: "https://example.test:8443/player_api.php?username=fixture"))

        XCTAssertTrue(IPTVAuthenticatedSession.allowsRedirect(from: http, to: https))
        XCTAssertTrue(IPTVAuthenticatedSession.allowsRedirect(from: http80, to: https443))
        XCTAssertFalse(IPTVAuthenticatedSession.allowsRedirect(from: https, to: http))
        XCTAssertFalse(IPTVAuthenticatedSession.allowsRedirect(from: http, to: otherHost))
        XCTAssertFalse(IPTVAuthenticatedSession.allowsRedirect(from: http8080, to: https8443))
        XCTAssertFalse(IPTVAuthenticatedSession.allowsRedirect(from: http, to: https8443))
        XCTAssertFalse(IPTVAuthenticatedSession.allowsRedirect(from: http8080, to: https))

        let task = URLSession.shared.dataTask(with: http)
        let response = try XCTUnwrap(HTTPURLResponse(url: http, statusCode: 302, httpVersion: nil, headerFields: nil))
        var returned: URLRequest?
        IPTVAuthenticatedSession.RedirectGuard().urlSession(
            URLSession.shared,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: https)
        ) { returned = $0 }
        XCTAssertEqual(returned?.url, https)
    }

    func testDiagnosticSummaryIncludesSafeFixedStepAndRedirectResults() throws {
        let source = try XCTUnwrap(URL(string: "https://example.test/player_api.php?username=secret"))
        let destination = try XCTUnwrap(URL(string: "https://example.test/next"))
        let task = URLSession.shared.dataTask(with: source)
        let response = try XCTUnwrap(HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil, headerFields: nil))
        var returned: URLRequest?
        IPTVAuthenticatedSession.RedirectGuard().urlSession(
            URLSession.shared,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: destination)
        ) { returned = $0 }
        XCTAssertEqual(returned?.url, destination)

        let diagnostic = IPTVXtreamLoadDiagnostic()
        diagnostic.record(step: "Login", result: "HTTP 401")
        diagnostic.recordRedirect(step: "Login", status: 302, followed: false)
        let summary = diagnostic.summary
        XCTAssertTrue(summary.contains("HTTP 401"))
        XCTAssertTrue(summary.contains("HTTP 302, blocked"))
        XCTAssertFalse(summary.contains("secret"))
        XCTAssertFalse(summary.contains("example.test"))
    }

    func testBlockedRedirectDetailShowsOnlySafeOriginReasonAndCredentialPresence() throws {
        let httpsSource = try XCTUnwrap(URL(string: "https://example.test/player_api.php?username=alice&password=secret"))
        let httpSource = try XCTUnwrap(URL(string: "http://example.test:8080/player_api.php?username=alice&password=secret"))

        let crossHostNoCreds = try XCTUnwrap(URL(string: "https://cdn.other.test:443/private/streams.json?sig=abc123"))
        XCTAssertEqual(
            IPTVAuthenticatedSession.blockedRedirectDetail(from: httpsSource, to: crossHostNoCreds),
            "https://cdn.other.test (different host; credentials: no)"
        )

        let crossHostWithCreds = try XCTUnwrap(URL(string: "https://u:p@upstream.other.test:8443/player_api.php?username=alice&password=secret"))
        XCTAssertEqual(
            IPTVAuthenticatedSession.blockedRedirectDetail(from: httpsSource, to: crossHostWithCreds),
            "https://upstream.other.test:8443 (different host; credentials: yes)"
        )

        let downgrade = try XCTUnwrap(URL(string: "http://example.test/player_api.php?username=alice&password=secret"))
        XCTAssertEqual(
            IPTVAuthenticatedSession.blockedRedirectDetail(from: httpsSource, to: downgrade),
            "http://example.test (https→http downgrade; credentials: yes)"
        )

        let crossHostDowngrade = try XCTUnwrap(URL(string: "http://other.test/path"))
        XCTAssertEqual(
            IPTVAuthenticatedSession.blockedRedirectDetail(from: httpsSource, to: crossHostDowngrade),
            "http://other.test (different host, https→http downgrade; credentials: no)"
        )

        let portChange = try XCTUnwrap(URL(string: "https://example.test:8443/streams.json"))
        XCTAssertEqual(
            IPTVAuthenticatedSession.blockedRedirectDetail(from: httpsSource, to: portChange),
            "https://example.test:8443 (different port; credentials: no)"
        )
        XCTAssertEqual(
            IPTVAuthenticatedSession.blockedRedirectDetail(from: httpSource, to: portChange),
            "https://example.test:8443 (different port; credentials: no)"
        )

        let nonHTTP = try XCTUnwrap(URL(string: "file:///etc/passwd"))
        XCTAssertEqual(
            IPTVAuthenticatedSession.blockedRedirectDetail(from: httpsSource, to: nonHTTP),
            "unsupported scheme"
        )

        let ipv6 = try XCTUnwrap(URL(string: "https://[::1]:8443/live?username=alice"))
        XCTAssertEqual(
            IPTVAuthenticatedSession.blockedRedirectDetail(from: httpsSource, to: ipv6),
            "https://[::1]:8443 (different host; credentials: yes)"
        )

        let detail = IPTVAuthenticatedSession.blockedRedirectDetail(from: httpsSource, to: crossHostWithCreds)
        XCTAssertFalse(detail.contains("alice"))
        XCTAssertFalse(detail.contains("secret"))
        XCTAssertFalse(detail.contains("u:p"))
        XCTAssertFalse(detail.contains("player_api.php"))
    }

    func testLoadChannelsThrowsBlockedRedirectWithSafeDetailEvenWithoutDiagnostic() async throws {
        final class XtreamRedirectStubProtocol: URLProtocol, @unchecked Sendable {
            static let lock = NSLock()
            nonisolated(unsafe) static var handler: ((URLRequest, URLProtocolClient, URLProtocol) -> Void)?

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let handler = Self.lock.withLock { Self.handler }
                guard let client, let handler else { return }
                handler(request, client, self)
            }

            override func stopLoading() {}
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [XtreamRedirectStubProtocol.self]
        let session = URLSession(configuration: config, delegate: IPTVAuthenticatedSession.RedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let target = try XCTUnwrap(URL(string: "https://other.test/player_api.php?username=alice&password=secret"))
        XtreamRedirectStubProtocol.lock.withLock {
            XtreamRedirectStubProtocol.handler = { request, client, proto in
                let query = request.url?.query ?? ""
                if query.contains("action=") {
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 302,
                        httpVersion: nil,
                        headerFields: ["Location": target.absoluteString]
                    )!
                    client.urlProtocol(proto, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
                    client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client.urlProtocolDidFinishLoading(proto)
                } else {
                    let body = Data(#"{"user_info":{"auth":1}}"#.utf8)
                    let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client.urlProtocol(proto, didLoad: body)
                    client.urlProtocolDidFinishLoading(proto)
                }
            }
        }

        let credentials = IPTVXtreamCredentials(
            server: try XCTUnwrap(URL(string: "https://example.test")),
            username: "alice",
            password: "secret"
        )
        let client = IPTVXtreamClient(session: session)
        do {
            _ = try await client.loadChannels(credentials: credentials, sourceID: "src-1", diagnostic: nil)
            XCTFail("Expected blockedRedirect error")
        } catch let error as IPTVXtreamError {
            XCTAssertEqual(
                error,
                .blockedRedirect(
                    status: 302,
                    detail: "https://other.test (different host; credentials: yes)"
                )
            )
        }
    }

    func testTransportPreferenceRewritesCompatibleURLsAndPreservesCredentials() throws {
        let tsURL = try XCTUnwrap(URL(string: "https://example.test/base/live/user%2Fname/p%3Fword/42.ts"))
        let hlsURL = try XCTUnwrap(URL(string: "https://example.test/base/live/user%2Fname/p%3Fword/42.m3u8"))
        let queryTS = try XCTUnwrap(URL(string: "https://example.test/get.php?stream=42&output=ts"))
        let queryHLS = try XCTUnwrap(URL(string: "https://example.test/get.php?stream=42&output=m3u8"))

        XCTAssertEqual(IPTVTransportPreference.automatic.resolvedStreamURL(from: tsURL), tsURL)
        XCTAssertEqual(IPTVTransportPreference.automatic.resolvedStreamURL(from: hlsURL), hlsURL)

        XCTAssertEqual(IPTVTransportPreference.hls.resolvedStreamURL(from: tsURL), hlsURL)
        XCTAssertEqual(IPTVTransportPreference.hls.resolvedStreamURL(from: queryTS), queryHLS)

        XCTAssertEqual(IPTVTransportPreference.mpegTS.resolvedStreamURL(from: hlsURL), tsURL)
        XCTAssertEqual(IPTVTransportPreference.mpegTS.resolvedStreamURL(from: queryHLS), queryTS)
    }

    func testXtreamVODAndSeriesEpisodeURLsBuildAndValidate() throws {
        let credentials = IPTVXtreamCredentials(server: URL(string: "https://example.test/base")!, username: "user/name", password: "p?word")
        let movieURL = try XCTUnwrap(IPTVXtreamClient.vodURL(credentials: credentials, streamID: "9001", containerExtension: "MKV"))
        XCTAssertEqual(movieURL.absoluteString, "https://example.test/base/movie/user%2Fname/p%3Fword/9001.mkv")
        let defaultExt = try XCTUnwrap(IPTVXtreamClient.vodURL(credentials: credentials, streamID: "9001", containerExtension: "../bad"))
        XCTAssertEqual(defaultExt.pathExtension, "mp4")
        XCTAssertNil(IPTVXtreamClient.vodURL(credentials: credentials, streamID: "../9001", containerExtension: "mp4"))

        let episodeURL = try XCTUnwrap(IPTVXtreamClient.seriesEpisodeURL(credentials: credentials, episodeID: "5501", containerExtension: "mp4"))
        XCTAssertEqual(episodeURL.absoluteString, "https://example.test/base/series/user%2Fname/p%3Fword/5501.mp4")
    }

    func testXtreamParseSeriesInfoHandlesDictionaryAndArrayEpisodes() throws {
        let credentials = IPTVXtreamCredentials(server: URL(string: "https://example.test")!, username: "u", password: "p")
        let sourceID = UUID()
        let series = IPTVVODItem(
            id: IPTVVODItem.makeContentID(sourceID: sourceID, kind: .series, providerID: "77"),
            sourceID: sourceID,
            sourceName: "Portal",
            sourceKind: .xtream,
            kind: .series,
            providerID: "77",
            name: "Severance",
            normalizedTitle: "severance",
            year: 2022,
            tmdbID: 95396,
            posterURL: nil,
            backdropURL: nil,
            category: "Drama",
            rating: 8.7,
            plot: nil,
            containerExtension: nil,
            streamURL: nil,
            stalkerCommand: nil
        )

        let dictPayload = Data(#"""
        {
          "info": { "plot": "Office mystery", "genre": "Drama, Sci-Fi", "cast": "Adam Scott, Britt Lower" },
          "episodes": {
            "1": [
              { "id": "1001", "episode_num": 1, "title": "Good News About Hell", "container_extension": "mkv", "season": 1, "info": { "plot": "Pilot", "duration": "57m" } },
              { "id": "1002", "episode_num": 2, "title": "Half Loop", "container_extension": "mp4", "season": 1 }
            ],
            "2": [
              { "id": "2001", "episode_num": 1, "title": "Hello, Ms. Cobel", "container_extension": "mp4", "season": 2 }
            ]
          }
        }
        """#.utf8)
        let dictDetails = try IPTVXtreamClient.parseSeriesInfo(data: dictPayload, credentials: credentials, series: series)
        XCTAssertEqual(dictDetails.seasons, [1, 2])
        XCTAssertEqual(dictDetails.episodesBySeason[1]?.count, 2)
        XCTAssertEqual(dictDetails.episodesBySeason[1]?.first?.streamURL?.absoluteString, "https://example.test/series/u/p/1001.mkv")
        XCTAssertEqual(dictDetails.genres, ["Drama", "Sci-Fi"])
        XCTAssertEqual(dictDetails.plot, "Office mystery")

        let arrayPayload = Data(#"""
        {
          "episodes": [
            [{ "id": "3001", "episode_num": 1, "title": "Ep 1", "container_extension": "mp4", "season": 1 }]
          ]
        }
        """#.utf8)
        let arrayDetails = try IPTVXtreamClient.parseSeriesInfo(data: arrayPayload, credentials: credentials, series: series)
        XCTAssertEqual(arrayDetails.seasons, [1])
        XCTAssertEqual(arrayDetails.episodesBySeason[1]?.first?.providerID, "3001")
    }

    func testVODTitleMatcherStripsPortalTagsAndMatchesByTMDBOrTitleYear() {
        let sourceID = UUID()
        let parsed = IPTVVODTitleMatcher.parseTitleAndYear("EN | 4K - Dune: Part Two (2024) [HDR]")
        XCTAssertEqual(parsed.normalizedTitle, "dune part two")
        XCTAssertEqual(parsed.year, 2024)

        let item = IPTVVODItem(
            id: IPTVVODItem.makeContentID(sourceID: sourceID, kind: .movie, providerID: "12"),
            sourceID: sourceID,
            sourceName: "My Portal",
            sourceKind: .xtream,
            kind: .movie,
            providerID: "12",
            name: "EN | 4K - Dune: Part Two (2024) [HDR]",
            normalizedTitle: parsed.normalizedTitle,
            year: parsed.year,
            tmdbID: 693134,
            posterURL: nil,
            backdropURL: nil,
            category: "4K Movies",
            rating: 8.4,
            plot: nil,
            containerExtension: "mkv",
            streamURL: URL(string: "https://example.test/movie/u/p/12.mkv"),
            stalkerCommand: nil
        )

        XCTAssertTrue(IPTVVODTitleMatcher.matches(item: item, kind: .movie, tmdbID: 693134, title: "Different Title", year: nil))
        XCTAssertTrue(IPTVVODTitleMatcher.matches(item: item, kind: .movie, tmdbID: nil, title: "Dune: Part Two", year: 2024))
        XCTAssertFalse(IPTVVODTitleMatcher.matches(item: item, kind: .movie, tmdbID: nil, title: "Dune: Part Two", year: 1984))
        XCTAssertFalse(IPTVVODTitleMatcher.matches(item: item, kind: .series, tmdbID: 693134, title: "Dune: Part Two", year: 2024))
    }

    func testVODLibraryIndexHomeSectionsDetailsMetadataAndMainCatalogStreamMatching() async throws {
        let index = IPTVVODLibraryIndex()
        let sourceID = UUID()
        let source = IPTVSource(
            id: sourceID,
            name: "Portal Prime",
            playlistURL: "https://example.test",
            kind: .xtream,
            username: "u",
            password: "p"
        )
        let movie = IPTVVODItem(
            id: IPTVVODItem.makeContentID(sourceID: sourceID, kind: .movie, providerID: "501"),
            sourceID: sourceID,
            sourceName: source.name,
            sourceKind: .xtream,
            kind: .movie,
            providerID: "501",
            name: "EN | Arrival (2016)",
            normalizedTitle: "arrival",
            year: 2016,
            tmdbID: 329865,
            posterURL: URL(string: "https://example.test/arrival.jpg"),
            backdropURL: nil,
            category: "Sci-Fi",
            rating: 7.9,
            plot: "Linguist communicates with visitors.",
            containerExtension: "mp4",
            streamURL: URL(string: "https://example.test/movie/u/p/501.mp4"),
            stalkerCommand: nil
        )
        let series = IPTVVODItem(
            id: IPTVVODItem.makeContentID(sourceID: sourceID, kind: .series, providerID: "801"),
            sourceID: sourceID,
            sourceName: source.name,
            sourceKind: .stalker,
            kind: .series,
            providerID: "801",
            name: "Portal Exclusive Show",
            normalizedTitle: "portal exclusive show",
            year: 2025,
            tmdbID: nil,
            posterURL: nil,
            backdropURL: nil,
            category: "Exclusive",
            rating: nil,
            plot: "Only on portal",
            containerExtension: nil,
            streamURL: nil,
            stalkerCommand: nil
        )
        let episode = IPTVVODEpisode(
            id: "\(series.id):1:2",
            providerID: "ep2",
            season: 1,
            episode: 2,
            title: "Episode 2",
            plot: "Second episode",
            posterURL: nil,
            duration: "45m",
            streamURL: nil,
            stalkerCommand: "/media/file_801.mpg",
            stalkerEpisodeNumber: 2
        )
        let seriesDetails = IPTVVODSeriesDetails(
            item: series,
            plot: "Only on portal",
            backdropURL: nil,
            cast: [],
            director: [],
            genres: ["Exclusive"],
            seasons: [1],
            episodesBySeason: [1: [episode]]
        )

        index.store(items: [movie], kind: .movie, for: source, profileID: "profile-1")
        index.store(items: [series], kind: .series, for: source, profileID: "profile-1")
        index.storeSeriesDetails(seriesDetails, profileID: "profile-1")

        // Home catalog rows include separate Movies and Series sections.
        let homeSections = index.homeSections(for: "profile-1")
        XCTAssertEqual(homeSections.count, 2)
        XCTAssertEqual(homeSections[0].id, TVHomeSection.iptvVODMoviesId(sourceID: sourceID))
        XCTAssertEqual(homeSections[1].id, TVHomeSection.iptvVODSeriesId(sourceID: sourceID))
        XCTAssertFalse(homeSections[0].items[0].isLiveOrChannelContent)

        // Portal-only series metadata resolves full episodes for DetailsScreen even without TMDB/IMDb match.
        let fetchedPortalMeta = await index.metaForDetails(forContentId: series.id)
        let portalMeta = try XCTUnwrap(fetchedPortalMeta)
        XCTAssertEqual(portalMeta.type, "series")
        XCTAssertEqual(portalMeta.videos?.count, 1)
        XCTAssertEqual(portalMeta.videos?.first?.season, 1)
        XCTAssertEqual(portalMeta.videos?.first?.episode, 2)

        // Main catalog movie matches portal movie and offers playable stream alongside scrapers.
        let mainCatalogStreams = await index.resolveStreams(
            videoId: "tt2543164",
            type: "movie",
            titleHint: "Arrival",
            yearHint: 2016,
            tmdbIDHint: 329865
        )
        XCTAssertEqual(mainCatalogStreams.count, 1)
        XCTAssertEqual(mainCatalogStreams.first?.url, "https://example.test/movie/u/p/501.mp4")

        // Stalker episode emits deferred stalker-vod:// URL that round-trips cleanly.
        let seriesStreams = await index.resolveStreams(
            videoId: "\(series.id):1:2",
            type: "series"
        )
        let deferredRaw = try XCTUnwrap(seriesStreams.first?.url)
        let deferredURL = try XCTUnwrap(URL(string: deferredRaw))
        let parsedDeferred = try XCTUnwrap(IPTVVODLibraryIndex.parseStalkerDeferredURL(deferredURL))
        XCTAssertEqual(parsedDeferred.sourceID, sourceID)
        XCTAssertEqual(parsedDeferred.kind, .series)
        XCTAssertEqual(parsedDeferred.command, "/media/file_801.mpg")
        XCTAssertEqual(parsedDeferred.episodeNumber, 2)

        // Profile removal clears indexed portal items.
        index.removeProfile("profile-1")
        XCTAssertTrue(index.homeSections(for: "profile-1").isEmpty)
    }
}
