import Foundation
import XCTest
@testable import NuvioTV

private final class JellyfinMockURLProtocol: URLProtocol {
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class JellyfinClientTests: XCTestCase {
    private var session: URLSession!
    private let baseURL = URL(string: "http://192.168.1.100:8096")!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [JellyfinMockURLProtocol.self]
        session = URLSession(configuration: config)
    }

    func testRetryAfterReadsSecondsAndHTTPDates() {
        let now = Date(timeIntervalSince1970: 1_793_000_000)
        XCTAssertEqual(JellyfinClient.retryAfterSeconds("3", now: now), 3)
        XCTAssertEqual(JellyfinClient.retryAfterSeconds(" 120 ", now: now), 120)
        let in90 = now.addingTimeInterval(90)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        for format in ["EEE, dd MMM yyyy HH:mm:ss 'GMT'", "EEEE, dd-MMM-yy HH:mm:ss 'GMT'", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            let header = formatter.string(from: in90)
            XCTAssertEqual(JellyfinClient.retryAfterSeconds(header, now: now) ?? -1, 90, accuracy: 1, header)
        }
        // A date already past means "now"; garbage and negatives are ignored.
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        XCTAssertEqual(JellyfinClient.retryAfterSeconds(formatter.string(from: now.addingTimeInterval(-60)), now: now), 0)
        XCTAssertNil(JellyfinClient.retryAfterSeconds("soon", now: now))
        XCTAssertNil(JellyfinClient.retryAfterSeconds("-5", now: now))
        XCTAssertNil(JellyfinClient.retryAfterSeconds(nil, now: now))
    }

    func testRetryHonorsTheServerOrGivesUpWhenItAsksTooMuch() {
        let now = Date(timeIntervalSince1970: 1_793_000_000)
        XCTAssertEqual(JellyfinClient.retryDecision(retryAfter: "3", attempt: 0, now: now), .retry(after: 3))
        XCTAssertEqual(JellyfinClient.retryDecision(retryAfter: "30", attempt: 0, now: now), .retry(after: 30))
        // Retrying after 30 s when the server said 120 would only hit its limit again.
        XCTAssertEqual(JellyfinClient.retryDecision(retryAfter: "120", attempt: 0, now: now), .giveUp(serverWait: 120))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        XCTAssertEqual(
            JellyfinClient.retryDecision(retryAfter: formatter.string(from: now.addingTimeInterval(120)), attempt: 0, now: now),
            .giveUp(serverWait: 120)
        )
        XCTAssertEqual(
            JellyfinClient.retryDecision(retryAfter: formatter.string(from: now.addingTimeInterval(10)), attempt: 0, now: now),
            .retry(after: 10)
        )
        // No header: back off 1, 2, 4, 8 ... capped at 30 s.
        XCTAssertEqual(JellyfinClient.retryDecision(retryAfter: nil, attempt: 0, now: now), .retry(after: 1))
        XCTAssertEqual(JellyfinClient.retryDecision(retryAfter: nil, attempt: 3, now: now), .retry(after: 8))
        XCTAssertEqual(JellyfinClient.retryDecision(retryAfter: "soon", attempt: 1, now: now), .retry(after: 2))
        XCTAssertEqual(JellyfinClient.retryDecision(retryAfter: nil, attempt: 10, now: now), .retry(after: 30))
    }

