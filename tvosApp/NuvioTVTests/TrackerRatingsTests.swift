import Foundation
import XCTest
@testable import NuvioTV

private final class TrackerRatingsURLProtocolStub: URLProtocol {
    typealias Response = (status: Int, headers: [String: String], body: Data)

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var handler: ((URLRequest) -> Response)?
        var requests: [URLRequest] = []
    }

    private static let state = State()

    static func install(_ handler: @escaping (URLRequest) -> Response) {
        state.lock.lock()
        state.handler = handler
        state.requests = []
        state.lock.unlock()
    }

    static func capturedRequests() -> [URLRequest] {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.requests
    }

    static func reset() {
        state.lock.lock()
        state.handler = nil
        state.requests = []
        state.lock.unlock()
    }

    private static func normalized(_ request: URLRequest) -> URLRequest {
        var copy = request
        if copy.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = buffer.withUnsafeMutableBufferPointer { stream.read($0.baseAddress!, maxLength: $0.count) }
                guard count > 0 else { break }
                data.append(buffer, count: count)
            }
            copy.httpBodyStream = nil
            copy.httpBody = data
        }
        return copy
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let normalizedRequest = Self.normalized(request)
        Self.state.lock.lock()
        let handler = Self.state.handler
        Self.state.requests.append(normalizedRequest)
        Self.state.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let result = handler(normalizedRequest)
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url,
                statusCode: result.status,
                httpVersion: "HTTP/1.1",
                headerFields: result.headers
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: result.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class TrackerRatingsTests: XCTestCase {
    private var profileID = ""
    private var suiteName = ""
    private var store: UserDefaults!
    private var previousSettingsProfileID: String?
    private var previousSettingsProfileIsPrimary = false
    private var previousWatchedProfileID: String?

    override func setUp() {
        super.setUp()
        previousSettingsProfileID = ProfileSettings.activeProfileID
        previousSettingsProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        previousWatchedProfileID = WatchedStore.activeProfileId
        profileID = "tracker-ratings-\(UUID().uuidString)"
        suiteName = "nuvio.tv.profile.settings.\(profileID)"
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        WatchedStore.eraseProfile(profileID)
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        WatchedStore.setActiveProfile(profileID)
        store = ProfileSettings.current
        TrackerRatingsURLProtocolStub.reset()
        TraktRatingsService.invalidate(store: store)
        SimklRatingsService.invalidate(store: store, profileScope: profileID)
        WeTrakrRatingsService.invalidate(store: store, profileScope: profileID)
    }

    override func tearDown() {
        TrackerRatingsURLProtocolStub.reset()
        TraktRatingsService.invalidate(store: store)
        SimklRatingsService.invalidate(store: store, profileScope: profileID)
        WeTrakrRatingsService.invalidate(store: store, profileScope: profileID)
        TraktKeychainStorage.shared.removeSession(for: profileID)
        WatchedStore.eraseProfile(profileID)
        if let previousWatchedProfileID {
            WatchedStore.setActiveProfile(previousWatchedProfileID)
        } else {
            WatchedStore.setActiveProfile(nil)
        }
        if let previousSettingsProfileID {
            ProfileSettings.setActiveProfile(previousSettingsProfileID, isPrimary: previousSettingsProfileIsPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TrackerRatingsURLProtocolStub.self]
        return URLSession(configuration: config)
    }

    private func makeMeta(
        id: String = "tt0816692",
        name: String = "Interstellar",
        type: String = "movie",
        imdbId: String? = "tt0816692",
        tmdbId: Int? = 157336
    ) -> NuvioMeta {
        NuvioMeta(
            id: id,
            name: name,
            imdbId: imdbId,
            tmdbId: tmdbId,
            type: type
        )
    }

    // MARK: - Availability & UI Formatting

    func testAvailabilityIncludesOnlyLoggedInEligibleTrackers() {
        let none = TrackerRatingAvailabilityInput(
            isTraktLoggedIn: false, canRateTrakt: true,
            isSimklLoggedIn: false, canRateSimkl: true,
            isMdbListLoggedIn: false, canRateMdbList: true,
            isWeTrakrLoggedIn: false, canRateWeTrakr: true,
            isAniListLoggedIn: false, aniListEntryID: 1,
            isMALLoggedIn: false, malID: 2,
            isKitsuLoggedIn: false, kitsuID: 3
        )
        XCTAssertTrue(none.availableTrackers.isEmpty)

        let filmWithAllAnimeLoggedIn = TrackerRatingAvailabilityInput(
            isTraktLoggedIn: true, canRateTrakt: true,
            isSimklLoggedIn: true, canRateSimkl: true,
            isMdbListLoggedIn: true, canRateMdbList: true,
            isWeTrakrLoggedIn: true, canRateWeTrakr: true,
            isAniListLoggedIn: true, aniListEntryID: nil,
            isMALLoggedIn: true, malID: 0,
            isKitsuLoggedIn: true, kitsuID: nil
        )
        XCTAssertEqual(filmWithAllAnimeLoggedIn.availableTrackers, [.trakt, .simkl, .mdblist, .wetrakr])

        let animeAllLoggedIn = TrackerRatingAvailabilityInput(
            isTraktLoggedIn: true, canRateTrakt: true,
            isSimklLoggedIn: true, canRateSimkl: true,
            isMdbListLoggedIn: false, canRateMdbList: true,
            isWeTrakrLoggedIn: false, canRateWeTrakr: false,
            isAniListLoggedIn: true, aniListEntryID: 16498,
            isMALLoggedIn: true, malID: 16498,
            isKitsuLoggedIn: true, kitsuID: 7442
        )
        XCTAssertEqual(animeAllLoggedIn.availableTrackers, [.trakt, .simkl, .anilist, .mal, .kitsu])
    }

    func testButtonTitleAndRowFormatting() {
        XCTAssertEqual(TrackerRatingsService.buttonTitle(for: [.trakt, .simkl], ratings: [:]), "Rate")
        XCTAssertEqual(TrackerRatingsService.buttonTitle(for: [.trakt, .simkl], ratings: [.trakt: 8]), "8/10")
        XCTAssertEqual(TrackerRatingsService.buttonTitle(for: [.trakt, .simkl], ratings: [.trakt: 8, .simkl: 8]), "8/10")
        XCTAssertEqual(TrackerRatingsService.buttonTitle(for: [.trakt, .simkl], ratings: [.trakt: 8, .simkl: 9]), "2 Rated")

        XCTAssertEqual(TrackerRatingsService.trackerRowLabel(for: .trakt, rating: nil), "Trakt")
        XCTAssertEqual(TrackerRatingsService.trackerRowLabel(for: .trakt, rating: 9), "Trakt · 9/10")
        XCTAssertEqual(TrackerRatingsService.scaledScore(fromAniList: 0), nil)
        XCTAssertEqual(TrackerRatingsService.scaledScore(fromAniList: 80), 8)
        XCTAssertEqual(TrackerRatingsService.scaledScore(fromAniList: 85), 9)
    }

    // MARK: - Trakt

    func testTraktFetchSetAndRemoveRating() async throws {
        store.set("trakt-client-id", forKey: SettingsKey.traktClientID)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "trakt-token",
                tokenType: "Bearer",
                expiresIn: 7200,
                refreshToken: "trakt-refresh",
                createdAt: Int(Date().timeIntervalSince1970)
            ),
            clientID: "trakt-client-id",
            store: store
        )

        TrackerRatingsURLProtocolStub.install { request in
            switch request.url?.path {
            case "/sync/ratings/movies":
                let json = #"[{"rating":9,"movie":{"ids":{"trakt":15694,"imdb":"tt0816692","tmdb":157336}}}]"#
                return (200, [:], Data(json.utf8))
            case "/sync/ratings":
                let json = #"{"added":{"movies":0,"shows":0},"updated":{"movies":1,"shows":0},"existing":{"movies":0,"shows":0},"not_found":{"movies":[],"shows":[]}}"#
                return (201, [:], Data(json.utf8))
            case "/sync/ratings/remove":
                let json = #"{"deleted":{"movies":1,"shows":0},"not_found":{"movies":[],"shows":[]}}"#
                return (200, [:], Data(json.utf8))
            default:
                return (404, [:], Data())
            }
        }

        let meta = makeMeta()
        let session = stubSession()

        let rating = await TraktRatingsService.fetchRating(for: meta, store: store, session: session)
        XCTAssertEqual(rating, 9)

        let updated = await TraktRatingsService.setRating(meta, rating: 10, store: store, session: session)
        XCTAssertTrue(updated)
        let afterSet = await TraktRatingsService.fetchRating(for: meta, store: store, session: session)
        XCTAssertEqual(afterSet, 10)

        let removed = await TraktRatingsService.setRating(meta, rating: nil, store: store, session: session)
        XCTAssertTrue(removed)
        let afterRemove = await TraktRatingsService.fetchRating(for: meta, store: store, session: session)
        XCTAssertNil(afterRemove)

        let requests = TrackerRatingsURLProtocolStub.capturedRequests()
        XCTAssertEqual(requests.map { $0.url?.path }, ["/sync/ratings/movies", "/sync/ratings", "/sync/ratings/remove"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(requests[1].httpBody)) as? [String: Any])
        let movies = try XCTUnwrap(body["movies"] as? [[String: Any]])
        XCTAssertEqual(movies.first?["rating"] as? Int, 10)
    }

    func testTraktCanRateRejectsEpisodes() {
        XCTAssertTrue(TraktRatingsService.canRate(makeMeta(id: "tmdb:157336", imdbId: nil, tmdbId: 157336)))
        XCTAssertFalse(TraktRatingsService.canRate(makeMeta(id: "tt0816692", type: "episode")))
        XCTAssertFalse(TraktRatingsService.canRate(makeMeta(id: "custom:abc", imdbId: nil, tmdbId: nil)))
    }

    // MARK: - Simkl

    func testSimklParsesArrayAndObjectFormatsAndWritesRatings() async throws {
        let arrayJSON = Data(#"[{"type":"show","user_rating":8,"show":{"ids":{"simkl":1,"imdb":"tt0903747","tvdb":"81189"}}}]"#.utf8)
        let parsedArray = SimklRatingsService.parseRatings(from: arrayJSON)
        XCTAssertEqual(parsedArray.count, 1)
        XCTAssertEqual(parsedArray.first?.rating, 8)
        XCTAssertEqual(parsedArray.first?.ids.imdb, "tt0903747")

        let objectJSON = Data(#"{"movies":[{"rating":7,"movie":{"ids":{"simkl":2,"tmdb":550}}}]}"#.utf8)
        let parsedObject = SimklRatingsService.parseRatings(from: objectJSON)
        XCTAssertEqual(parsedObject.count, 1)
        XCTAssertEqual(parsedObject.first?.rating, 7)
        XCTAssertEqual(parsedObject.first?.ids.tmdb, 550)

        store.set("simkl-client-id", forKey: SettingsKey.simklClientID)
        let tokenStorage = SimklMemoryTokenStorage()
        XCTAssertTrue(SimklAuthStore.saveToken(
            "simkl-token",
            clientID: "simkl-client-id",
            profileScope: profileID,
            store: store,
            tokenStorage: tokenStorage
        ))

        TrackerRatingsURLProtocolStub.install { request in
            switch request.url?.path {
            case "/sync/ratings/shows":
                return (200, [:], arrayJSON)
            case "/sync/ratings/anime":
                return (204, [:], Data())
            case "/sync/ratings", "/sync/ratings/remove":
                return (200, [:], Data(#"{"not_found":{"movies":[],"shows":[]}}"#.utf8))
            default:
                return (404, [:], Data())
            }
        }

        let client = SimklAPIClient(session: stubSession())
        let showMeta = makeMeta(id: "tt0903747", name: "Breaking Bad", type: "series", imdbId: "tt0903747", tmdbId: 1396)

        let rating = await SimklRatingsService.fetchRating(
            for: showMeta,
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileID
        )
        XCTAssertEqual(rating, 8)

        let setSuccess = await SimklRatingsService.setRating(
            showMeta,
            rating: 10,
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileID
        )
        XCTAssertTrue(setSuccess)
        let simklAfterSet = await SimklRatingsService.fetchRating(
            for: showMeta,
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileID
        )
        XCTAssertEqual(simklAfterSet, 10)

        let removeSuccess = await SimklRatingsService.setRating(
            showMeta,
            rating: nil,
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileID
        )
        XCTAssertTrue(removeSuccess)
        let simklAfterRemove = await SimklRatingsService.fetchRating(
            for: showMeta,
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileID
        )
        XCTAssertNil(simklAfterRemove)
    }

    // MARK: - WeTrakr

    func testWeTrakrPaginatedFetchSetAndRemoveRating() async throws {
        store.set("wetrakr-client-id", forKey: SettingsKey.wetrakrClientID)
        let tokenStorage = WeTrakrMemoryTokenStorage()
        XCTAssertTrue(WeTrakrAuthStore.saveToken(
            "wetrakr-token",
            refreshToken: "wetrakr-refresh",
            expiresIn: 3_600,
            clientID: "wetrakr-client-id",
            profileScope: profileID,
            store: store,
            tokenStorage: tokenStorage
        ))

        TrackerRatingsURLProtocolStub.install { request in
            switch request.url?.path {
            case "/sync/ratings/shows":
                let query = request.url?.query ?? ""
                if query.contains("page=2") {
                    let json = #"[{"id":99,"type":"show","ids":{"imdb":{"id":"tt11448214"},"tmdb":{"id":96316}},"interactions":{"user":{"rating":{"rating":9,"rated_at":"2026-12-01T00:00:00Z"}}}}]"#
                    return (200, ["X-Pagination-Page": "2", "X-Pagination-Page-Count": "2"], Data(json.utf8))
                }
                let json = #"[{"id":10,"type":"show","ids":{"imdb":"tt0000001"},"interactions":{"user":{"rating":{"rating":6}}}}]"#
                return (200, ["X-Pagination-Page": "1", "X-Pagination-Page-Count": "2"], Data(json.utf8))
            case "/sync/ratings/movies":
                return (404, [:], Data())
            case "/sync/ratings/all":
                let json = #"[{"type":"movie","id":55,"ids":{"imdb":"tt0816692","tmdb":157336},"rating":7}]"#
                return (200, [:], Data(json.utf8))
            case "/sync/ratings":
                return (200, [:], Data(#"{"added":{"shows":1},"notFound":{"movies":[],"shows":[]}}"#.utf8))
            case "/sync/ratings/remove":
                return (200, [:], Data(#"{"removed":{"shows":1},"notFound":{"movies":[],"shows":[]}}"#.utf8))
            default:
                return (404, [:], Data())
            }
        }

        let client = WeTrakrAPIClient(session: stubSession())
        let showMeta = makeMeta(id: "tt11448214", name: "Rent-a-Girlfriend", type: "series", imdbId: "tt11448214", tmdbId: 96316)

        let fetched = await WeTrakrRatingsService.fetchRating(
            for: showMeta,
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileID
        )
        XCTAssertEqual(fetched, 9)

        let movieMeta = makeMeta()
        let fallbackFetched = await WeTrakrRatingsService.fetchRating(
            for: movieMeta,
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileID
        )
        XCTAssertEqual(fallbackFetched, 7)

        let setSuccess = await WeTrakrRatingsService.setRating(
            showMeta,
            rating: 8,
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileID
        )
        XCTAssertTrue(setSuccess)
        let wetrakrAfterSet = await WeTrakrRatingsService.fetchRating(
            for: showMeta,
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileID
        )
        XCTAssertEqual(wetrakrAfterSet, 8)

        let removeSuccess = await WeTrakrRatingsService.setRating(
            showMeta,
            rating: nil,
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileID
        )
        XCTAssertTrue(removeSuccess)
        let wetrakrAfterRemove = await WeTrakrRatingsService.fetchRating(
            for: showMeta,
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileID
        )
        XCTAssertNil(wetrakrAfterRemove)

        let paths = TrackerRatingsURLProtocolStub.capturedRequests().compactMap { $0.url?.path }
        XCTAssertEqual(
            paths,
            ["/sync/ratings/shows", "/sync/ratings/shows", "/sync/ratings/movies", "/sync/ratings/all", "/sync/ratings", "/sync/ratings/remove"]
        )
        let writeRequest = try XCTUnwrap(TrackerRatingsURLProtocolStub.capturedRequests().first { $0.url?.path == "/sync/ratings" })
        let writeBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(writeRequest.httpBody)) as? [String: Any])
        let shows = try XCTUnwrap(writeBody["shows"] as? [[String: Any]])
        XCTAssertEqual(shows.first?["id"] as? Int, 99)
        XCTAssertEqual(shows.first?["rating"] as? Int, 8)
    }
}