    func testALongServerWaitFailsAtOnceWithTryAgainLater() async {
        var requests = 0
        JellyfinMockURLProtocol.requestHandler = { request in
            requests += 1
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "120"]
            )!
            return (response, Data())
        }
        let client = JellyfinClient(baseURL: baseURL, accessToken: "token", session: session)
        do {
            try await client.ping()
            XCTFail("Expected a rate-limited error")
        } catch let error as JellyfinClient.RateLimitedError {
            XCTAssertEqual(error.retryAfter, 120)
            XCTAssertTrue(error.localizedDescription.contains("2"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(requests, 1)
    }

    func testAnOversizedRetryAfterFallsBackToTryAgainLater() async {
        // Finite but far too large to convert to whole minutes.
        let tryAgainLater = JellyfinClient.RateLimitedError(retryAfter: nil).errorDescription
        for header in ["1e308", "99999999999999999999999999", "86401"] {
            XCTAssertEqual(
                JellyfinClient.retryDecision(retryAfter: header, attempt: 0),
                .giveUp(serverWait: JellyfinClient.retryAfterSeconds(header)!),
                header
            )
            let error = JellyfinClient.RateLimitedError(retryAfter: JellyfinClient.retryAfterSeconds(header))
            XCTAssertNil(error.minutesToShow, header)
            XCTAssertEqual(error.errorDescription, tryAgainLater, header)
        }
        XCTAssertEqual(JellyfinClient.RateLimitedError(retryAfter: 86_400).minutesToShow, 1_440)
        XCTAssertEqual(JellyfinClient.RateLimitedError(retryAfter: 61).minutesToShow, 2)
        XCTAssertNil(JellyfinClient.RateLimitedError(retryAfter: .infinity).minutesToShow)
        XCTAssertNil(JellyfinClient.RateLimitedError(retryAfter: nil).minutesToShow)

        // End to end: the request fails cleanly instead of crashing.
        JellyfinMockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "1e308"]
            )!
            return (response, Data())
        }
        let client = JellyfinClient(baseURL: baseURL, accessToken: "token", session: session)
        do {
            try await client.ping()
            XCTFail("Expected a rate-limited error")
        } catch {
            XCTAssertEqual(error.localizedDescription, tryAgainLater)
        }
    }

    func testAShortServerWaitIsRetried() async throws {
        var requests = 0
        JellyfinMockURLProtocol.requestHandler = { request in
            requests += 1
            let status = requests == 1 ? 429 : 200
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Retry-After": "0"]
            )!
            return (response, Data("{}".utf8))
        }
        let client = JellyfinClient(baseURL: baseURL, accessToken: "token", session: session)
        try await client.ping()
        XCTAssertEqual(requests, 2)
    }

    func testRunningOutOfRetriesSaysToTryAgain() async {
        var requests = 0
        JellyfinMockURLProtocol.requestHandler = { request in
            requests += 1
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 503, httpVersion: nil, headerFields: ["Retry-After": "0"]
            )!
            return (response, Data())
        }
        let client = JellyfinClient(baseURL: baseURL, accessToken: "token", session: session)
        do {
            try await client.ping()
            XCTFail("Expected a rate-limited error")
        } catch {
            XCTAssertTrue(error is JellyfinClient.RateLimitedError, "\(error)")
        }
        XCTAssertEqual(requests, JellyfinClient.rateLimitRetryLimit + 1)
    }

    func testCancellingDuringTheWaitStopsAtOnce() async {
        var requests = 0
        JellyfinMockURLProtocol.requestHandler = { request in
            requests += 1
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "20"]
            )!
            return (response, Data())
        }
        let client = JellyfinClient(baseURL: baseURL, accessToken: "token", session: session)
        let started = Date()
        let task = Task { try await client.ping() }
        try? await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        let result = await task.result
        if case .success = result { XCTFail("Expected cancellation") }
        if case .failure(let error) = result { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(requests, 1)
    }

    override func tearDown() {
        JellyfinMockURLProtocol.requestHandler = nil
        session = nil
        super.tearDown()
    }

    // MARK: - Authentication & Headers

    func testAuthenticateUsesStandardAuthorizationHeader() async throws {
        var capturedRequest: URLRequest?

        JellyfinMockURLProtocol.requestHandler = { request in
            capturedRequest = request
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = """
            {
                "User": { "Id": "user-abc-123" },
                "AccessToken": "token-xyz-789"
            }
            """
            return (response, Data(json.utf8))
        }

        let result = try await JellyfinClient.authenticate(
            baseURL: baseURL,
            username: "admin",
            password: "password123",
            session: session
        )

        XCTAssertEqual(result.userId, "user-abc-123")
        XCTAssertEqual(result.accessToken, "token-xyz-789")

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.url?.path, "/Users/AuthenticateByName")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let authHeader = try XCTUnwrap(req.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(authHeader.starts(with: "MediaBrowser "))
        XCTAssertTrue(authHeader.contains("Client=\"Nuvio\""))
        XCTAssertTrue(authHeader.contains("Device=\"Apple TV\""))
        XCTAssertTrue(authHeader.contains("DeviceId=\"NuvioTV-AppleTV\""))
        XCTAssertNil(req.value(forHTTPHeaderField: "X-Emby-Authorization"))
    }

    func testCurrentUserIdUsesUsersMeWhenSupported() async throws {
        var capturedRequest: URLRequest?

        JellyfinMockURLProtocol.requestHandler = { request in
            capturedRequest = request
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = """
            {
                "Id": "emby-user-456"
            }
            """
            return (response, Data(json.utf8))
        }

        let userId = try await JellyfinClient.currentUserId(
            baseURL: baseURL,
            apiKey: "my-api-key",
            session: session
        )

        XCTAssertEqual(userId, "emby-user-456")

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.url?.path, "/Users/Me")
        let authHeader = try XCTUnwrap(req.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(authHeader.contains("Token=\"my-api-key\""))
        XCTAssertNil(req.value(forHTTPHeaderField: "X-Emby-Token"))
    }

    func testCurrentUserIdFallsBackToUsersWhenMeReturns400() async throws {
        var requestedPaths: [String] = []

        JellyfinMockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            requestedPaths.append(path)

            if path == "/Users/Me" {
                // Jellyfin 10.9/12 returns 400 for API keys on /Users/Me
                let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (response, Data("Cannot authenticate user with an API key".utf8))
            } else if path == "/Users" {
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let json = """
                [
                    {
                        "Id": "regular-user-id",
                        "Name": "RegularUser",
                        "Policy": { "IsAdministrator": false }
                    },
                    {
                        "Id": "admin-user-id",
                        "Name": "AdminUser",
                        "Policy": { "IsAdministrator": true }
                    }
                ]
                """
                return (response, Data(json.utf8))
            } else {
                let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (response, Data())
            }
        }

        let userId = try await JellyfinClient.currentUserId(
            baseURL: baseURL,
            apiKey: "jellyfin-admin-key",
            session: session
        )

        // Should prefer admin user
        XCTAssertEqual(userId, "admin-user-id")
        XCTAssertEqual(requestedPaths, ["/Users/Me", "/Users"])
    }

    func testCurrentUserIdMatchesSpecifiedUsernameOnFallback() async throws {
        JellyfinMockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path == "/Users/Me" {
                let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (response, Data("Bad Request".utf8))
            } else if path == "/Users" {
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let json = """
                [
                    {
                        "Id": "admin-id",
                        "Name": "Admin",
                        "Policy": { "IsAdministrator": true }
                    },
                    {
                        "Id": "target-user-id",
                        "Name": "TargetUser",
                        "Policy": { "IsAdministrator": false }
                    }
                ]
                """
                return (response, Data(json.utf8))
            }
            return (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let userId = try await JellyfinClient.currentUserId(
            baseURL: baseURL,
            apiKey: "some-key",
            username: "targetuser",
            session: session
        )

        XCTAssertEqual(userId, "target-user-id")
    }

    func testCurrentUserIdThrowsUnauthorizedOn401() async {
        JellyfinMockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        do {
            _ = try await JellyfinClient.currentUserId(baseURL: self.baseURL, apiKey: "invalid-key", session: self.session)
            XCTFail("Expected unauthorized error to be thrown")
        } catch let error as JellyfinClient.ClientError {
            XCTAssertEqual(error.message, L10n.string("jellyfin_error_unauthorized", fallback: "Invalid API key or credentials"))
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testPingSendsStandardAuthorizationHeader() async throws {
        var capturedRequest: URLRequest?

        JellyfinMockURLProtocol.requestHandler = { request in
            capturedRequest = request
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"ServerName":"Jellyfin"}"#.utf8))
        }

        let client = JellyfinClient(baseURL: baseURL, accessToken: "test-token-123", session: session)
        try await client.ping()

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.url?.path, "/System/Info")
        let authHeader = try XCTUnwrap(req.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(authHeader.contains("Token=\"test-token-123\""))
        XCTAssertNil(req.value(forHTTPHeaderField: "X-Emby-Token"))
    }

    func testLibrariesAndItemsParsing() async throws {
        JellyfinMockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if path == "/Users/user-1/Views" {
                let json = """
                {
                    "Items": [
                        { "Id": "lib-1", "Name": "Movies", "CollectionType": "movies" },
                        { "Id": "lib-2", "Name": "TV Shows", "CollectionType": "tvshows" }
                    ]
                }
                """
                return (response, Data(json.utf8))
            } else if path == "/Users/user-1/Items" {
                let startIndex = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
                    .first(where: { $0.name == "StartIndex" })?.value ?? "0"
                guard startIndex == "0" else {
                    return (response, Data(#"{"Items":[]}"#.utf8))
                }
                let json = """
                {
                    "Items": [
                        {
                            "Id": "movie-1",
                            "Name": "Sample Movie",
                            "Type": "Movie",
                            "Overview": "Movie overview",
                            "ProductionYear": 2024,
                            "CommunityRating": 8.5,
                            "ImageTags": { "Primary": "poster-v1" }
                        }
                    ]
                }
                """
                return (response, Data(json.utf8))
            }
            return (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let client = JellyfinClient(baseURL: baseURL, accessToken: "test-token", session: session)
        let libraries = try await client.libraries(userId: "user-1")
        XCTAssertEqual(libraries.count, 2)
        XCTAssertEqual(libraries[0].name, "Movies")
        XCTAssertEqual(libraries[1].name, "TV Shows")

        let items = try await client.items(userId: "user-1", libraryId: "lib-1")
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].name, "Sample Movie")
        XCTAssertEqual(items[0].type, "Movie")
        XCTAssertEqual(items[0].productionYear, 2024)
        XCTAssertEqual(items[0].communityRating, 8.5)
        XCTAssertEqual(items[0].primaryImageTag, "poster-v1")
        XCTAssertNil(items[0].primaryImageAspectRatio)
        let ordinaryTitle = try XCTUnwrap(JellyfinLibraryResolver.resolve(items, serverID: "server-1").titles.first)
        XCTAssertNil(ordinaryTitle.primaryImageAspectRatio)
        let ordinaryMeta = JellyfinLibraryIndex.meta(
            for: ordinaryTitle,
            requestedContentId: ordinaryTitle.contentId,
            serverAccessByID: ["server-1": JellyfinServerAccess(baseURL: baseURL, accessToken: "token")]
        )
        XCTAssertNil(ordinaryMeta?.posterShape)
    }

    func testBoxSetItemsPreserveWidePrimaryArtworkAndCollectionOrder() async throws {
        var capturedQuery: [String: String] = [:]
        JellyfinMockURLProtocol.requestHandler = { request in
            guard let url = request.url else {
                return (HTTPURLResponse(url: URL(string: "http://invalid")!, statusCode: 400, httpVersion: nil, headerFields: nil)!, Data())
            }
            capturedQuery = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).compactMap {
                guard let value = $0.value else { return nil }
                return ($0.name, value)
            })
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = """
            {
                "Items": [{
                    "Id": "boxset-1",
                    "Name": "Discover",
                    "Type": "BoxSet",
                    "ImageTags": { "Primary": "wide-cover-v2" },
                    "BackdropImageTags": ["wide-backdrop-v1"],
                    "PrimaryImageAspectRatio": 1.7777778
                }],
                "TotalRecordCount": 1,
                "StartIndex": 0
            }
            """
            return (response, Data(json.utf8))
        }

        let client = JellyfinClient(baseURL: baseURL, accessToken: "test-token", session: session)
        let items = try await client.items(userId: "user-1", libraryId: "boxsets-1", includeItemTypes: "BoxSet")
        XCTAssertEqual(capturedQuery["IncludeItemTypes"], "BoxSet")
        XCTAssertTrue(capturedQuery["Fields"]?.contains("PrimaryImageAspectRatio") == true)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.type, "BoxSet")
        XCTAssertEqual(item.primaryImageTag, "wide-cover-v2")
        XCTAssertEqual(item.primaryImageAspectRatio ?? 0, 1.7777778, accuracy: 0.0001)

        let title = try XCTUnwrap(JellyfinLibraryResolver.resolve(
            items,
            serverID: "server-1",
            libraryID: "boxsets-1",
            libraryName: "Collections"
        ).titles.first)
        XCTAssertEqual(title.type, "boxset")
        XCTAssertEqual(title.collectionOrder, 0)
        XCTAssertEqual(title.primaryImageTag, "wide-cover-v2")
        XCTAssertEqual(CollectionTileShape.fromAspectRatio(title.primaryImageAspectRatio), .landscape)
        let meta = try XCTUnwrap(JellyfinLibraryIndex.meta(
            for: title,
            requestedContentId: title.contentId,
            serverAccessByID: ["server-1": JellyfinServerAccess(baseURL: baseURL, accessToken: "token")]
        ))
        XCTAssertEqual(meta.posterShape, CollectionTileShape.landscape.rawValue)
        let posterURL = try XCTUnwrap(URLComponents(string: try XCTUnwrap(meta.posterUrl)))
        XCTAssertEqual(posterURL.queryItems?.first(where: { $0.name == "tag" })?.value, "wide-cover-v2")
    }

    func testItemsPaginatesWhenTotalRecordCountExceedsPageSize() async throws {
        var requestedStartIndices: [String] = []

        JellyfinMockURLProtocol.requestHandler = { request in
            guard let url = request.url else {
                return (HTTPURLResponse(url: URL(string: "http://error")!, statusCode: 400, httpVersion: nil, headerFields: nil)!, Data())
            }
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let startIndex = components?.queryItems?.first(where: { $0.name == "StartIndex" })?.value ?? "0"
            requestedStartIndices.append(startIndex)

            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if startIndex == "0" {
                // First page returns 24 items with TotalRecordCount: 50 (matching Silo server behavior)
                var itemsJson = ""
                for i in 0..<24 {
                    itemsJson += """
                    {
                        "Id": "item-\(i)",
                        "Name": "Movie \(i)",
                        "Type": "Movie",
                        "ProductionYear": \(2020 + i)
                    }\(i < 23 ? "," : "")
                    """
                }
                let json = """
                {
                    "Items": [\(itemsJson)],
                    "TotalRecordCount": 50,
                    "StartIndex": 0
                }
                """
                return (response, Data(json.utf8))
            } else if startIndex == "24" {
                // Second page returns next 24 items
                var itemsJson = ""
                for i in 24..<48 {
                    itemsJson += """
                    {
                        "Id": "item-\(i)",
                        "Name": "Movie \(i)",
                        "Type": "Movie",
                        "ProductionYear": \(2020 + i)
                    }\(i < 47 ? "," : "")
                    """
                }
                let json = """
                {
                    "Items": [\(itemsJson)],
                    "TotalRecordCount": 50,
                    "StartIndex": 24
                }
                """
                return (response, Data(json.utf8))
            } else if startIndex == "48" {
                // Third page returns final 2 items
                let json = """
                {
                    "Items": [
                        { "Id": "item-48", "Name": "Movie 48", "Type": "Movie" },
                        { "Id": "item-49", "Name": "Movie 49", "Type": "Movie" }
                    ],
                    "TotalRecordCount": 50,
                    "StartIndex": 48
                }
                """
                return (response, Data(json.utf8))
            }

            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let client = JellyfinClient(baseURL: baseURL, accessToken: "test-token", session: session)
        var progressUpdates: [Int] = []
        let items = try await client.items(userId: "user-1", libraryId: "lib-movies") { countSoFar in
            progressUpdates.append(countSoFar)
        }

        XCTAssertEqual(items.count, 50, "All 50 items should be paginated and imported")
        XCTAssertEqual(requestedStartIndices, ["0", "24", "48"])
        XCTAssertEqual(progressUpdates, [24, 48, 50])
        XCTAssertEqual(items.first?.id, "item-0")
        XCTAssertEqual(items.last?.id, "item-49")
    }

    func testBareArrayPaginationContinuesUntilAnEmptyPage() async throws {
        var requestedStartIndices: [String] = []
        JellyfinMockURLProtocol.requestHandler = { request in
            let url = request.url!
            let startIndex = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "StartIndex" })?.value ?? "0"
            requestedStartIndices.append(startIndex)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let start = Int(startIndex) ?? 0
            let items = (start..<min(start + 24, 50)).map { index in
                ["Id": "movie-\(index)", "Name": "Movie \(index)", "Type": "Movie"]
            }
            return (response, try JSONSerialization.data(withJSONObject: items))
        }

        let client = JellyfinClient(baseURL: baseURL, accessToken: "test-token", session: session)
        let items = try await client.items(userId: "user-1", libraryId: "lib-1")

        XCTAssertEqual(items.count, 50)
        XCTAssertEqual(requestedStartIndices, ["0", "24", "48", "50"], "Short bare-array pages may be server-capped")
    }

    func testItemsRejectMalformedItemsArray() async throws {
        JellyfinMockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"Items":"not-an-array"}"#.utf8))
        }

        let client = JellyfinClient(baseURL: baseURL, accessToken: "test-token", session: session)
        do {
            _ = try await client.items(userId: "user-1", libraryId: "lib-1")
            XCTFail("Malformed Items must fail instead of looking like an empty library")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    func testItemsRejectRepeatedPageWithoutForwardProgress() async throws {
        var requestedStartIndices: [String] = []
        JellyfinMockURLProtocol.requestHandler = { request in
            let url = request.url!
            let startIndex = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "StartIndex" })?.value ?? "0"
            requestedStartIndices.append(startIndex)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"Items":[{"Id":"same","Name":"Same","Type":"Movie"}]}"#.utf8))
        }

        let client = JellyfinClient(baseURL: baseURL, accessToken: "test-token", session: session)
        do {
            _ = try await client.items(userId: "user-1", libraryId: "lib-1")
            XCTFail("A repeated page should stop the pagination loop")
        } catch let error as JellyfinClient.ClientError {
            XCTAssertTrue(error.message.contains("repeated"))
        }
        XCTAssertEqual(requestedStartIndices, ["0", "1"])
    }

    func testEpisodesFetchesAndPaginatesShowsEpisodes() async throws {
        var requestedPath: String?
        var capturedUserId: String?

        JellyfinMockURLProtocol.requestHandler = { request in
            guard let url = request.url else {
                return (HTTPURLResponse(url: URL(string: "http://error")!, statusCode: 400, httpVersion: nil, headerFields: nil)!, Data())
            }
            requestedPath = url.path
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            capturedUserId = components?.queryItems?.first(where: { $0.name == "userId" })?.value

            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            // Notice: Silo/Jellyfin shows episode response might omit SeriesId because it's in the path
            let json = """
            {
                "Items": [
                    {
                        "Id": "ep-1",
                        "Name": "Pilot",
                        "Type": "Episode",
                        "IndexNumber": 1,
                        "ParentIndexNumber": 1,
                        "MediaSources": [{ "Container": "mkv", "Size": 1048576 }]
                    },
                    {
                        "Id": "ep-2",
                        "Name": "Episode 2",
                        "Type": "Episode",
                        "IndexNumber": 2,
                        "ParentIndexNumber": 1,
                        "MediaSources": [{ "Container": "mkv", "Size": 1048576 }]
                    }
                ],
                "TotalRecordCount": 2,
                "StartIndex": 0
            }
            """
            return (response, Data(json.utf8))
        }

        let client = JellyfinClient(baseURL: baseURL, accessToken: "test-token", session: session)
        let episodes = try await client.episodes(seriesId: "series-abc", userId: "user-1")

        XCTAssertEqual(episodes.count, 2)
        XCTAssertEqual(requestedPath, "/Shows/series-abc/Episodes")
        XCTAssertEqual(capturedUserId, "user-1")
        XCTAssertEqual(episodes[0].id, "ep-1")
        XCTAssertEqual(episodes[0].seriesId, "series-abc", "Should fall back to seriesId parameter when omitted in payload")
        XCTAssertEqual(episodes[0].indexNumber, 1)
        XCTAssertEqual(episodes[0].parentIndexNumber, 1)
        XCTAssertEqual(episodes[1].id, "ep-2")
        XCTAssertEqual(episodes[1].seriesId, "series-abc")
    }

    // MARK: - Emby Support

    func testEmbyAuthenticateUsesEmbyPrefixAndEmbyAuthorizationHeader() async throws {
        var capturedRequest: URLRequest?

        JellyfinMockURLProtocol.requestHandler = { request in
            capturedRequest = request
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = """
            {
                "User": { "Id": "emby-user-1" },
                "AccessToken": "emby-token-abc"
            }
            """
            return (response, Data(json.utf8))
        }

        let result = try await JellyfinClient.authenticate(
            baseURL: baseURL,
            username: "alice",
            password: "secret",
            serverKind: .emby,
            session: session
        )

        XCTAssertEqual(result.userId, "emby-user-1")
        XCTAssertEqual(result.accessToken, "emby-token-abc")
        XCTAssertEqual(result.resolvedBaseURL.absoluteString, "http://192.168.1.100:8096/emby")

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.url?.path, "/emby/Users/AuthenticateByName")
        XCTAssertEqual(req.httpMethod, "POST")
        let embyAuth = try XCTUnwrap(req.value(forHTTPHeaderField: "X-Emby-Authorization"))
        XCTAssertTrue(embyAuth.starts(with: "MediaBrowser "))
        XCTAssertTrue(embyAuth.contains("Client=\"Nuvio\""))
        XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
    }

    func testEmbyAuthenticateFallsBackToRootWhenEmbyPrefixReturns404() async throws {
        var requestedPaths: [String] = []

        JellyfinMockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            requestedPaths.append(path)
            if path == "/emby/Users/AuthenticateByName" {
                let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (response, Data())
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = """
            {
                "User": { "Id": "emby-root-user" },
                "AccessToken": "emby-root-token"
            }
            """
            return (response, Data(json.utf8))
        }

        let result = try await JellyfinClient.authenticate(
            baseURL: baseURL,
            username: "alice",
            password: "secret",
            serverKind: .emby,
            session: session
        )

        XCTAssertEqual(requestedPaths, ["/emby/Users/AuthenticateByName", "/Users/AuthenticateByName"])
        XCTAssertEqual(result.userId, "emby-root-user")
        XCTAssertEqual(result.resolvedBaseURL.absoluteString, "http://192.168.1.100:8096")
    }

    func testEmbyAuthenticateDoesNotDoubleEmbyPrefix() async throws {
        var requestedPaths: [String] = []

        JellyfinMockURLProtocol.requestHandler = { request in
            requestedPaths.append(request.url?.path ?? "")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = """
            {
                "User": { "Id": "emby-user-2" },
                "AccessToken": "emby-token-def"
            }
            """
            return (response, Data(json.utf8))
        }

        let prefixedURL = URL(string: "https://media.example.com/emby/")!
        let result = try await JellyfinClient.authenticate(
            baseURL: prefixedURL,
            username: "bob",
            password: "pw",
            serverKind: .emby,
            session: session
        )

        XCTAssertEqual(requestedPaths, ["/emby/Users/AuthenticateByName"])
        XCTAssertEqual(result.resolvedBaseURL.absoluteString, "https://media.example.com/emby")
    }

    func testEmbyClientRequestsUseEmbyHeadersAndDecodeProviderIdsAndMediaSourceId() async throws {
        var capturedRequest: URLRequest?

        JellyfinMockURLProtocol.requestHandler = { request in
            capturedRequest = request
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = """
            {
                "Items": [
                    {
                        "Id": "1042",
                        "Name": "Fight Club",
                        "Type": "Movie",
                        "ProductionYear": 1999,
                        "ProviderIds": { "imdb": "tt0137523", "tmdb": "550" },
                        "People": [
                            { "Name": "Brad Pitt", "Type": "Actor" },
                            { "Name": "David Fincher", "Type": "Director" }
                        ],
                        "MediaSources": [
                            { "Id": "mediasource_1042", "Container": "mkv", "Size": 4200000000 }
                        ]
                    }
                ],
                "TotalRecordCount": 1,
                "StartIndex": 0
            }
            """
            return (response, Data(json.utf8))
        }

        let embyBase = URL(string: "http://192.168.1.50:8096/emby")!
        let client = JellyfinClient(baseURL: embyBase, accessToken: "emby-secret", serverKind: .emby, session: session)
        let items = try await client.items(userId: "u1", libraryId: "lib1")

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.url?.path, "/emby/Users/u1/Items")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Emby-Token"), "emby-secret")
        let embyAuth = try XCTUnwrap(req.value(forHTTPHeaderField: "X-Emby-Authorization"))
        XCTAssertTrue(embyAuth.contains("Token=\"emby-secret\""))
        XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))

        XCTAssertEqual(items.count, 1)
        let movie = items[0]
        XCTAssertEqual(movie.imdbId, "tt0137523")
        XCTAssertEqual(movie.tmdbId, 550)
        XCTAssertEqual(movie.cast, ["Brad Pitt"])
        XCTAssertEqual(movie.directors, ["David Fincher"])
        XCTAssertEqual(movie.mediaSourceId, "mediasource_1042")
        XCTAssertEqual(movie.container, "mkv")
    }

    func testEmbyStreamURLFormatsDirectStreamParameters() throws {
        let embyBase = URL(string: "http://192.168.1.50:8096/emby")!
        let mkvItem = JellyfinIndexedItem(itemId: "1042", container: "mkv", size: 4200, mediaSourceId: "ms-1042")
        let mkvURL = try XCTUnwrap(mkvItem.streamURL(baseURL: embyBase, accessToken: "tok", serverKind: .emby))
        let mkvComponents = try XCTUnwrap(URLComponents(url: mkvURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(mkvComponents.path, "/emby/Videos/1042/stream.mkv")
        let mkvQuery = Dictionary(uniqueKeysWithValues: (mkvComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(mkvQuery["Static"], "true")
        XCTAssertEqual(mkvQuery["MediaSourceId"], "ms-1042")
        XCTAssertEqual(mkvQuery["api_key"], "tok")
        XCTAssertEqual(mkvQuery["container"], "mkv")

        let multiContainerItem = JellyfinIndexedItem(itemId: "1043", container: "mov,mp4,m4a,3gp,3g2,mj2", size: 1200)
        let multiURL = try XCTUnwrap(multiContainerItem.streamURL(baseURL: embyBase, accessToken: "tok", serverKind: .emby))
        let multiComponents = try XCTUnwrap(URLComponents(url: multiURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(multiComponents.path, "/emby/Videos/1043/stream")
        let multiQuery = Dictionary(uniqueKeysWithValues: (multiComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(multiQuery["MediaSourceId"], "1043")
        XCTAssertNil(multiQuery["container"])
    }

    func testServerConfigBackwardsCompatibilityAndEmbyRoundTrip() throws {
        let legacyJSON = """
        {
            "id": "legacy-1",
            "displayName": "Home Jellyfin",
            "baseURLString": "http://192.168.1.10:8096",
            "authKind": "apiKey",
            "username": "",
            "userId": "u1",
            "selectedLibraryIDs": ["lib1"]
        }
        """
        let decodedLegacy = try JSONDecoder().decode(JellyfinServerConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.serverKind, .jellyfin)

        let embyServer = JellyfinServerConfig(
            id: "emby-1",
            displayName: "My Emby",
            baseURLString: "http://192.168.1.20:8096/emby",
            serverKind: .emby,
            authKind: .login,
            username: "alice",
            userId: "emby-u1"
        )
        let encoded = try JSONEncoder().encode(embyServer)
        let decodedEmby = try JSONDecoder().decode(JellyfinServerConfig.self, from: encoded)
        XCTAssertEqual(decodedEmby.serverKind, .emby)
        XCTAssertEqual(decodedEmby.authKind, .login)
        XCTAssertEqual(IntegrationLogo.emby.assetName, "integration_emby")
        XCTAssertEqual(JellyfinServerKind.emby.addonID, "local.emby")
    }

    func testItemsNormalizeNumericPrefixedAndUppercaseImdbProviderIds() async throws {
        JellyfinMockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = """
            {
                "Items": [
                    {
                        "Id": "1",
                        "Name": "Breaking Bad",
                        "Type": "Series",
                        "ProviderIds": { "Imdb": "0903747", "Tmdb": "1396" }
                    },
                    {
                        "Id": "2",
                        "Name": "The Matrix",
                        "Type": "Movie",
                        "ProviderIds": { "imdb": "imdb://tt0133093", "tmdb": "603" }
                    },
                    {
                        "Id": "3",
                        "Name": "Inception",
                        "Type": "Movie",
                        "ProviderIds": { "Imdb": "TT1375666" }
                    },
                    {
                        "Id": "4",
                        "Name": "Home Video",
                        "Type": "Movie",
                        "ProviderIds": { "Imdb": "not-an-imdb-id" }
                    }
                ],
                "TotalRecordCount": 4,
                "StartIndex": 0
            }
            """
            return (response, Data(json.utf8))
        }

        let client = JellyfinClient(baseURL: baseURL, accessToken: "secret", session: session)
        let items = try await client.items(userId: "u1", libraryId: "lib1")

        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items[0].imdbId, "tt0903747")
        XCTAssertEqual(items[0].tmdbId, 1396)
        XCTAssertEqual(items[1].imdbId, "tt0133093")
        XCTAssertEqual(items[1].tmdbId, 603)
        XCTAssertEqual(items[2].imdbId, "tt1375666")
        XCTAssertNil(items[3].imdbId)
    }
}
