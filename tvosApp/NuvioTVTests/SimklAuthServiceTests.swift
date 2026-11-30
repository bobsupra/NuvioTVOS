import Foundation
import XCTest
@testable import NuvioTV

@MainActor
final class SimklAuthServiceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var tokenStorage: SimklMemoryTokenStorage!

    private final class FakeCredentialKeychain: ProviderCredentialKeychain {
        var values: [String: String] = [:]
        var failReads = false
        var failWrites = false
        var failDeletes = false
        var failedReadAccounts: Set<String> = []

        private func key(_ service: String, _ account: String) -> String { "\(service)|\(account)" }
        func read(service: String, account: String) -> ProviderCredentialKeychainRead {
            if failReads || failedReadAccounts.contains(key(service, account)) { return .failed }
            guard let value = values[key(service, account)] else { return .missing }
            return .value(value)
        }
        func write(_ value: String, service: String, account: String) -> Bool {
            guard !failWrites else { return false }
            values[key(service, account)] = value
            return true
        }
        func delete(service: String, account: String) -> Bool {
            guard !failDeletes else { return false }
            values.removeValue(forKey: key(service, account))
            return true
        }
    }

    private struct SimklWatchedProfile {
        let id: String
        let store: UserDefaults
        let previousSettingsProfileID: String?
        let previousSettingsPrimary: Bool
        let previousWatchedProfileID: String?
    }

    override func setUp() {
        super.setUp()
        ProfileSettings.clearActiveProfile()
        WatchedStore.setActiveProfile(nil)
        suiteName = "SimklAuthServiceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        // The sync caches are files keyed on the active profile scope, not on
        // this suite, so wiping the suite no longer isolates them — they would
        // otherwise leak between tests and across runs.
        SimklSyncCache.eraseAll()
        defaults.set("client-id", forKey: SettingsKey.simklClientID)
        tokenStorage = SimklMemoryTokenStorage()
    }

    override func tearDown() {
        ProfileSettings.clearActiveProfile()
        WatchedStore.setActiveProfile(nil)
        SimklURLProtocolStub.handler = nil
        defaults.removePersistentDomain(forName: suiteName)
        SimklSyncCache.eraseAll()
        defaults = nil
        suiteName = nil
        tokenStorage = nil
        super.tearDown()
    }

    func testStartPINAuthPersistsFlowAndRequiredRequestMetadata() async throws {
        SimklURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth2/device" {
                return Self.response(for: request, status: 404, json: #"{"error":"not_found"}"#)
            }
            let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
            let query: [String: String] = Dictionary(
                uniqueKeysWithValues: (components.queryItems ?? []).compactMap {
                    guard let value = $0.value else { return nil }
                    return ($0.name, value)
                }
            )

            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(components.path, "/oauth/pin")
            XCTAssertEqual(query["client_id"], "client-id")
            XCTAssertEqual(query["app-name"], SimklConfig.appName)
            XCTAssertEqual(query["app-version"], SimklConfig.appVersion)
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), SimklConfig.userAgent)
            XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Cache-Control"),
                "no-cache, no-store"
            )

            return Self.response(
                for: request,
                json: """
                {
                  "result": "OK",
                  "device_code": "DEVICE_CODE",
                  "user_code": "ABC123",
                  "verification_uri": "https://simkl.com/pin",
                  "expires_in": 900,
                  "interval": 5
                }
                """
            )
        }

        let service = makeService()
        let response = try await service.startPINAuth()
        let state = service.currentState()

        XCTAssertEqual(response.userCode, "ABC123")
        XCTAssertEqual(state.userCode, "ABC123")
        XCTAssertEqual(state.verificationURI, "https://simkl.com/pin")
        XCTAssertEqual(state.pollInterval, 5)
        XCTAssertEqual(state.credentialClientID, "client-id")
        XCTAssertTrue(state.hasActivePINFlow(in: defaults))
    }

    func testPollPendingKeepsPINFlow() async throws {
        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/oauth2/device":
                return Self.response(for: request, status: 404, json: #"{"error":"not_found"}"#)
            case "/oauth/pin":
                return Self.pinResponse(for: request)
            case "/oauth/pin/ABC123":
                return Self.response(
                    for: request,
                    json: #"{"result":"KO","message":"Authorization pending"}"#
                )
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: #"{"error":"not_found"}"#)
            }
        }

        let service = makeService()
        _ = try await service.startPINAuth()
        let result = await service.pollPINToken()

        guard case .pending = result else {
            return XCTFail("Expected pending result")
        }
        XCTAssertTrue(service.currentState().hasActivePINFlow(in: defaults))
    }

    func testApprovedPINStoresTokenAndLoadsAccount() async throws {
        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/oauth2/device":
                return Self.response(for: request, status: 404, json: #"{"error":"not_found"}"#)
            case "/oauth/pin":
                return Self.pinResponse(for: request)
            case "/oauth/pin/ABC123":
                return Self.response(
                    for: request,
                    json: #"{"result":"OK","access_token":"simkl-token"}"#
                )
            case "/users/settings":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(
                    request.value(forHTTPHeaderField: "Authorization"),
                    "Bearer simkl-token"
                )
                return Self.response(
                    for: request,
                    json: """
                    {
                      "user": {"name": "nuvio-user", "avatar": "https://example.com/avatar.jpg"},
                      "account": {"id": 42, "type": "vip"}
                    }
                    """
                )
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: #"{"error":"not_found"}"#)
            }
        }

        let service = makeService()
        _ = try await service.startPINAuth()
        let result = await service.pollPINToken()

        guard case .approved(let username) = result else {
            return XCTFail("Expected approved result")
        }
        XCTAssertEqual(username, "nuvio-user")

        let state = service.currentState()
        XCTAssertTrue(state.isAuthenticated(in: defaults))
        XCTAssertEqual(state.accessToken, "simkl-token")
        XCTAssertEqual(state.username, "nuvio-user")
        XCTAssertEqual(state.accountID, "42")
        XCTAssertEqual(state.accountPlan, "vip")
        XCTAssertNil(state.userCode)
    }

    func testFreshPINResponseWhilePollingInvalidatesOriginalFlow() async throws {
        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/oauth2/device":
                return Self.response(for: request, status: 404, json: #"{"error":"not_found"}"#)
            case "/oauth/pin":
                return Self.pinResponse(for: request)
            case "/oauth/pin/ABC123":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "result": "OK",
                      "device_code": "DEVICE_CODE",
                      "user_code": "NEW456",
                      "verification_uri": "https://simkl.com/pin",
                      "expires_in": 900,
                      "interval": 5
                    }
                    """
                )
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: #"{"error":"not_found"}"#)
            }
        }

        let service = makeService()
        _ = try await service.startPINAuth()
        let result = await service.pollPINToken()

        guard case .originalCodeGone = result else {
            return XCTFail("Expected originalCodeGone result")
        }
        XCTAssertFalse(service.currentState().hasActivePINFlow(in: defaults))
    }

    func testChangingClientIDClearsBoundToken() {
        SimklAuthStore.saveToken(
            "simkl-token",
            clientID: "client-id",
            profileScope: "profile-1",
            store: defaults,
            tokenStorage: tokenStorage
        )
        defaults.set("replacement-client", forKey: SettingsKey.simklClientID)

        let service = makeService()

        XCTAssertTrue(service.invalidateIfCredentialsChanged())
        XCTAssertNil(service.currentState().accessToken)
        XCTAssertFalse(service.currentState().isAuthenticated(in: defaults))
    }

    /// `skip_auto_watching` only does anything when the same request sets an
    /// explicit `status` on the show, which this integration never does — and it
    /// is meaningless once the body names the episodes outright. Sending it
    /// looked like it suppressed something; it never did.
    func testHistoryWriteUsesEpisodePayloadWithoutDeadQueryParam() async throws {
        authorize()
        SimklURLProtocolStub.handler = { request in
            let components = try XCTUnwrap(
                URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
            )
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(components.path, "/sync/history")
            XCTAssertNil(components.queryItems?.first { $0.name == "skip_auto_watching" })
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer simkl-token")

            let json = try Self.jsonBody(request)
            let shows = try XCTUnwrap(json["shows"] as? [[String: Any]])
            let show = try XCTUnwrap(shows.first)
            XCTAssertEqual(show["title"] as? String, "Example Show")
            let seasons = try XCTUnwrap(show["seasons"] as? [[String: Any]])
            XCTAssertEqual(seasons.first?["number"] as? Int, 2)
            let episodes = try XCTUnwrap(seasons.first?["episodes"] as? [[String: Any]])
            XCTAssertEqual(episodes.first?["number"] as? Int, 4)
            XCTAssertNotNil(episodes.first?["watched_at"] as? String)

            return Self.response(for: request, status: 201, json: "{}")
        }

        let result = await SimklHistoryService.setWatched(
            makeMeta(type: "series"),
            season: 2,
            episode: 4,
            isWatched: true,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertTrue(result)
    }

    func testPlanToWatchWriteEncodesPerItemDestination() async throws {
        authorize()
        defaults.set(
            TraktLibrarySourceMode.simkl.rawValue,
            forKey: SettingsKey.traktLibrarySourceMode
        )
        SimklURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/sync/add-to-list")
            let json = try Self.jsonBody(request)
            let movies = try XCTUnwrap(json["movies"] as? [[String: Any]])
            XCTAssertEqual(movies.first?["to"] as? String, "plantowatch")
            XCTAssertEqual(
                (movies.first?["ids"] as? [String: Any])?["imdb"] as? String,
                "tt1234567"
            )
            return Self.response(for: request, json: "{}")
        }

        let result = await SimklLibraryService.setWatchlist(
            makeMeta(type: "movie"),
            isInWatchlist: true,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertTrue(result)
    }

    func testStopScrobbleTreatsRecentlyWatchedConflictAsSuccess() async throws {
        authorize()
        defaults.set(
            TraktWatchProgressSource.simkl.rawValue,
            forKey: SettingsKey.traktWatchProgressSource
        )
        SimklURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/scrobble/stop")
            let json = try Self.jsonBody(request)
            XCTAssertEqual(json["progress"] as? Double, 90)
            let movie = try XCTUnwrap(json["movie"] as? [String: Any])
            XCTAssertEqual(movie["title"] as? String, "Example Movie")
            XCTAssertNil(json["show"])
            return Self.response(
                for: request,
                status: 409,
                json: #"{"error":"already_watched"}"#
            )
        }

        let result = await SimklProgressService.reportPlayback(
            meta: makeMeta(type: "movie"),
            position: 90,
            duration: 100,
            season: nil,
            episode: nil,
            action: .stop,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertTrue(result)
    }

    func testHistoryTransferGroupsEpisodesAndReachesOneHundredPercent() async throws {
        authorize()
        SimklURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/sync/history")
            let components = try XCTUnwrap(
                URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
            )
            XCTAssertNil(components.queryItems?.first { $0.name == "skip_auto_watching" })

            let json = try Self.jsonBody(request)
            XCTAssertEqual((json["movies"] as? [[String: Any]])?.count, 1)
            let shows = try XCTUnwrap(json["shows"] as? [[String: Any]])
            XCTAssertEqual(shows.count, 1)
            let seasons = try XCTUnwrap(shows.first?["seasons"] as? [[String: Any]])
            XCTAssertEqual(seasons.count, 1)
            let episodes = try XCTUnwrap(seasons.first?["episodes"] as? [[String: Any]])
            XCTAssertEqual(episodes.compactMap { $0["number"] as? Int }.sorted(), [1, 2])
            return Self.response(for: request, json: "{}")
        }

        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let show = makeMeta(type: "series")
        let items = [
            WatchedStoreItem(meta: makeMeta(type: "movie"), watchedAt: timestamp),
            WatchedStoreItem(meta: show, watchedAt: timestamp, season: 1, episode: 1),
            WatchedStoreItem(meta: show, watchedAt: timestamp, season: 1, episode: 2)
        ]
        let progress = SimklIntegerRecorder()

        let result = await SimklHistoryTransferService.transfer(
            items,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        ) { value in
            await progress.append(value)
        }
        let recordedProgress = await progress.values()

        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.transferred, 3)
        XCTAssertEqual(recordedProgress.first, 1)
        XCTAssertEqual(recordedProgress.last, 100)
    }

    func testLibraryTransferAddsMoviesAndShowsToPlanToWatchAndReachesOneHundredPercent() async throws {
        authorize()
        SimklURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/sync/add-to-list")

            let json = try Self.jsonBody(request)
            let movies = try XCTUnwrap(json["movies"] as? [[String: Any]])
            let shows = try XCTUnwrap(json["shows"] as? [[String: Any]])
            XCTAssertEqual(movies.count, 1)
            XCTAssertEqual(shows.count, 1)
            XCTAssertEqual(movies.first?["to"] as? String, "plantowatch")
            XCTAssertEqual(shows.first?["to"] as? String, "plantowatch")
            return Self.response(for: request, status: 201, json: "{}")
        }

        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let items = [
            LibraryStoreItem(meta: makeMeta(type: "movie"), addedAt: timestamp),
            LibraryStoreItem(meta: makeMeta(type: "series"), addedAt: timestamp)
        ]
        let progress = SimklIntegerRecorder()

        let result = await SimklLibraryTransferService.transfer(
            items,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        ) { value in
            await progress.append(value)
        }
        let recordedProgress = await progress.values()

        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.transferred, 2)
        XCTAssertEqual(recordedProgress.first, 1)
        XCTAssertEqual(recordedProgress.last, 100)
    }

    func testProgressTransferPausesMoviesAndEpisodesAndReachesOneHundredPercent() async throws {
        authorize()
        // A successful transfer calls through to `recordLocalPlayback`, which
        // writes a genuine resume row to the file-backed progress stores keyed
        // by the *active* profile — no `store:` parameter reaches it. Unscoped,
        // this test's fake "Example Show S2E4" lands in a real install's
        // Continue Watching row and stays there.
        let profileId = "progress-transfer-tests"
        ContinueWatchingStore.setActiveProfile(profileId)
        WatchedStore.setActiveProfile(profileId)
        defer {
            ContinueWatchingStore.eraseProfile(profileId)
            WatchedStore.eraseProfile(profileId)
        }

        let submittedTitlesLock = NSLock()
        var submittedTitles: [String] = []
        SimklURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/scrobble/pause")

            let json = try Self.jsonBody(request)
            XCTAssertEqual(json["progress"] as? Double, 25)
            if let show = json["show"] as? [String: Any] {
                XCTAssertEqual(show["title"] as? String, "Example Show")
                submittedTitlesLock.withLock {
                    submittedTitles.append("Example Show")
                }
                let episode = try XCTUnwrap(json["episode"] as? [String: Any])
                XCTAssertEqual(episode["season"] as? Int, 2)
                XCTAssertEqual(episode["number"] as? Int, 4)
            } else {
                let movie = try XCTUnwrap(json["movie"] as? [String: Any])
                XCTAssertEqual(movie["title"] as? String, "Example Movie")
                submittedTitlesLock.withLock {
                    submittedTitles.append("Example Movie")
                }
            }
            return Self.response(for: request, status: 201, json: "{}")
        }

        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let items = [
            ContinueWatchingItem(
                meta: makeMeta(type: "series"),
                streamUrl: "",
                position: 50,
                duration: 200,
                lastWatchedAt: timestamp.addingTimeInterval(60),
                season: 2,
                episode: 4
            ),
            ContinueWatchingItem(
                meta: makeMeta(type: "movie"),
                streamUrl: "",
                position: 25,
                duration: 100,
                lastWatchedAt: timestamp
            )
        ]
        let progress = SimklIntegerRecorder()

        let result = await SimklProgressTransferService.transfer(
            items,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        ) { value in
            await progress.append(value)
        }
        let recordedProgress = await progress.values()

        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.transferred, 2)
        let recordedTitles = submittedTitlesLock.withLock { submittedTitles }
        XCTAssertEqual(recordedTitles, ["Example Movie", "Example Show"])
        XCTAssertEqual(recordedProgress.first, 1)
        XCTAssertEqual(recordedProgress.last, 100)

        let simklItem = await TraktProgressService.currentContinueWatchingItem(
            for: makeMeta(type: "movie"),
            source: .simkl
        )
        let traktItem = await TraktProgressService.currentContinueWatchingItem(
            for: makeMeta(type: "movie"),
            source: .trakt
        )
        XCTAssertNotNil(simklItem)
        XCTAssertNil(traktItem)
    }

    func testNuvioSyncDoesNotRouteWatchedHistoryIntoConnectedTrackers() {
        XCTAssertFalse(
            RemoteTrackingState.routesWatchedHistory(
                to: .trakt,
                selectedSource: .nuvioSync
            )
        )
        XCTAssertFalse(
            RemoteTrackingState.routesWatchedHistory(
                to: .simkl,
                selectedSource: .nuvioSync
            )
        )
        XCTAssertTrue(
            RemoteTrackingState.routesWatchedHistory(
                to: .trakt,
                selectedSource: .trakt
            )
        )
        XCTAssertTrue(
            RemoteTrackingState.routesWatchedHistory(
                to: .simkl,
                selectedSource: .simkl
            )
        )
    }

    func testTraktPausedPlaybackIsPrioritizedAheadOfGeneratedNextUp() {
        let olderPause = Date(timeIntervalSince1970: 1_700_000_000)
        let newerNextUp = olderPause.addingTimeInterval(3_600)

        XCTAssertTrue(
            TraktProgressService.ordersBefore(
                isUpNext: false,
                updatedAt: olderPause,
                otherIsUpNext: true,
                otherUpdatedAt: newerNextUp
            )
        )
        XCTAssertFalse(
            TraktProgressService.ordersBefore(
                isUpNext: true,
                updatedAt: newerNextUp,
                otherIsUpNext: false,
                otherUpdatedAt: olderPause
            )
        )
    }

    func testFetchUserStatsCachesMoviesShowsEpisodesAndHours() async throws {
        authorize()
        SimklAuthStore.saveUser(
            username: "nuvio-user",
            accountID: "42",
            accountPlan: "vip",
            avatarURL: nil,
            store: defaults
        )
        SimklURLProtocolStub.handler = { request in
            // Simkl serves this read as POST with no body, same as
            // /users/settings; a GET does not answer.
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/users/42/stats")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer simkl-token")
            return Self.response(
                for: request,
                json: """
                {
                  "total_mins": 600,
                  "movies": {
                    "completed": {"count": 4, "watched_episodes_count": 0}
                  },
                  "tv": {
                    "watching": {"count": 2, "watched_episodes_count": 10},
                    "hold": {"count": 1, "watched_episodes_count": 2},
                    "completed": {"count": 1, "watched_episodes_count": 20}
                  },
                  "anime": {
                    "completed": {"count": 1, "watched_episodes_count": 5}
                  }
                }
                """
            )
        }

        let stats = await makeService().fetchUserStats()

        XCTAssertEqual(stats?.moviesWatched, 4)
        XCTAssertEqual(stats?.showsWatched, 5)
        XCTAssertEqual(stats?.episodesWatched, 37)
        XCTAssertEqual(stats?.totalWatchedHours, 10)
        XCTAssertEqual(SimklAuthStore.cachedStats(in: defaults), stats)
    }

    private func makeService() -> SimklAuthService {
        SimklAuthService(
            client: makeClient(),
            store: defaults,
            profileScope: "profile-1",
            tokenStorage: tokenStorage
        )
    }

    private func makeClient() -> SimklAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SimklURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        return SimklAPIClient(session: session)
    }

    /// Connecting Simkl must be enough to make scrobbling happen. Every Simkl
    /// write is gated on the watch progress source, so when the default named a
    /// provider the user had not connected, nothing was ever sent.
    func testConnectingSimklSelectsItAsTheWatchProgressSource() {
        XCTAssertNil(defaults.string(forKey: SettingsKey.traktWatchProgressSource))

        TraktSettingsStore.selectWatchProgressSourceOnConnect(.simkl, in: defaults)

        XCTAssertEqual(TraktSettingsStore.watchProgressSource(in: defaults), .simkl)
    }

    func testConnectDoesNotOverrideAnExplicitUserChoice() {
        TraktSettingsStore.markWatchProgressSourceChosenByUser(in: defaults)
        defaults.set(
            TraktWatchProgressSource.nuvioSync.rawValue,
            forKey: SettingsKey.traktWatchProgressSource
        )

        TraktSettingsStore.selectWatchProgressSourceOnConnect(.simkl, in: defaults)

        XCTAssertEqual(TraktSettingsStore.watchProgressSource(in: defaults), .nuvioSync)
    }

    /// The default changed from `.trakt` to `.nuvioSync`; an existing Trakt user
    /// who never opened the picker must not silently lose scrobbling.
    func testMigrationKeepsSimklForAConnectedSimklAccount() {
        authorize()

        TraktSettingsStore.migrateWatchProgressSourceIfNeeded(
            in: defaults,
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertEqual(TraktSettingsStore.watchProgressSource(in: defaults), .simkl)
    }

    func testMigrationFallsBackToNuvioSyncWithNoTrackerConnected() {
        TraktSettingsStore.migrateWatchProgressSourceIfNeeded(in: defaults)

        XCTAssertEqual(TraktSettingsStore.watchProgressSource(in: defaults), .nuvioSync)
    }

    func testMigrationLeavesAnExistingStoredSourceAlone() {
        defaults.set(
            TraktWatchProgressSource.trakt.rawValue,
            forKey: SettingsKey.traktWatchProgressSource
        )

        TraktSettingsStore.migrateWatchProgressSourceIfNeeded(in: defaults)

        XCTAssertEqual(TraktSettingsStore.watchProgressSource(in: defaults), .trakt)
    }

    /// The Continue Watching list is cached against Simkl's account watermark,
    /// which lags a scrobble we just sent. Leaving the watermark in place served
    /// the pre-session list back to Home, so closing the player mid-episode made
    /// the show disappear.
    func testSuccessfulScrobbleInvalidatesThePlaybackCache() async throws {
        authorize()
        defaults.set(
            TraktWatchProgressSource.simkl.rawValue,
            forKey: SettingsKey.traktWatchProgressSource
        )
        SimklSyncCache.savePlaybacks([], watermark: "stale-watermark", store: defaults)
        XCTAssertEqual(SimklSyncCache.playbackWatermark(in: defaults), "stale-watermark")

        SimklURLProtocolStub.handler = { request in
            Self.response(for: request, status: 201, json: "{}")
        }

        let result = await SimklProgressService.reportPlayback(
            meta: makeMeta(type: "movie"),
            position: 600,
            duration: 3_000,
            season: nil,
            episode: nil,
            action: .pause,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertTrue(result)
        XCTAssertNil(
            SimklSyncCache.playbackWatermark(in: defaults),
            "the next read must re-fetch sync/playback instead of trusting the cache"
        )
    }

    /// A rejected scrobble leaves the account unchanged, so the cache is still
    /// valid — dropping it there would just cost a needless round trip.
    func testFailedScrobbleLeavesThePlaybackCacheAlone() async throws {
        authorize()
        defaults.set(
            TraktWatchProgressSource.simkl.rawValue,
            forKey: SettingsKey.traktWatchProgressSource
        )
        SimklSyncCache.savePlaybacks([], watermark: "stale-watermark", store: defaults)

        SimklURLProtocolStub.handler = { request in
            Self.response(for: request, status: 500, json: #"{"error":"boom"}"#)
        }

        let result = await SimklProgressService.reportPlayback(
            meta: makeMeta(type: "movie"),
            position: 600,
            duration: 3_000,
            season: nil,
            episode: nil,
            action: .pause,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertFalse(result)
        XCTAssertEqual(SimklSyncCache.playbackWatermark(in: defaults), "stale-watermark")
    }

    /// Simkl answers 201 on `/sync/history` even when it resolved nothing,
    /// listing the rejects under `not_found`. Trusting the status code made the
    /// transfer report "Transferred all N" while the account stayed empty.
    func testTransferDoesNotCountItemsSimklPutInNotFound() async throws {
        authorize()
        WatchedStore.setActiveProfile("transfer-tests")
        defer { WatchedStore.eraseProfile("transfer-tests") }
        WatchedStore.markWatched(makeMeta(type: "movie"))

        SimklURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/sync/history")
            return Self.response(
                for: request,
                status: 201,
                json: #"{"added":{"movies":0},"not_found":{"movies":[{"ids":{"imdb":"tt1234567"}}]}}"#
            )
        }

        let result = await SimklHistoryTransferService.transfer(
            WatchedStore.items(),
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1",
            progress: { _ in }
        )

        XCTAssertEqual(result.total, 1)
        XCTAssertEqual(result.transferred, 0, "a not_found item has not been transferred")
        XCTAssertFalse(result.isComplete)
    }

    func testTransferCountsItemsSimklAccepted() async throws {
        authorize()
        WatchedStore.setActiveProfile("transfer-tests")
        defer { WatchedStore.eraseProfile("transfer-tests") }
        WatchedStore.markWatched(makeMeta(type: "movie"))

        SimklURLProtocolStub.handler = { request in
            Self.response(
                for: request,
                status: 201,
                json: #"{"added":{"movies":1},"not_found":{"movies":[],"shows":[]}}"#
            )
        }

        let result = await SimklHistoryTransferService.transfer(
            WatchedStore.items(),
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1",
            progress: { _ in }
        )

        XCTAssertEqual(result.transferred, 1)
        XCTAssertTrue(result.isComplete)
    }

    /// Simkl matches on anime id spaces too, so a `kitsu:`-only title must be
    /// syncable rather than silently skipped — and it has to travel under the
    /// scrobble body's `anime` key, the only container whose schema carries
    /// `kitsu` / `mal` / `anidb` / `anilist`. Under `show` those ids ride along
    /// as properties the matcher never reads, so nothing resolves.
    func testAnimeOnlyIdentifiersAreSentToSimkl() async throws {
        authorize()
        defaults.set(
            TraktWatchProgressSource.simkl.rawValue,
            forKey: SettingsKey.traktWatchProgressSource
        )
        var seenIDs: [String: Any]?
        SimklURLProtocolStub.handler = { request in
            let json = try Self.jsonBody(request)
            XCTAssertNil(json["show"], "anime-only ids must not be sent under `show`")
            let anime = try XCTUnwrap(json["anime"] as? [String: Any])
            XCTAssertNotNil(json["episode"], "`anime` is only valid paired with an episode")
            seenIDs = anime["ids"] as? [String: Any]
            return Self.response(for: request, status: 201, json: "{}")
        }

        let kitsuMeta = NuvioMeta(
            id: "kitsu:1376",
            name: "Example Anime",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: "series",
            year: 2026,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )

        let result = await SimklProgressService.reportPlayback(
            meta: kitsuMeta,
            position: 600,
            duration: 1_400,
            season: 1,
            episode: 3,
            action: .pause,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertTrue(result, "a kitsu id is a valid Simkl identifier - diagnostic: \(SimklProgressService.scrobbleDiagnostic)")
        XCTAssertEqual(seenIDs?["kitsu"] as? Int, 1376)
    }

    /// Some add-ons put their own prefix in front of the IMDb id ("cotonet:tt16418808").
    /// Read only from the start of the id, it was missed, and the scrobble was skipped.
    func testIMDbIDAfterAnAddonPrefixIsSentToSimkl() async throws {
        authorize()
        defaults.set(
            TraktWatchProgressSource.simkl.rawValue,
            forKey: SettingsKey.traktWatchProgressSource
        )
        var seenIDs: [String: Any]?
        SimklURLProtocolStub.handler = { request in
            let json = try Self.jsonBody(request)
            let show = try XCTUnwrap(json["show"] as? [String: Any])
            seenIDs = show["ids"] as? [String: Any]
            return Self.response(for: request, status: 201, json: "{}")
        }

        let result = await SimklProgressService.reportPlayback(
            meta: NuvioMeta(id: "cotonet:tt16418808", name: "Example Show", type: "series", year: 2026),
            position: 600,
            duration: 1_400,
            season: 1,
            episode: 3,
            action: .pause,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertTrue(result, "diagnostic: \(SimklProgressService.scrobbleDiagnostic)")
        XCTAssertEqual(seenIDs?["imdb"] as? String, "tt16418808")
    }

    /// Simkl accepts at most two decimals on `progress`.
    func testScrobbleRoundsProgressToTwoDecimals() async throws {
        authorize()
        defaults.set(
            TraktWatchProgressSource.simkl.rawValue,
            forKey: SettingsKey.traktWatchProgressSource
        )
        SimklURLProtocolStub.handler = { request in
            let json = try Self.jsonBody(request)
            let progress = try XCTUnwrap(json["progress"] as? Double)
            XCTAssertEqual(progress, 33.33, accuracy: 0.0001)
            return Self.response(for: request, status: 201, json: "{}")
        }

        let result = await SimklProgressService.reportPlayback(
            meta: makeMeta(type: "movie"),
            position: 1_000,
            duration: 3_000,
            season: nil,
            episode: nil,
            action: .start,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertTrue(result)
    }

    /// A show sent to `/sync/history/remove` with no `seasons` means "delete
    /// this title from the library entirely" — every episode plus the watchlist
    /// row. Un-ticking the whole-title mark locally does not mean that, so the
    /// removal has to name the seasons Simkl actually holds episodes in.
    func testWholeSeriesUnwatchScopesToSeasonsInsteadOfWipingTheLibraryEntry() async throws {
        authorize()
        SimklSyncCache.saveHistory(
            [
                SimklHistoryRecord(
                    key: "series:imdb:tt1234567",
                    items: [
                        WatchedStoreItem(
                            meta: makeMeta(type: "series"),
                            watchedAt: Date(timeIntervalSince1970: 1_700_000_000),
                            season: 1,
                            episode: 1
                        ),
                        WatchedStoreItem(
                            meta: makeMeta(type: "series"),
                            watchedAt: Date(timeIntervalSince1970: 1_700_000_000),
                            season: 2,
                            episode: 5
                        )
                    ]
                )
            ],
            watermark: nil,
            activities: nil,
            store: defaults
        )

        SimklURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/sync/history/remove")
            let json = try Self.jsonBody(request)
            let show = try XCTUnwrap((json["shows"] as? [[String: Any]])?.first)
            let seasons = try XCTUnwrap(show["seasons"] as? [[String: Any]])
            XCTAssertEqual(seasons.compactMap { $0["number"] as? Int }.sorted(), [1, 2])
            // Omitted, not empty: a season without `episodes` means "all of
            // them", while `[]` is not the same instruction.
            XCTAssertNil(seasons.first?["episodes"])
            return Self.response(for: request, status: 201, json: "{}")
        }

        let result = await SimklHistoryService.setWatched(
            makeMeta(type: "series"),
            isWatched: false,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertTrue(result)
    }

    /// `/sync/history` reports unmatched episodes in their own `not_found`
    /// array, and a show that resolved fine never appears under
    /// `not_found.shows`. Reading only movies and shows counted those episodes
    /// as transferred and reported a clean run over an account that got nothing.
    func testTransferCountsEpisodesSimklPutInNotFound() async throws {
        authorize()
        WatchedStore.setActiveProfile("not-found-episode-tests")
        defer { WatchedStore.eraseProfile("not-found-episode-tests") }
        WatchedStore.markWatched(makeMeta(type: "series"), season: 1, episode: 1)

        SimklURLProtocolStub.handler = { request in
            Self.response(
                for: request,
                status: 201,
                json: """
                {
                  "added": {"movies": 0, "shows": 0, "episodes": 0},
                  "not_found": {
                    "movies": [],
                    "shows": [],
                    "episodes": [{"ids": {"imdb": "tt1234567"}, "season": 1, "number": 1}]
                  }
                }
                """
            )
        }

        let result = await SimklHistoryTransferService.transfer(
            WatchedStore.items(),
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1",
            progress: { _ in }
        )

        XCTAssertEqual(result.total, 1)
        XCTAssertEqual(result.transferred, 0)
        XCTAssertFalse(result.isComplete)
    }

    /// `/sync/all-items` nests the title under `movie` / `show` while keeping
    /// watch state at the top level. Decoding `title` / `year` / `ids` flat
    /// returns nil for every row, which collapses everything to the identity
    /// `title::0` with no resolvable content id — the whole read path goes
    /// silently empty, so nothing marked watched on simkl.com ever arrives.
    func testAllItemsRowsDecodeTheNestedWireShape() throws {
        let json = """
        {
          "movies": [
            {
              "added_to_watchlist_at": "2026-05-14T06:49:56Z",
              "last_watched_at": "2026-07-25T18:00:00Z",
              "status": "completed",
              "movie": {
                "title": "Pulp Fiction",
                "year": 1994,
                "ids": {"simkl": 54130, "imdb": "tt0110912"}
              }
            }
          ],
          "shows": [
            {
              "added_to_watchlist_at": "2018-02-24T23:55:13Z",
              "last_watched_at": "2026-05-15T00:32:21Z",
              "status": "watching",
              "show": {
                "title": "The Walking Dead",
                "year": 2010,
                "ids": {"simkl": 2090, "imdb": "tt1520211"}
              },
              "seasons": [
                {"number": 1, "episodes": [{"number": 2, "watched_at": "2026-05-15T00:32:20Z"}]}
              ]
            }
          ]
        }
        """
        let response = try JSONDecoder().decode(
            SimklAllItemsResponse.self,
            from: Data(json.utf8)
        )

        let movie = try XCTUnwrap(response.movies?.first)
        XCTAssertEqual(movie.title, "Pulp Fiction")
        XCTAssertEqual(movie.year, 1994)
        XCTAssertEqual(movie.ids?.imdb, "tt0110912")
        XCTAssertEqual(movie.status, "completed")
        XCTAssertEqual(movie.lastWatchedAt, "2026-07-25T18:00:00Z")
        XCTAssertEqual(SimklAllItemsResponse.identity(movie), "simkl:54130")

        let show = try XCTUnwrap(response.shows?.first)
        XCTAssertEqual(show.title, "The Walking Dead")
        XCTAssertEqual(show.ids?.imdb, "tt1520211")
        // `seasons` is a sibling of `show`, not nested inside it.
        XCTAssertEqual(show.seasons?.first?.episodes?.first?.resolvedNumber, 2)
        XCTAssertNotEqual(SimklAllItemsResponse.identity(show), "title::0")
    }

    /// The same type is re-read from its own cache, which it writes flat.
    func testAllItemsRowSurvivesACacheRoundTrip() throws {
        let item = SimklSyncItem(
            title: "Pulp Fiction",
            year: 1994,
            ids: SimklSyncIDs(simkl: 54130, imdb: "tt0110912"),
            status: "completed",
            addedToWatchlistAt: nil,
            lastWatchedAt: "2026-07-25T18:00:00Z",
            seasons: nil
        )

        let restored = try JSONDecoder().decode(
            SimklSyncItem.self,
            from: try JSONEncoder().encode(item)
        )

        XCTAssertEqual(restored.title, "Pulp Fiction")
        XCTAssertEqual(restored.ids?.simkl, 54130)
        XCTAssertEqual(restored.lastWatchedAt, "2026-07-25T18:00:00Z")
        XCTAssertEqual(SimklAllItemsResponse.identity(restored), "simkl:54130")
    }

    /// Simkl keeps a paused row until its own 80% rule retires it, and a
    /// watched mark writes history without touching it — so the row comes back
    /// from `sync/playback` carrying the position the user just cleared. The
    /// local mark settles it, newest wins.
    func testPausedRowIsRetiredByANewerWatchedMark() throws {
        let profileId = "simkl-paused-row-tests"
        WatchedStore.setActiveProfile(profileId)
        defer { WatchedStore.eraseProfile(profileId) }
        let meta = makeMeta(type: "series")
        WatchedStore.markWatched(meta, season: 1, episode: 1)
        let watchedDates = WatchedStore.newestWatchedDatesByIdentity(WatchedStore.visibleItems())

        XCTAssertTrue(
            SimklProgressService.isRetiredByWatchedMark(
                try makePlayback(season: 1, episode: 1, pausedAt: Date().addingTimeInterval(-3_600)),
                meta: meta,
                type: "series",
                watchedDates: watchedDates
            )
        )

        // Watching it again after the mark is newer than the mark, and has to
        // survive — the same way a local resume row does.
        XCTAssertFalse(
            SimklProgressService.isRetiredByWatchedMark(
                try makePlayback(season: 1, episode: 1, pausedAt: Date().addingTimeInterval(3_600)),
                meta: meta,
                type: "series",
                watchedDates: watchedDates
            )
        )

        // A mark on one episode says nothing about another one.
        XCTAssertFalse(
            SimklProgressService.isRetiredByWatchedMark(
                try makePlayback(season: 1, episode: 2, pausedAt: Date().addingTimeInterval(-3_600)),
                meta: meta,
                type: "series",
                watchedDates: watchedDates
            )
        )
    }

    /// Removing a Continue Watching card only wrote a local dismiss record, so
    /// the paused row stayed on the account and every other Simkl client — and
    /// this one, after the dismissal expires — kept showing it.
    func testRemovingACardDeletesTheSimklPausedRow() async throws {
        let profileId = "simkl-remove-playback-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(profileId)
        let profileStore = ProfileSettings.current
        profileStore.set("client-id", forKey: SettingsKey.simklClientID)
        profileStore.set(TraktWatchProgressSource.simkl.rawValue, forKey: SettingsKey.traktWatchProgressSource)
        SimklAuthStore.saveToken(
            "simkl-token", clientID: "client-id", profileScope: profileId,
            store: profileStore, tokenStorage: tokenStorage
        )
        defer {
            ProfileSettings.clearActiveProfile()
            UserDefaults(suiteName: "nuvio.tv.profile.settings.\(profileId)")?
                .removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileId)")
        }
        SimklSyncCache.savePlaybacks(
            [try makePlayback(id: 77, season: 1, episode: 3, pausedAt: Date())],
            watermark: "watermark",
            store: profileStore
        )

        SimklURLProtocolStub.handler = { request in
            // Simkl ignores anything but a real DELETE on this path.
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.path, "/sync/playback/77")
            return Self.response(for: request, status: 204, json: "")
        }

        let removed = await SimklProgressService.removePlayback(
            for: makeCard(season: 1, episode: 3),
            store: profileStore,
            client: makeClient(),
            tokenStorage: tokenStorage
        )

        XCTAssertTrue(removed)
    }

    /// A show can be paused on more than one episode, and each is its own card.
    /// Removing one must not retire the other.
    func testRemovingACardLeavesAnotherEpisodesPausedRowAlone() async throws {
        authorize()
        selectSimklAsProgressSource()
        SimklSyncCache.savePlaybacks(
            [try makePlayback(id: 77, season: 1, episode: 3, pausedAt: Date())],
            watermark: "watermark",
            store: defaults
        )

        SimklURLProtocolStub.handler = { request in
            XCTFail("no Simkl request expected for an episode that was not removed")
            return Self.response(for: request, status: 204, json: "")
        }

        let removed = await SimklProgressService.removePlayback(
            for: makeCard(season: 1, episode: 4),
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertFalse(removed)
    }

    private func selectSimklAsProgressSource() {
        defaults.set(
            TraktWatchProgressSource.simkl.rawValue,
            forKey: SettingsKey.traktWatchProgressSource
        )
    }

    private func makeCard(season: Int, episode: Int) -> ContinueWatchingItem {
        ContinueWatchingItem(
            meta: makeMeta(type: "series"),
            streamUrl: "",
            position: 600,
            duration: 3_000,
            lastWatchedAt: Date(),
            season: season,
            episode: episode
        )
    }

    private func makePlayback(
        id: Int = 1,
        season: Int,
        episode: Int,
        pausedAt: Date
    ) throws -> SimklPlaybackDTO {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return try JSONDecoder().decode(
            SimklPlaybackDTO.self,
            from: Data(
                """
                {
                  "id": \(id),
                  "progress": 42.0,
                  "paused_at": "\(formatter.string(from: pausedAt))",
                  "type": "episode",
                  "episode": {"season": \(season), "number": \(episode), "title": "Episode"},
                  "show": {"title": "Example Show", "year": 2026, "ids": {"imdb": "tt1234567"}}
                }
                """.utf8
            )
        )
    }

    private func authorize() {
        SimklAuthStore.saveToken(
            "simkl-token",
            clientID: "client-id",
            profileScope: "profile-1",
            store: defaults,
            tokenStorage: tokenStorage
        )
    }

    private func beginSimklWatchedProfile() -> SimklWatchedProfile {
        let profileId = "simkl-watched-outbox-\(UUID().uuidString)"
        let previousSettingsProfileID = ProfileSettings.activeProfileID
        let previousSettingsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let previousWatchedProfileID = WatchedStore.activeProfileId
        ProfileSettings.setActiveProfile(profileId, isPrimary: false)
        WatchedStore.setActiveProfile(profileId)
        let store = ProfileSettings.current
        store.set("client-id", forKey: SettingsKey.simklClientID)
        store.set(TraktWatchProgressSource.simkl.rawValue, forKey: SettingsKey.traktWatchProgressSource)
        store.set(TraktLibrarySourceMode.simkl.rawValue, forKey: SettingsKey.traktLibrarySourceMode)
        SimklAuthStore.saveToken(
            "simkl-token",
            clientID: "client-id",
            profileScope: profileId,
            store: store,
            tokenStorage: tokenStorage
        )
        return SimklWatchedProfile(
            id: profileId,
            store: store,
            previousSettingsProfileID: previousSettingsProfileID,
            previousSettingsPrimary: previousSettingsPrimary,
            previousWatchedProfileID: previousWatchedProfileID
        )
    }

    private func endSimklWatchedProfile(_ profile: SimklWatchedProfile) {
        WatchedStore.eraseProfile(profile.id)
        WatchedStore.setActiveProfile(profile.previousWatchedProfileID)
        tokenStorage.setAccessToken(nil, for: profile.id)
        tokenStorage.setRefreshToken(nil, for: profile.id)
        if let previousSettingsProfileID = profile.previousSettingsProfileID {
            ProfileSettings.setActiveProfile(
                previousSettingsProfileID,
                isPrimary: profile.previousSettingsPrimary
            )
        } else {
            ProfileSettings.clearActiveProfile()
        }
        UserDefaults.standard.removePersistentDomain(
            forName: "nuvio.tv.profile.settings.\(profile.id)"
        )
    }

    private func makeMeta(type: String) -> NuvioMeta {
        NuvioMeta(
            id: "tt1234567",
            name: type == "series" ? "Example Show" : "Example Movie",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt1234567",
            tmdbId: 123,
            type: type,
            year: 2026,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )
    }

    private static func jsonBody(_ request: URLRequest) throws -> [String: Any] {
        let data: Data
        if let body = request.httpBody {
            data = body
        } else {
            let stream = try XCTUnwrap(request.httpBodyStream)
            stream.open()
            defer { stream.close() }
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 1_024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count >= 0 else {
                    throw stream.streamError ?? URLError(.cannotDecodeContentData)
                }
                if count == 0 { break }
                result.append(buffer, count: count)
            }
            data = result
        }
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
    }

    private static func extractFormBody(from request: URLRequest) throws -> [String: String] {
        let data: Data
        if let body = request.httpBody {
            data = body
        } else {
            let stream = try XCTUnwrap(request.httpBodyStream)
            stream.open()
            defer { stream.close() }
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 1_024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count >= 0 else {
                    throw stream.streamError ?? URLError(.cannotDecodeContentData)
                }
                if count == 0 { break }
                result.append(buffer, count: count)
            }
            data = result
        }
        guard let bodyString = String(data: data, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for pair in bodyString.components(separatedBy: "&") {
            let parts = pair.components(separatedBy: "=")
            if parts.count == 2 {
                let key = parts[0].removingPercentEncoding ?? parts[0]
                let value = parts[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? parts[1]
                result[key] = value
            }
        }
        return result
    }

    private static func pinResponse(for request: URLRequest) -> (HTTPURLResponse, Data) {
        response(
            for: request,
            json: """
            {
              "result": "OK",
              "device_code": "DEVICE_CODE",
              "user_code": "ABC123",
              "verification_uri": "https://simkl.com/pin",
              "expires_in": 900,
              "interval": 5
            }
            """
        )
    }

    private static func response(
        for request: URLRequest,
        status: Int = 200,
        json: String
    ) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, Data(json.utf8))
    }

    func testSimklKeychainTokenStorageMigratesLegacyProfileTokenWithoutMirroringNewWrites() {
        let keychain = FakeCredentialKeychain()
        let storage = SimklKeychainTokenStorage(keychain: keychain)
        let testScope = "test-profile-\(UUID().uuidString)"
        let profileStore = ProfileSettings.store(for: testScope)

        profileStore.removeObject(forKey: SettingsKey.simklAccessToken)
        profileStore.set("legacy-token", forKey: SettingsKey.simklAccessToken)
        XCTAssertEqual(storage.accessToken(for: testScope), "legacy-token")
        let bundleKey = "com.nuvio.tv.simkl.auth|credentialPair.\(testScope)"
        let bundle = keychain.values[bundleKey].flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(ProviderOAuthTokenPair.self, from: $0) }
        XCTAssertEqual(bundle, ProviderOAuthTokenPair(accessToken: "legacy-token", refreshToken: nil))
        XCTAssertNil(keychain.values["com.nuvio.tv.simkl.auth|accessToken.\(testScope)"])
        XCTAssertNil(profileStore.string(forKey: SettingsKey.simklAccessToken))

        storage.setAccessToken("test-token-12345", for: testScope)
        XCTAssertNil(profileStore.string(forKey: SettingsKey.simklAccessToken))
        XCTAssertEqual(storage.accessToken(for: testScope), "test-token-12345")

        storage.setAccessToken(nil, for: testScope)
        XCTAssertNil(storage.accessToken(for: testScope))
        XCTAssertNil(profileStore.string(forKey: SettingsKey.simklAccessToken))
        XCTAssertEqual(
            keychain.values[bundleKey].flatMap { $0.data(using: .utf8) }
                .flatMap { try? JSONDecoder().decode(ProviderOAuthTokenPair.self, from: $0) },
            .loggedOut
        )
    }

    func testSimklKeychainTokenStoragePrefersKeychainAndKeepsLegacyFallbackDuringReadFailure() {
        let keychain = FakeCredentialKeychain()
        let storage = SimklKeychainTokenStorage(keychain: keychain)
        let testScope = "test-profile-\(UUID().uuidString)"
        let profileStore = ProfileSettings.store(for: testScope)

        profileStore.set("stale-mirror", forKey: SettingsKey.simklAccessToken)
        keychain.values["com.nuvio.tv.simkl.auth|accessToken.\(testScope)"] = "secure-token"
        XCTAssertEqual(storage.accessToken(for: testScope), "secure-token")
        XCTAssertNil(profileStore.string(forKey: SettingsKey.simklAccessToken))

        let secondScope = "test-profile-\(UUID().uuidString)"
        let secondStore = ProfileSettings.store(for: secondScope)
        secondStore.set("legacy-token", forKey: SettingsKey.simklRefreshToken)
        keychain.failedReadAccounts.insert("com.nuvio.tv.simkl.auth|refreshToken.\(secondScope)")
        XCTAssertEqual(storage.refreshToken(for: secondScope), "legacy-token")
        XCTAssertEqual(secondStore.string(forKey: SettingsKey.simklRefreshToken), "legacy-token")
        XCTAssertNil(keychain.values["com.nuvio.tv.simkl.auth|refreshToken.\(secondScope)"])
        XCTAssertNil(keychain.values["com.nuvio.tv.simkl.auth|credentialPair.\(secondScope)"])

        let recoveryScope = "test-profile-\(UUID().uuidString)"
        let recoveryStore = ProfileSettings.store(for: recoveryScope)
        recoveryStore.set("legacy-access", forKey: SettingsKey.simklAccessToken)
        recoveryStore.set("legacy-refresh", forKey: SettingsKey.simklRefreshToken)
        keychain.failedReadAccounts.insert("com.nuvio.tv.simkl.auth|refreshToken.\(recoveryScope)")
        XCTAssertEqual(storage.accessToken(for: recoveryScope), "legacy-access")
        XCTAssertEqual(storage.refreshToken(for: recoveryScope), "legacy-refresh")
        XCTAssertEqual(recoveryStore.string(forKey: SettingsKey.simklAccessToken), "legacy-access")
        XCTAssertEqual(recoveryStore.string(forKey: SettingsKey.simklRefreshToken), "legacy-refresh")
        XCTAssertNil(keychain.values["com.nuvio.tv.simkl.auth|credentialPair.\(recoveryScope)"])

        keychain.failedReadAccounts.remove("com.nuvio.tv.simkl.auth|refreshToken.\(recoveryScope)")
        XCTAssertEqual(storage.accessToken(for: recoveryScope), "legacy-access")
        XCTAssertNil(recoveryStore.string(forKey: SettingsKey.simklAccessToken))
        XCTAssertNil(recoveryStore.string(forKey: SettingsKey.simklRefreshToken))
        XCTAssertNotNil(keychain.values["com.nuvio.tv.simkl.auth|credentialPair.\(recoveryScope)"])
    }

    func testSimklFailedPairReplacementPreservesTokensAndLoginMetadata() {
        let keychain = FakeCredentialKeychain()
        let storage = SimklKeychainTokenStorage(keychain: keychain)
        let scope = "simkl-pair-\(UUID().uuidString)"

        XCTAssertTrue(SimklAuthStore.saveToken(
            "old-access", refreshToken: "old-refresh", expiresIn: 3_600,
            clientID: "old-client", profileScope: scope, store: defaults,
            tokenStorage: storage
        ))
        let oldBinding = SimklAuthStore.accountBindingID(in: defaults)
        let oldState = SimklAuthStore.state(in: defaults, profileScope: scope, tokenStorage: storage)
        keychain.failWrites = true

        XCTAssertFalse(SimklAuthStore.saveToken(
            "new-access", refreshToken: nil, expiresIn: 60,
            clientID: "new-client", profileScope: scope, store: defaults,
            tokenStorage: storage
        ))

        let afterFailure = SimklAuthStore.state(in: defaults, profileScope: scope, tokenStorage: storage)
        XCTAssertEqual(afterFailure.accessToken, "old-access")
        XCTAssertEqual(afterFailure.refreshToken, "old-refresh")
        XCTAssertEqual(afterFailure.tokenExpiresAt, oldState.tokenExpiresAt)
        XCTAssertEqual(afterFailure.credentialClientID, "old-client")
        XCTAssertEqual(SimklAuthStore.accountBindingID(in: defaults), oldBinding)

        keychain.failWrites = false
        XCTAssertTrue(SimklAuthStore.saveToken(
            "new-access", refreshToken: nil, expiresIn: nil,
            clientID: "new-client", profileScope: scope, store: defaults,
            tokenStorage: storage
        ))
        let replaced = SimklAuthStore.state(in: defaults, profileScope: scope, tokenStorage: storage)
        XCTAssertEqual(replaced.accessToken, "new-access")
        XCTAssertNil(replaced.refreshToken, "a login without a refresh token clears the previous one")
        XCTAssertNil(replaced.tokenExpiresAt)
        XCTAssertEqual(replaced.credentialClientID, "new-client")
    }

    @MainActor
    func testICloudSettingsSyncManagerToggleAndKeys() {
        let manager = ICloudSettingsSyncManager.shared
        let original = manager.isEnabled

        manager.isEnabled = true
        XCTAssertTrue(UserDefaults.standard.bool(forKey: SettingsKey.iCloudSyncEnabled))
        XCTAssertTrue(manager.isEnabled)

        manager.isEnabled = false
        XCTAssertFalse(UserDefaults.standard.bool(forKey: SettingsKey.iCloudSyncEnabled))
        XCTAssertFalse(manager.isEnabled)

        manager.isEnabled = original
    }

    func testSimklContinueWatchingResolvesRealisticRuntimeWhenMissing() {
        let seriesMeta = makeMeta(type: "series")
        let resolvedRuntime = runtimeSeconds(for: seriesMeta)
        XCTAssertEqual(resolvedRuntime, 2700)

        let movieMeta = makeMeta(type: "movie")
        let movieRuntime = runtimeSeconds(for: movieMeta)
        XCTAssertEqual(movieRuntime, 7200)

        let customMeta = NuvioMeta(
            id: "tt9999999",
            name: "Custom Runtime",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt9999999",
            tmdbId: nil,
            type: "series",
            year: 2026,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: "55 min",
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )
        XCTAssertEqual(runtimeSeconds(for: customMeta), 3300)
    }

    @MainActor
    func testMergingLocalPlaybackCheckpointsPreservesExactStreamCheckpoint() {
        let meta = makeMeta(type: "series")
        let localPosition: Double = 1234.5
        let localDuration: Double = 2469.0
        let episodeSeason = 1
        let episodeNumber = 2

        TraktProgressService.recordLocalPlayback(
            meta: meta,
            position: localPosition,
            duration: localDuration,
            season: episodeSeason,
            episode: episodeNumber,
            source: .simkl,
            notify: false
        )

        let initialCheck = TraktProgressService.currentContinueWatchingItem(for: meta, source: .simkl)
        XCTAssertEqual(initialCheck?.position, localPosition)
        XCTAssertEqual(initialCheck?.duration, localDuration)

        // Remote scrobble response arrives with slight timestamp advance and estimated duration
        let remoteItem = ContinueWatchingItem(
            meta: meta,
            streamUrl: "",
            position: 1350.0,
            duration: 2700.0,
            lastWatchedAt: Date().addingTimeInterval(2),
            season: episodeSeason,
            episode: episodeNumber,
            released: nil,
            episodeTitleOverride: "Episode 2",
            episodeOverviewOverride: nil,
            episodeThumbnailOverride: nil,
            isUpNext: false
        )

        let merged = TraktProgressService.mergingLocalPlaybackCheckpoints(into: [remoteItem], source: .simkl)
        let mergedItem = merged.first
        XCTAssertNotNil(mergedItem)

        // Exact measured stream playback position and duration must be preserved
        XCTAssertEqual(mergedItem?.position, localPosition)
        XCTAssertEqual(mergedItem?.duration, localDuration)

        // Local checkpoint must not have been deleted from localPlaybackCheckpoints
        let retainedLocal = TraktProgressService.currentContinueWatchingItem(for: meta, source: .simkl)
        XCTAssertEqual(retainedLocal?.position, localPosition)
        XCTAssertEqual(retainedLocal?.duration, localDuration)
    }

    func testContentIdentityKeysRecognizesSimklPrefix() {
        let keys = WatchedStore.contentIdentityKeys(metaId: "simkl:45678", imdbId: nil, tmdbId: nil)
        XCTAssertTrue(keys.contains("simkl:45678"))

        let metaA = NuvioMeta(
            id: "simkl:45678",
            name: "Test Show",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: "series",
            year: 2026,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )
        let metaB = NuvioMeta(
            id: "simkl:45678",
            name: "Test Show (Alternate)",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: "series",
            year: 2026,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )
        XCTAssertTrue(WatchedStore.sameContent(metaA, metaB))
    }

    func testFetchContinueWatchingBuildsNextUpWhenPlaybackIsEmpty() async throws {
        authorize()
        selectSimklAsProgressSource()

        let seriesWithEpisodes = NuvioMeta(
            id: "tt1234567",
            name: "Example Show",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt1234567",
            tmdbId: 123,
            type: "series",
            year: 2026,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: "45 min",
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            videos: [
                NuvioVideo(id: "tt1234567:1:1", title: "Episode 1", season: 1, episode: 1, thumbnail: nil, overview: nil, released: nil, rating: nil),
                NuvioVideo(id: "tt1234567:1:2", title: "Episode 2", season: 1, episode: 2, thumbnail: nil, overview: nil, released: nil, rating: nil)
            ]
        )

        final class SimklTestRepo: MockCatalogRepository {
            let meta: NuvioMeta
            init(meta: NuvioMeta) { self.meta = meta }
            override func getMetadata(id: String, type: String) async throws -> NuvioMeta { meta }
            override func refreshMetadata(id: String, type: String) async throws -> NuvioMeta { meta }
        }

        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/sync/activities":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "all": "2026-05-15T00:32:21Z",
                      "playback": "2026-05-15T00:32:21Z",
                      "tv_shows": {
                        "all": "2026-05-15T00:32:21Z",
                        "watched_at": "2026-05-15T00:32:21Z"
                      }
                    }
                    """
                )
            case "/sync/playback":
                return Self.response(for: request, status: 204, json: "")
            case "/sync/all-items/shows":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "shows": [
                        {
                          "last_watched_at": "2026-05-15T00:32:21Z",
                          "status": "watching",
                          "show": {
                            "title": "Example Show",
                            "year": 2026,
                            "ids": {"simkl": 2090, "imdb": "tt1234567"}
                          },
                          "seasons": [
                            {"number": 1, "episodes": [{"number": 1, "watched_at": "2026-05-15T00:32:20Z"}]}
                          ]
                        }
                      ]
                    }
                    """
                )
            case "/sync/all-items/movies", "/sync/all-items/anime":
                return Self.response(for: request, json: "{}")
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let repo = SimklTestRepo(meta: seriesWithEpisodes)
        let items = await SimklProgressService.fetchContinueWatching(
            repository: repo,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        let resolved = try XCTUnwrap(items)
        XCTAssertFalse(resolved.isEmpty, "Continue Watching should contain Next Up item even if sync/playback is 204")
        XCTAssertEqual(resolved.first?.episodeNumbers?.season, 1)
        XCTAssertEqual(resolved.first?.episodeNumbers?.episode, 2)
        XCTAssertTrue(resolved.first?.isUpNext == true)
    }

    func testSimklSyncItemResolvedNextToWatchFormats() throws {
        let s2e4 = SimklSyncItem(
            title: "Test",
            year: 2026,
            ids: SimklSyncIDs(),
            status: "watching",
            addedToWatchlistAt: nil,
            lastWatchedAt: nil,
            seasons: nil,
            nextToWatch: "S02E04"
        )
        XCTAssertEqual(s2e4.resolvedNextToWatch?.season, 2)
        XCTAssertEqual(s2e4.resolvedNextToWatch?.episode, 4)

        let e12 = SimklSyncItem(
            title: "Test",
            year: 2026,
            ids: SimklSyncIDs(),
            status: "watching",
            addedToWatchlistAt: nil,
            lastWatchedAt: nil,
            seasons: nil,
            nextToWatch: "E12"
        )
        XCTAssertEqual(e12.resolvedNextToWatch?.season, 1)
        XCTAssertEqual(e12.resolvedNextToWatch?.episode, 12)

        let plainNum = SimklSyncItem(
            title: "Test",
            year: 2026,
            ids: SimklSyncIDs(),
            status: "watching",
            addedToWatchlistAt: nil,
            lastWatchedAt: nil,
            seasons: nil,
            nextToWatch: "7"
        )
        XCTAssertEqual(plainNum.resolvedNextToWatch?.season, 1)
        XCTAssertEqual(plainNum.resolvedNextToWatch?.episode, 7)

        let info = SimklSyncItem(
            title: "Test",
            year: 2026,
            ids: SimklSyncIDs(),
            status: "watching",
            addedToWatchlistAt: nil,
            lastWatchedAt: nil,
            seasons: nil,
            nextToWatchInfo: SimklNextToWatchInfo(title: "Ep 5", season: 3, episode: 5, date: nil)
        )
        XCTAssertEqual(info.resolvedNextToWatch?.season, 3)
        XCTAssertEqual(info.resolvedNextToWatch?.episode, 5)

        let json = """
        {
          "status": "watching",
          "next_to_watch": "S04E09",
          "next_to_watch_info": {
            "title": "Season Finale",
            "season": 4,
            "episode": 9,
            "date": "2026-05-15"
          },
          "watched_episodes_count": 33,
          "total_episodes_count": 34,
          "not_aired_episodes_count": 1,
          "show": {
            "title": "Show Title",
            "year": 2026,
            "ids": {"imdb": "tt1234567"}
          }
        }
        """
        let decoded = try JSONDecoder().decode(SimklSyncItem.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.nextToWatch, "S04E09")
        XCTAssertEqual(decoded.nextToWatchInfo?.title, "Season Finale")
        XCTAssertEqual(decoded.nextToWatchInfo?.season, 4)
        XCTAssertEqual(decoded.nextToWatchInfo?.episode, 9)
        XCTAssertEqual(decoded.watchedEpisodesCount, 33)
        XCTAssertEqual(decoded.totalEpisodesCount, 34)
        XCTAssertEqual(decoded.notAiredEpisodesCount, 1)
        XCTAssertEqual(decoded.resolvedNextToWatch?.season, 4)
        XCTAssertEqual(decoded.resolvedNextToWatch?.episode, 9)
    }

    func testSimklSyncItemLatestWatchedEpisode() {
        let seasons = [
            SimklSyncSeason(number: 1, episodes: [
                SimklSyncEpisode(number: 1, episode: nil, watchedAt: nil),
                SimklSyncEpisode(number: 2, episode: nil, watchedAt: nil)
            ]),
            SimklSyncSeason(number: 2, episodes: [
                SimklSyncEpisode(number: 1, episode: nil, watchedAt: nil),
                SimklSyncEpisode(number: 3, episode: nil, watchedAt: nil)
            ])
        ]
        let item = SimklSyncItem(
            title: "Test",
            year: 2026,
            ids: SimklSyncIDs(),
            status: "watching",
            addedToWatchlistAt: nil,
            lastWatchedAt: nil,
            seasons: seasons
        )
        XCTAssertEqual(item.latestWatchedEpisode?.season, 2)
        XCTAssertEqual(item.latestWatchedEpisode?.episode, 3)
    }

    func testContinueWatchingIncludesWatchingShowWithNextToWatch() async throws {
        authorize()
        selectSimklAsProgressSource()

        let meta = NuvioMeta(
            id: "tt9990001",
            name: "Season Three Show",
            imdbId: "tt9990001",
            type: "series",
            year: 2026,
            videos: [
                NuvioVideo(id: "tt9990001:3:4", title: "Episode 4", season: 3, episode: 4, thumbnail: nil, overview: nil, released: nil, rating: nil)
            ]
        )

        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/sync/activities":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "all": "2026-05-15T00:32:21Z",
                      "playback": "2026-05-15T00:32:21Z",
                      "tv_shows": {
                        "all": "2026-05-15T00:32:21Z",
                        "watched_at": "2026-05-15T00:32:21Z"
                      }
                    }
                    """
                )
            case "/sync/playback":
                return Self.response(for: request, status: 204, json: "")
            case "/sync/all-items/shows":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "shows": [
                        {
                          "last_watched_at": "2026-05-15T00:32:21Z",
                          "status": "watching",
                          "next_to_watch": "S03E04",
                          "show": {
                            "title": "Season Three Show",
                            "year": 2026,
                            "ids": {"simkl": 3001, "imdb": "tt9990001"}
                          }
                        }
                      ]
                    }
                    """
                )
            case "/sync/all-items/movies", "/sync/all-items/anime":
                return Self.response(for: request, json: "{}")
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let repo = SimklContinueWatchingTestRepo(meta: meta)
        let items = await SimklProgressService.fetchContinueWatching(
            repository: repo,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        let resolved = try XCTUnwrap(items)
        XCTAssertEqual(resolved.count, 1)
        let item = try XCTUnwrap(resolved.first)
        XCTAssertEqual(item.meta.id, "tt9990001")
        XCTAssertEqual(item.episodeNumbers?.season, 3)
        XCTAssertEqual(item.episodeNumbers?.episode, 4)
        XCTAssertTrue(item.isUpNext == true)
    }

    func testContinueWatchingIncludesAnimeWithNextToWatchWithoutCinemetaVideos() async throws {
        authorize()
        selectSimklAsProgressSource()

        let animeMeta = NuvioMeta(
            id: "simkl:7777",
            name: "Anime Adventure",
            type: "series",
            year: 2026,
            videos: []
        )

        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/sync/activities":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "all": "2026-05-15T00:32:21Z",
                      "playback": "2026-05-15T00:32:21Z",
                      "anime": {
                        "all": "2026-05-15T00:32:21Z",
                        "watched_at": "2026-05-15T00:32:21Z"
                      }
                    }
                    """
                )
            case "/sync/playback":
                return Self.response(for: request, status: 204, json: "")
            case "/sync/all-items/anime":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "anime": [
                        {
                          "last_watched_at": "2026-05-15T00:32:21Z",
                          "status": "watching",
                          "next_to_watch": "E12",
                          "anime": {
                            "title": "Anime Adventure",
                            "year": 2026,
                            "ids": {"simkl": 7777}
                          }
                        }
                      ]
                    }
                    """
                )
            case "/sync/all-items/shows", "/sync/all-items/movies":
                return Self.response(for: request, json: "{}")
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let repo = SimklContinueWatchingTestRepo(meta: animeMeta)
        let items = await SimklProgressService.fetchContinueWatching(
            repository: repo,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        let resolved = try XCTUnwrap(items)
        XCTAssertEqual(resolved.count, 1, "Anime must not be dropped when Cinemeta video list is empty")
        let item = try XCTUnwrap(resolved.first)
        XCTAssertEqual(item.meta.id, "simkl:7777")
        XCTAssertEqual(item.episodeNumbers?.season, 1)
        XCTAssertEqual(item.episodeNumbers?.episode, 12)
        XCTAssertTrue(item.isUpNext == true)
    }

    func testContinueWatchingIncludesWatchingMovie() async throws {
        authorize()
        selectSimklAsProgressSource()

        let movieMeta = NuvioMeta(
            id: "tt8888888",
            name: "Watching Movie",
            imdbId: "tt8888888",
            type: "movie",
            year: 2026
        )

        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/sync/activities":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "all": "2026-05-15T00:32:21Z",
                      "playback": "2026-05-15T00:32:21Z",
                      "movies": {
                        "all": "2026-05-15T00:32:21Z",
                        "watched_at": "2026-05-15T00:32:21Z"
                      }
                    }
                    """
                )
            case "/sync/playback":
                return Self.response(for: request, status: 204, json: "")
            case "/sync/all-items/movies":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "movies": [
                        {
                          "last_watched_at": "2026-05-15T00:32:21Z",
                          "status": "watching",
                          "movie": {
                            "title": "Watching Movie",
                            "year": 2026,
                            "ids": {"simkl": 8888, "imdb": "tt8888888"}
                          }
                        }
                      ]
                    }
                    """
                )
            case "/sync/all-items/shows", "/sync/all-items/anime":
                return Self.response(for: request, json: "{}")
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let repo = SimklContinueWatchingTestRepo(meta: movieMeta)
        let items = await SimklProgressService.fetchContinueWatching(
            repository: repo,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        let resolved = try XCTUnwrap(items)
        XCTAssertEqual(resolved.count, 1)
        let item = try XCTUnwrap(resolved.first)
        XCTAssertEqual(item.meta.id, "tt8888888")
        XCTAssertEqual(item.meta.type, "movie")
        XCTAssertFalse(item.isUpNext == true)
        XCTAssertNil(item.episodeNumbers)
    }

    func testContinueWatchingPrioritizesPlaybackOverWatchingList() async throws {
        authorize()
        selectSimklAsProgressSource()

        let seriesMeta = NuvioMeta(
            id: "tt1234567",
            name: "Example Show",
            imdbId: "tt1234567",
            type: "series",
            year: 2026,
            runtime: "45 min"
        )

        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/sync/activities":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "all": "2026-05-15T00:32:21Z",
                      "playback": "2026-05-15T00:32:21Z",
                      "tv_shows": {
                        "all": "2026-05-15T00:32:21Z",
                        "playback": "2026-05-15T00:32:21Z",
                        "watched_at": "2026-05-15T00:32:21Z"
                      }
                    }
                    """
                )
            case "/sync/playback":
                return Self.response(
                    for: request,
                    json: """
                    [
                      {
                        "id": 101,
                        "progress": 50.0,
                        "paused_at": "2026-05-15T01:00:00Z",
                        "type": "episode",
                        "episode": {"season": 1, "number": 1, "title": "Pilot"},
                        "show": {"title": "Example Show", "year": 2026, "ids": {"imdb": "tt1234567"}}
                      }
                    ]
                    """
                )
            case "/sync/all-items/shows":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "shows": [
                        {
                          "last_watched_at": "2026-05-15T00:32:21Z",
                          "status": "watching",
                          "next_to_watch": "S01E02",
                          "show": {
                            "title": "Example Show",
                            "year": 2026,
                            "ids": {"simkl": 2090, "imdb": "tt1234567"}
                          }
                        }
                      ]
                    }
                    """
                )
            case "/sync/all-items/movies", "/sync/all-items/anime":
                return Self.response(for: request, json: "{}")
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let repo = SimklContinueWatchingTestRepo(meta: seriesMeta)
        let items = await SimklProgressService.fetchContinueWatching(
            repository: repo,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        let resolved = try XCTUnwrap(items)
        XCTAssertEqual(resolved.count, 1, "Duplicate title from watching list must not create a second card")
        let item = try XCTUnwrap(resolved.first)
        XCTAssertEqual(item.meta.id, "tt1234567")
        XCTAssertEqual(item.episodeNumbers?.season, 1)
        XCTAssertEqual(item.episodeNumbers?.episode, 1, "Must surface the in-progress paused episode, not next up")
        XCTAssertFalse(item.isUpNext == true)
        XCTAssertGreaterThan(item.position, 1.0)
    }

    func testContinueWatchingExcludesCompletedAndDroppedSeries() async throws {
        authorize()
        selectSimklAsProgressSource()

        let completedMeta = NuvioMeta(
            id: "tt1111111",
            name: "Completed Show",
            imdbId: "tt1111111",
            type: "series",
            year: 2026,
            videos: [
                NuvioVideo(id: "tt1111111:1:1", title: "Ep 1", season: 1, episode: 1, thumbnail: nil, overview: nil, released: nil, rating: nil),
                NuvioVideo(id: "tt1111111:1:2", title: "Finale", season: 1, episode: 2, thumbnail: nil, overview: nil, released: nil, rating: nil)
            ]
        )
        let droppedMeta = NuvioMeta(
            id: "tt2222222",
            name: "Dropped Show",
            imdbId: "tt2222222",
            type: "series",
            year: 2026,
            videos: [
                NuvioVideo(id: "tt2222222:1:1", title: "Ep 1", season: 1, episode: 1, thumbnail: nil, overview: nil, released: nil, rating: nil),
                NuvioVideo(id: "tt2222222:1:2", title: "Ep 2", season: 1, episode: 2, thumbnail: nil, overview: nil, released: nil, rating: nil),
                NuvioVideo(id: "tt2222222:1:3", title: "Ep 3", season: 1, episode: 3, thumbnail: nil, overview: nil, released: nil, rating: nil)
            ]
        )
        let watchingMeta = NuvioMeta(
            id: "tt3333333",
            name: "Active Show",
            imdbId: "tt3333333",
            type: "series",
            year: 2026,
            videos: [
                NuvioVideo(id: "tt3333333:1:1", title: "Ep 1", season: 1, episode: 1, thumbnail: nil, overview: nil, released: nil, rating: nil),
                NuvioVideo(id: "tt3333333:1:2", title: "Ep 2", season: 1, episode: 2, thumbnail: nil, overview: nil, released: nil, rating: nil)
            ]
        )

        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/sync/activities":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "all": "2026-05-15T00:32:21Z",
                      "playback": "2026-05-15T00:32:21Z",
                      "tv_shows": {
                        "all": "2026-05-15T00:32:21Z",
                        "watched_at": "2026-05-15T00:32:21Z"
                      }
                    }
                    """
                )
            case "/sync/playback":
                return Self.response(for: request, status: 204, json: "")
            case "/sync/all-items/shows":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "shows": [
                        {
                          "last_watched_at": "2026-05-15T00:32:21Z",
                          "status": "completed",
                          "show": {
                            "title": "Completed Show",
                            "year": 2026,
                            "ids": {"imdb": "tt1111111"}
                          },
                          "seasons": [
                            {"number": 1, "episodes": [{"number": 1, "watched_at": "2026-05-15T00:00:00Z"}, {"number": 2, "watched_at": "2026-05-15T00:32:21Z"}]}
                          ]
                        },
                        {
                          "last_watched_at": "2026-05-15T00:30:00Z",
                          "status": "dropped",
                          "show": {
                            "title": "Dropped Show",
                            "year": 2026,
                            "ids": {"imdb": "tt2222222"}
                          },
                          "seasons": [
                            {"number": 1, "episodes": [{"number": 1, "watched_at": "2026-05-15T00:30:00Z"}]}
                          ]
                        },
                        {
                          "last_watched_at": "2026-05-15T00:25:00Z",
                          "status": "watching",
                          "next_to_watch": "S01E02",
                          "show": {
                            "title": "Active Show",
                            "year": 2026,
                            "ids": {"imdb": "tt3333333"}
                          },
                          "seasons": [
                            {"number": 1, "episodes": [{"number": 1, "watched_at": "2026-05-15T00:25:00Z"}]}
                          ]
                        }
                      ]
                    }
                    """
                )
            case "/sync/all-items/movies", "/sync/all-items/anime":
                return Self.response(for: request, json: "{}")
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let metas = [
            "tt1111111": completedMeta,
            "tt2222222": droppedMeta,
            "tt3333333": watchingMeta
        ]
        let repo = SimklContinueWatchingTestRepo(metas: metas)
        let items = await SimklProgressService.fetchContinueWatching(
            repository: repo,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        let resolved = try XCTUnwrap(items)
        XCTAssertEqual(resolved.count, 1, "Only the actively watching series should appear in Continue Watching")
        let item = try XCTUnwrap(resolved.first)
        XCTAssertEqual(item.meta.id, "tt3333333")
        XCTAssertEqual(item.episodeNumbers?.season, 1)
        XCTAssertEqual(item.episodeNumbers?.episode, 2)
    }

    func testContinueWatchingDoesNotFabricateEpisodePastSeriesFinale() async throws {
        authorize()
        selectSimklAsProgressSource()

        let finaleMeta = NuvioMeta(
            id: "tt4444444",
            name: "Finished Show",
            imdbId: "tt4444444",
            type: "series",
            year: 2026,
            videos: [
                NuvioVideo(id: "tt4444444:1:1", title: "Ep 1", season: 1, episode: 1, thumbnail: nil, overview: nil, released: nil, rating: nil),
                NuvioVideo(id: "tt4444444:1:2", title: "Finale", season: 1, episode: 2, thumbnail: nil, overview: nil, released: nil, rating: nil)
            ]
        )

        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/sync/activities":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "all": "2026-05-15T00:32:21Z",
                      "playback": "2026-05-15T00:32:21Z",
                      "tv_shows": {
                        "all": "2026-05-15T00:32:21Z",
                        "watched_at": "2026-05-15T00:32:21Z"
                      }
                    }
                    """
                )
            case "/sync/playback":
                return Self.response(for: request, status: 204, json: "")
            case "/sync/all-items/shows":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "shows": [
                        {
                          "last_watched_at": "2026-05-15T00:32:21Z",
                          "status": "watching",
                          "watched_episodes_count": 2,
                          "total_episodes_count": 2,
                          "show": {
                            "title": "Finished Show",
                            "year": 2026,
                            "ids": {"imdb": "tt4444444"}
                          },
                          "seasons": [
                            {"number": 1, "episodes": [{"number": 1, "watched_at": "2026-05-15T00:00:00Z"}, {"number": 2, "watched_at": "2026-05-15T00:32:21Z"}]}
                          ]
                        }
                      ]
                    }
                    """
                )
            case "/sync/all-items/movies", "/sync/all-items/anime":
                return Self.response(for: request, json: "{}")
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let repo = SimklContinueWatchingTestRepo(meta: finaleMeta)
        let items = await SimklProgressService.fetchContinueWatching(
            repository: repo,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        let resolved = try XCTUnwrap(items)
        XCTAssertTrue(resolved.isEmpty, "Finished show with all episodes watched must not produce a card for episode 3 past finale")
    }

    func testContinueWatchingSurfacesNewSeasonBeyondTop30SeedsAndSkipsUndatedPlaceholder() async throws {
        authorize()
        selectSimklAsProgressSource()

        var metas: [String: NuvioMeta] = [:]
        var historyRecords: [SimklHistoryRecord] = []

        for index in 1...32 {
            let id = String(format: "tt910%04d", index)
            let finished = NuvioMeta(
                id: id,
                name: "Finished \(index)",
                imdbId: id,
                type: "series",
                year: 2025,
                videos: [
                    NuvioVideo(id: "\(id):1:1", title: "Finale", season: 1, episode: 1, thumbnail: nil, overview: nil, released: "2025-01-01", rating: nil)
                ]
            )
            metas[id] = finished
            historyRecords.append(
                SimklHistoryRecord(
                    key: "series:imdb:\(id)",
                    items: [
                        WatchedStoreItem(
                            meta: finished,
                            watchedAt: Date().addingTimeInterval(TimeInterval(-index * 3_600)),
                            season: 1,
                            episode: 1
                        )
                    ],
                    category: "tv"
                )
            )
        }

        let darkMatter = NuvioMeta(
            id: "tt19231492",
            name: "Dark Matter",
            imdbId: "tt19231492",
            type: "series",
            year: 2024,
            videos: [
                NuvioVideo(id: "tt19231492:1:9", title: "Entanglement", season: 1, episode: 9, thumbnail: nil, overview: nil, released: "2024-06-26", rating: nil),
                NuvioVideo(id: "tt19231492:2:1", title: "Season 2 Premiere", season: 2, episode: 1, thumbnail: nil, overview: nil, released: "2026-11-20", rating: nil)
            ]
        )
        let fromShow = NuvioMeta(
            id: "tt9813792",
            name: "From",
            imdbId: "tt9813792",
            type: "series",
            year: 2022,
            videos: [
                NuvioVideo(id: "tt9813792:4:10", title: "S4 Finale", season: 4, episode: 10, thumbnail: nil, overview: nil, released: "2026-11-01", rating: nil),
                NuvioVideo(id: "tt9813792:5:1", title: "TBA", season: 5, episode: 1, thumbnail: nil, overview: nil, released: nil, rating: nil)
            ]
        )
        metas["tt19231492"] = darkMatter
        metas["tt9813792"] = fromShow

        historyRecords.append(
            SimklHistoryRecord(
                key: "series:imdb:tt19231492",
                items: [
                    WatchedStoreItem(
                        meta: darkMatter,
                        watchedAt: Date().addingTimeInterval(-86_400 * 200),
                        season: 1,
                        episode: 9
                    )
                ],
                category: "tv"
            )
        )
        historyRecords.append(
            SimklHistoryRecord(
                key: "series:imdb:tt9813792",
                items: [
                    WatchedStoreItem(
                        meta: fromShow,
                        watchedAt: Date().addingTimeInterval(-86_400),
                        season: 4,
                        episode: 10
                    )
                ],
                category: "tv"
            )
        )

        let activitiesJSON = """
        {
          "all": "2026-11-29T00:00:00Z",
          "tv_shows": {
            "all": "2026-11-29T00:00:00Z",
            "watched_at": "2026-11-29T00:00:00Z"
          }
        }
        """
        let activities = try JSONDecoder().decode(SimklActivitiesResponse.self, from: Data(activitiesJSON.utf8))
        SimklSyncCache.saveHistory(historyRecords, watermark: "2026-11-29T00:00:00Z", activities: activities, store: defaults)
        SimklSyncCache.savePlaybacks([], watermark: activities.playbackWatermark, store: defaults)
        SimklSyncCache.saveItems(
            SimklAllItemsResponse(shows: [], movies: [], anime: []),
            activities: activities,
            store: defaults
        )

        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/sync/activities":
                return Self.response(for: request, json: activitiesJSON)
            case "/sync/playback":
                return Self.response(for: request, status: 204, json: "")
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let repo = SimklContinueWatchingTestRepo(metas: metas)
        let items = await SimklProgressService.fetchContinueWatching(
            repository: repo,
            store: defaults,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        let resolved = try XCTUnwrap(items)
        XCTAssertTrue(resolved.contains(where: { $0.meta.id == "tt19231492" && $0.season == 2 && $0.episode == 1 }))
        XCTAssertFalse(resolved.contains(where: { $0.meta.id == "tt9813792" }))
    }

    func testWatchedItemsFallsBackToShowDateWhenEpisodeWatchedAtIsMissing() throws {
        let json = """
        {
          "shows": [
            {
              "last_watched_at": "2026-05-15T00:32:21Z",
              "status": "completed",
              "show": {
                "title": "Example Show",
                "year": 2026,
                "ids": {"simkl": 2090, "imdb": "tt1234567"}
              },
              "seasons": [
                {
                  "number": 1,
                  "episodes": [
                    {"number": 1, "watched_at": null},
                    {"number": 2}
                  ]
                }
              ]
            }
          ]
        }
        """
        let response = try JSONDecoder().decode(
            SimklAllItemsResponse.self,
            from: Data(json.utf8)
        )
        let show = try XCTUnwrap(response.shows?.first)
        let watched = SimklHistoryService.watchedItems(from: show, type: "series")
        XCTAssertEqual(watched.count, 2, "Episodes without explicit watched_at must not be dropped")
        XCTAssertEqual(watched.compactMap { $0.episode }, [1, 2])
        let expectedDate = ISO8601DateFormatter().date(from: "2026-05-15T00:32:21Z")
        XCTAssertEqual(watched.first?.watchedAt, expectedDate)
    }

    func testSyncWatchedHistoryImportsSuccessfulCategoriesAndPreservesFailedCategory() async throws {
        authorize()
        defaults.set(TraktLibrarySourceMode.simkl.rawValue, forKey: SettingsKey.traktLibrarySourceMode)
        let oldTimestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let oldMovie = NuvioMeta(id: "tt7654321", name: "Old Movie", imdbId: "tt7654321", type: "movie")
        let oldAnime = NuvioMeta(id: "mal:7654321", name: "Old Anime", type: "series")
        SimklSyncCache.saveHistory(
            [
                SimklHistoryRecord(
                    key: "movie:imdb:tt7654321",
                    items: [WatchedStoreItem(meta: oldMovie, watchedAt: oldTimestamp)],
                    category: "movies"
                ),
                SimklHistoryRecord(
                    key: "series:mal:7654321",
                    items: [WatchedStoreItem(
                        meta: oldAnime,
                        watchedAt: oldTimestamp,
                        season: 1,
                        episode: 3
                    )],
                    category: "anime"
                )
            ],
            watermark: nil,
            activities: nil,
            store: defaults
        )
        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/sync/activities":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "all": "2026-05-15T00:32:21Z",
                      "tv_shows": {"all": "2026-05-15T00:32:21Z"}
                    }
                    """
                )
            case "/sync/all-items/shows":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "shows": [
                        {
                          "last_watched_at": "2026-05-15T00:32:21Z",
                          "status": "completed",
                          "show": {
                            "title": "Example Show",
                            "year": 2026,
                            "ids": {"simkl": 2090, "imdb": "tt1234567"}
                          },
                          "seasons": [
                            {"number": 1, "episodes": [{"number": 1, "watched_at": "2026-05-15T00:32:21Z"}]}
                          ]
                        }
                      ]
                    }
                    """
                )
            case "/sync/all-items/movies":
                return Self.response(for: request, status: 204, json: "")
            case "/sync/all-items/anime":
                return Self.response(for: request, status: 404, json: #"{"error":"not_found"}"#)
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let success = await SimklHistoryService.syncWatchedHistory(
            store: defaults,
            force: true,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertTrue(success, "History sync should succeed even if movies/anime return 204/404")
        let history = SimklSyncCache.history(in: defaults)
        XCTAssertEqual(history.count, 2)
        XCTAssertTrue(history.contains { $0.items.contains(where: { $0.episode == 1 }) })
        XCTAssertTrue(history.contains { $0.items.contains(where: { $0.episode == 3 }) })
        XCTAssertFalse(history.contains { $0.key.hasPrefix("movie:") }, "A 204 is an authoritative empty category")
        XCTAssertNil(SimklSyncCache.historyWatermark(in: defaults), "The failed category must be retried")
    }

    func testWatchedLibraryOutboxDefersSimklNotFoundMovie() async throws {
        let profile = beginSimklWatchedProfile()
        defer { endSimklWatchedProfile(profile) }
        let store = profile.store
        let accountID = SimklAuthStore.accountBindingID(in: store)
        let mutation = WatchedLibraryMutationUpload(
            provider: .simkl,
            accountID: accountID,
            profileID: profile.id,
            meta: makeMeta(type: "movie"),
            season: nil,
            episode: nil,
            isWatched: true,
            isPrimaryTarget: true
        )
        WatchedStore.replaceAll([
            WatchedStoreItem(
                meta: mutation.meta,
                watchedAt: mutation.changedAt,
                pendingLibraryMutations: [mutation],
                legacyUnattributed: false
            )
        ], profileId: profile.id)

        SimklURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/sync/history")
            return Self.response(
                for: request,
                status: 201,
                json: #"{"added":{"movies":0},"not_found":{"movies":[{"ids":{"imdb":"tt1234567"}}],"shows":[],"episodes":[]}}"#
            )
        }

        let flushed = await SimklHistoryService.flushPendingLibraryMutations(
            store: store,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: profile.id
        )

        XCTAssertFalse(flushed)
        let pending = try XCTUnwrap(
            WatchedStore.pendingLibraryMutations(provider: .simkl, profileId: profile.id).first
        )
        XCTAssertEqual(pending.id, mutation.id)
        XCTAssertEqual(pending.attemptCount, 1)
        XCTAssertFalse(WatchedStore.items(profileId: profile.id).contains {
            $0.sources.contains(TraktWatchProgressSource.simkl.rawValue)
        })
    }

    func testWatchedLibraryOutboxRewritesPartialEpisodeRejectsWithoutReplayingSuccesses() async throws {
        let profile = beginSimklWatchedProfile()
        defer { endSimklWatchedProfile(profile) }
        let store = profile.store
        let accountID = SimklAuthStore.accountBindingID(in: store)
        let mutation = WatchedLibraryMutationUpload(
            provider: .simkl,
            accountID: accountID,
            profileID: profile.id,
            meta: makeMeta(type: "series"),
            season: 1,
            episode: nil,
            episodes: [1, 2, 3, 4],
            isWatched: true,
            isPrimaryTarget: true
        )
        WatchedStore.replaceAll([
            WatchedStoreItem(
                meta: mutation.meta,
                watchedAt: mutation.changedAt,
                season: 1,
                episode: 1,
                pendingLibraryMutations: [mutation],
                legacyUnattributed: false
            )
        ], profileId: profile.id)
        var sentEpisodes: [Int] = []
        SimklURLProtocolStub.handler = { request in
            let body = try Self.jsonBody(request)
            let shows = try XCTUnwrap(body["shows"] as? [[String: Any]])
            let seasons = try XCTUnwrap(shows.first?["seasons"] as? [[String: Any]])
            let episodes = try XCTUnwrap(seasons.first?["episodes"] as? [[String: Any]])
            sentEpisodes = episodes.compactMap { $0["number"] as? Int }
            return Self.response(
                for: request,
                status: 201,
                json: #"{"added":{"shows":1,"episodes":2},"not_found":{"movies":[],"shows":[],"episodes":[{"ids":{"imdb":"tt1234567"},"season":1,"number":2},{"ids":{"imdb":"tt1234567"},"season":1,"number":4}]}}"#
            )
        }

        let flushed = await SimklHistoryService.flushPendingLibraryMutations(
            store: store,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: profile.id
        )

        XCTAssertFalse(flushed, "The unresolved episode must remain pending")
        XCTAssertEqual(sentEpisodes, [1, 2, 3, 4])
        let pending = try XCTUnwrap(
            WatchedStore.pendingLibraryMutations(provider: .simkl, profileId: profile.id).first
        )
        XCTAssertEqual(pending.id, mutation.id)
        XCTAssertEqual(pending.episodes, [2, 4], "Successful episodes must be removed from the retry payload")
        let rows = WatchedStore.items(profileId: profile.id)
        for episode in [1, 3] {
            XCTAssertTrue(rows.contains {
                $0.season == 1 && $0.episode == episode
                    && $0.sources.contains(TraktWatchProgressSource.simkl.rawValue)
            })
        }
        XCTAssertFalse(rows.contains {
            $0.season == 1 && $0.episode == 2
                && $0.sources.contains(TraktWatchProgressSource.simkl.rawValue)
        })
    }

    func testWatchedLibraryPartialAcknowledgementDoesNotOverwriteSupersedingMutation() async throws {
        let profile = beginSimklWatchedProfile()
        defer { endSimklWatchedProfile(profile) }
        let store = profile.store
        let accountID = SimklAuthStore.accountBindingID(in: store)
        let meta = makeMeta(type: "series")
        let mutation = WatchedLibraryMutationUpload(
            provider: .simkl,
            accountID: accountID,
            profileID: profile.id,
            meta: meta,
            season: 1,
            episode: nil,
            episodes: [1, 2],
            isWatched: true,
            isPrimaryTarget: true
        )
        WatchedStore.replaceAll([
            WatchedStoreItem(
                meta: meta,
                watchedAt: mutation.changedAt,
                season: 1,
                episode: 1,
                pendingLibraryMutations: [mutation],
                legacyUnattributed: false
            )
        ], profileId: profile.id)
        let superseding = WatchedLibraryMutationUpload(
            provider: .simkl,
            accountID: accountID,
            profileID: profile.id,
            meta: meta,
            season: 1,
            episode: 3,
            isWatched: false,
            isPrimaryTarget: true
        )
        SimklURLProtocolStub.handler = { request in
            WatchedStore.replaceAll([
                WatchedStoreItem(
                    meta: meta,
                    watchedAt: superseding.changedAt,
                    season: 1,
                    episode: 3,
                    pendingLibraryMutations: [superseding],
                    legacyUnattributed: false
                )
            ], profileId: profile.id)
            return Self.response(
                for: request,
                status: 201,
                json: #"{"added":{"shows":1,"episodes":1},"not_found":{"movies":[],"shows":[],"episodes":[{"ids":{"imdb":"tt1234567"},"season":1,"number":2}]}}"#
            )
        }

        _ = await SimklHistoryService.flushPendingLibraryMutations(
            store: store,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: profile.id
        )

        let pending = try XCTUnwrap(
            WatchedStore.pendingLibraryMutations(provider: .simkl, profileId: profile.id).first
        )
        XCTAssertEqual(pending.id, superseding.id)
        XCTAssertEqual(pending.episode, 3)
        XCTAssertFalse(pending.isWatched)
    }

    func testAllItemsResponseDecodesSingleArrayFormat() throws {
        let json = """
        [
          {
            "last_watched_at": "2026-05-15T00:32:21Z",
            "show": {
              "title": "Example Show",
              "year": 2026,
              "ids": {"imdb": "tt1234567"}
            },
            "seasons": [{"number": 1, "episodes": [{"number": 1}]}]
          },
          {
            "last_watched_at": "2026-05-15T00:32:21Z",
            "movie": {
              "title": "Example Movie",
              "year": 2026,
              "ids": {"imdb": "tt7654321"}
            }
          }
        ]
        """
        let response = try JSONDecoder().decode(
            SimklAllItemsResponse.self,
            from: Data(json.utf8)
        )
        XCTAssertEqual(response.shows?.count, 1)
        XCTAssertEqual(response.shows?.first?.title, "Example Show")
        XCTAssertEqual(response.movies?.count, 1)
        XCTAssertEqual(response.movies?.first?.title, "Example Movie")
    }

    func testStartPINAuthV2DeviceFlow() async throws {
        SimklURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/oauth2/device")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
            let form = try Self.extractFormBody(from: request)
            XCTAssertEqual(form["client_id"], "client-id")
            XCTAssertEqual(form["scope"], "media:read media:write")

            return Self.response(
                for: request,
                json: """
                {
                  "device_code": "DEV_CODE_V2",
                  "user_code": "USER_V2",
                  "verification_uri": "https://simkl.com/pin",
                  "verification_uri_complete": "https://simkl.com/pin?user_code=USER_V2",
                  "expires_in": 900,
                  "interval": 5
                }
                """
            )
        }

        let service = makeService()
        let response = try await service.startPINAuth()
        let state = service.currentState()

        XCTAssertEqual(response.userCode, "USER_V2")
        XCTAssertEqual(response.verificationURIComplete, "https://simkl.com/pin?user_code=USER_V2")
        XCTAssertEqual(state.userCode, "USER_V2")
        XCTAssertEqual(state.deviceCode, "DEV_CODE_V2")
        XCTAssertEqual(state.verificationURIComplete, "https://simkl.com/pin?user_code=USER_V2")
        XCTAssertTrue(state.isV2Flow)
        XCTAssertTrue(state.hasActivePINFlow(in: defaults))
    }

    func testPollPINTokenV2ApprovedWithRefreshTokens() async throws {
        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/oauth2/device":
                return Self.response(
                    for: request,
                    json: """
                    {
                      "device_code": "DEV_CODE_V2",
                      "user_code": "USER_V2",
                      "verification_uri": "https://simkl.com/pin",
                      "verification_uri_complete": "https://simkl.com/pin?user_code=USER_V2",
                      "expires_in": 900,
                      "interval": 5
                    }
                    """
                )
            case "/oauth2/token":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
                let form = try Self.extractFormBody(from: request)
                XCTAssertEqual(form["client_id"], "client-id")
                XCTAssertEqual(form["device_code"], "DEV_CODE_V2")
                XCTAssertEqual(form["grant_type"], "urn:ietf:params:oauth:grant-type:device_code")

                return Self.response(
                    for: request,
                    json: """
                    {
                      "access_token": "simkl_at_new_token_123",
                      "token_type": "Bearer",
                      "expires_in": 604800,
                      "refresh_token": "simkl_rt_new_token_456",
                      "scope": "media:read media:write"
                    }
                    """
                )
            case "/users/settings":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer simkl_at_new_token_123")
                return Self.response(
                    for: request,
                    json: """
                    {
                      "user": {"name": "v2-approved-user", "avatar": "https://example.com/avatar.jpg"},
                      "account": {"id": 100, "type": "pro"}
                    }
                    """
                )
            default:
                XCTFail("Unexpected URL: \(request.url?.absoluteString ?? "")")
                return Self.response(for: request, status: 404, json: #"{"error":"not_found"}"#)
            }
        }

        let service = makeService()
        _ = try await service.startPINAuth()
        let result = await service.pollPINToken()

        guard case .approved(let username) = result else {
            return XCTFail("Expected approved, got \(result)")
        }
        XCTAssertEqual(username, "v2-approved-user")

        let state = service.currentState()
        XCTAssertTrue(state.isV2)
        XCTAssertEqual(state.accessToken, "simkl_at_new_token_123")
        XCTAssertEqual(state.refreshToken, "simkl_rt_new_token_456")
        XCTAssertNotNil(state.tokenExpiresAt)
        XCTAssertEqual(tokenStorage.accessToken(for: "profile-1"), "simkl_at_new_token_123")
        XCTAssertEqual(tokenStorage.refreshToken(for: "profile-1"), "simkl_rt_new_token_456")
    }

    func testPollPINTokenV2ErrorCases() async throws {
        SimklAuthStore.savePINFlow(
            SimklPINCodeResponse(
                deviceCode: "DEV_V2",
                userCode: "CODE_V2",
                verificationURI: "https://simkl.com/pin",
                expiresIn: 900,
                interval: 5
            ),
            isV2Flow: true,
            clientID: "client-id",
            store: defaults
        )

        let service = makeService()

        // 1. authorization_pending
        SimklURLProtocolStub.handler = { request in
            Self.response(for: request, status: 400, json: #"{"error":"authorization_pending"}"#)
        }
        let pendingResult = await service.pollPINToken()
        guard case .pending = pendingResult else { return XCTFail("Expected pending") }

        // 2. slow_down adds 5s
        SimklURLProtocolStub.handler = { request in
            Self.response(for: request, status: 400, json: #"{"error":"slow_down"}"#)
        }
        let rateLimitedResult = await service.pollPINToken()
        guard case .rateLimited(let nextInterval) = rateLimitedResult else { return XCTFail("Expected rateLimited") }
        XCTAssertEqual(nextInterval, 10)

        // 3. expired_token
        SimklURLProtocolStub.handler = { request in
            Self.response(for: request, status: 400, json: #"{"error":"expired_token"}"#)
        }
        let expiredResult = await service.pollPINToken()
        guard case .expired = expiredResult else { return XCTFail("Expected expired") }
    }

    func testRefreshTokenV2Flow() async throws {
        SimklAuthStore.saveToken(
            "simkl_at_old",
            refreshToken: "simkl_rt_old",
            expiresIn: 3600,
            clientID: "client-id",
            profileScope: "profile-1",
            store: defaults,
            tokenStorage: tokenStorage
        )

        SimklURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/oauth2/token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
            let form = try Self.extractFormBody(from: request)
            XCTAssertEqual(form["grant_type"], "refresh_token")
            XCTAssertEqual(form["client_id"], "client-id")
            XCTAssertEqual(form["refresh_token"], "simkl_rt_old")

            return Self.response(
                for: request,
                json: """
                {
                  "access_token": "simkl_at_refreshed_999",
                  "token_type": "Bearer",
                  "expires_in": 604800,
                  "refresh_token": "simkl_rt_refreshed_888",
                  "scope": "media:read media:write"
                }
                """
            )
        }

        let service = makeService()
        let refreshed = await service.refreshTokenIfNeeded(force: true)
        XCTAssertTrue(refreshed)

        let state = service.currentState()
        XCTAssertEqual(state.accessToken, "simkl_at_refreshed_999")
        XCTAssertEqual(state.refreshToken, "simkl_rt_refreshed_888")
        XCTAssertEqual(tokenStorage.accessToken(for: "profile-1"), "simkl_at_refreshed_999")
        XCTAssertEqual(tokenStorage.refreshToken(for: "profile-1"), "simkl_rt_refreshed_888")
    }

    func testConcurrentRefreshesShareOneTokenRequestAndKeepTheSession() async throws {
        SimklAuthStore.saveToken(
            "simkl_at_old",
            refreshToken: "simkl_rt_old",
            expiresIn: 3600,
            clientID: "client-id",
            profileScope: "profile-1",
            store: defaults,
            tokenStorage: tokenStorage
        )
        let lock = NSLock()
        var tokenRequests = 0
        SimklURLProtocolStub.handler = { request in
            let count: Int = lock.withLock {
                tokenRequests += 1
                return tokenRequests
            }
            // Simkl rotates refresh tokens: a second use of the old one is invalid_grant.
            guard count == 1 else {
                return Self.response(for: request, status: 400, json: #"{"error":"invalid_grant"}"#)
            }
            Thread.sleep(forTimeInterval: 0.2)
            return Self.response(
                for: request,
                json: #"{"access_token":"simkl_at_new","token_type":"Bearer","expires_in":604800,"refresh_token":"simkl_rt_new"}"#
            )
        }

        var handedOn: [String] = []
        async let first = makeService().refreshTokenIfNeeded(force: true)
        async let second = makeService().refreshTokenIfNeeded(
            force: true,
            didRefreshToken: { token in lock.withLock { handedOn.append(token) } }
        )
        let results = await [first, second]

        XCTAssertEqual(results, [true, true])
        XCTAssertEqual(lock.withLock { tokenRequests }, 1, "parallel refreshes must share one token request")
        XCTAssertEqual(tokenStorage.accessToken(for: "profile-1"), "simkl_at_new")
        XCTAssertEqual(tokenStorage.refreshToken(for: "profile-1"), "simkl_rt_new")
        XCTAssertEqual(lock.withLock { handedOn }, ["simkl_at_new"])
    }

    func testLogoutV2RevokesToken() async throws {
        SimklAuthStore.saveToken(
            "simkl_at_v2_to_revoke",
            refreshToken: "simkl_rt_v2_to_revoke",
            expiresIn: 604800,
            clientID: "client-id",
            profileScope: "profile-1",
            store: defaults,
            tokenStorage: tokenStorage
        )

        let revocationExpectation = expectation(description: "Revocation request sent")

        SimklURLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/oauth2/revoke")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
            let form = try Self.extractFormBody(from: request)
            XCTAssertEqual(form["client_id"], "client-id")
            XCTAssertEqual(form["token"], "simkl_rt_v2_to_revoke")
            revocationExpectation.fulfill()
            return Self.response(for: request, json: #"{"result":"OK"}"#)
        }

        let service = makeService()
        service.logout()

        await fulfillment(of: [revocationExpectation], timeout: 2.0)
        XCTAssertFalse(service.currentState().isAuthenticated(in: defaults))
        XCTAssertNil(tokenStorage.accessToken(for: "profile-1"))
        XCTAssertNil(tokenStorage.refreshToken(for: "profile-1"))
    }

    func testV1LegacyTokenDoesNotAttemptRefresh() async throws {
        authorize()

        var tokenEndpointCalled = false
        SimklURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth2/token" {
                tokenEndpointCalled = true
            }
            return Self.response(for: request, json: #"{"result":"OK"}"#)
        }

        let service = makeService()
        XCTAssertFalse(service.currentState().isV2)
        let refreshed = await service.refreshTokenIfNeeded(force: true)
        XCTAssertTrue(refreshed)
        XCTAssertFalse(tokenEndpointCalled)
    }

    private func authorizeReviewV2() {
        SimklAuthStore.saveToken(
            "simkl_at_review_old", refreshToken: "simkl_rt_review_old", expiresIn: 604800,
            clientID: "client-id", profileScope: "profile-1", store: defaults,
            tokenStorage: tokenStorage
        )
    }

    private func reviewClient() throws -> SimklAuthorizedClient {
        try XCTUnwrap(SimklAuthorizedClient(
            store: defaults, client: makeClient(), tokenStorage: tokenStorage,
            profileScope: "profile-1"
        ))
    }

    func testFetchLibrarySharesAuthorizationOwnerAcross401RefreshAndMetadata() async throws {
        authorizeReviewV2()
        defaults.set(TraktLibrarySourceMode.simkl.rawValue, forKey: SettingsKey.traktLibrarySourceMode)

        final class SimklLibraryTestRepository: MockCatalogRepository {
            let resolvedMeta: NuvioMeta
            let snapshotProbe: SimklLibrarySnapshotProbe
            init(resolvedMeta: NuvioMeta, snapshotProbe: SimklLibrarySnapshotProbe) {
                self.resolvedMeta = resolvedMeta
                self.snapshotProbe = snapshotProbe
            }
            override func getMetadata(id: String, type: String) async throws -> NuvioMeta {
                snapshotProbe.recordMetadataLookup()
                return resolvedMeta
            }
        }

        let snapshotProbe = SimklLibrarySnapshotProbe()
        let resolvedMeta = NuvioMeta(
            id: "tt-canonical-123",
            name: "Example Show",
            posterUrl: "https://example.test/show.jpg",
            type: "series",
            genres: ["Drama"]
        )
        let repository = SimklLibraryTestRepository(
            resolvedMeta: resolvedMeta,
            snapshotProbe: snapshotProbe
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SimklURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            SimklURLProtocolStub.handler = nil
        }

        var rejectedAllItemsRequests = 0
        var retriedAllItemsRequests = 0
        var refreshRequests = 0
        SimklURLProtocolStub.handler = { request in
            let path = request.url?.path ?? ""
            let authorization = request.value(forHTTPHeaderField: "Authorization")
            switch path {
            case "/sync/activities":
                return Self.response(for: request, json: #"{"all":"2026-10-14T00:00:00Z","tv_shows":{"all":"2026-10-14T00:00:00Z"}}"#)
            case "/sync/all-items/shows":
                if authorization == "Bearer simkl_at_review_old" {
                    rejectedAllItemsRequests += 1
                    return Self.response(for: request, status: 401, json: "{}")
                }
                guard authorization == "Bearer simkl_at_review_new" else {
                    XCTFail("The retried library request must use the token adopted by its owner")
                    return Self.response(for: request, status: 401, json: "{}")
                }
                retriedAllItemsRequests += 1
                return Self.response(
                    for: request,
                    json: #"{"shows":[{"status":"plantowatch","added_to_watchlist_at":"2026-10-13T00:00:00Z","show":{"title":"Source Placeholder","year":2024,"ids":{"imdb":"tt1234567"}}}]}"#
                )
            case "/sync/all-items/movies":
                XCTAssertEqual(authorization, "Bearer simkl_at_review_new")
                return Self.response(for: request, json: #"{"movies":[]}"#)
            case "/sync/all-items/anime":
                XCTAssertEqual(authorization, "Bearer simkl_at_review_new")
                return Self.response(for: request, json: #"{"anime":[]}"#)
            case "/oauth2/token":
                let form = try Self.extractFormBody(from: request)
                XCTAssertEqual(form["grant_type"], "refresh_token")
                XCTAssertEqual(form["refresh_token"], "simkl_rt_review_old")
                refreshRequests += 1
                return Self.response(
                    for: request,
                    json: #"{"access_token":"simkl_at_review_new","refresh_token":"simkl_rt_review_new","expires_in":604800}"#
                )
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let items = await SimklLibraryService.fetchLibrary(
            repository: repository,
            store: defaults,
            force: true,
            client: SimklAPIClient(session: session),
            tokenStorage: tokenStorage,
            profileScope: "profile-1",
            onSnapshot: { items in
                snapshotProbe.recordSnapshot(items)
                return true
            }
        )

        XCTAssertEqual(rejectedAllItemsRequests, 1)
        XCTAssertEqual(refreshRequests, 1)
        XCTAssertEqual(retriedAllItemsRequests, 1)
        XCTAssertEqual(items?.map(\.meta.name), ["Example Show"])
        XCTAssertEqual(snapshotProbe.snapshots.first?.map(\.meta.name), ["Source Placeholder"])
        XCTAssertFalse(snapshotProbe.sawMetadataBeforeSeedSnapshot)
        XCTAssertEqual(items?.first?.id, "tt1234567", "metadata resolution must preserve the Simkl card ID")
        XCTAssertEqual(items?.first?.addedAt, ISO8601DateFormatter().date(from: "2026-10-13T00:00:00Z"))
        XCTAssertEqual(items?.first?.meta.genres, ["Drama"])
        XCTAssertEqual(tokenStorage.accessToken(for: "profile-1"), "simkl_at_review_new")
    }

    func testFetchLibraryDiscardsResultsAfterSourceChangesDuringActivities() async throws {
        authorizeReviewV2()
        defaults.set(TraktLibrarySourceMode.simkl.rawValue, forKey: SettingsKey.traktLibrarySourceMode)
        let store = defaults!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SimklURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            SimklURLProtocolStub.handler = nil
        }
        var requestsAfterActivities = 0
        SimklURLProtocolStub.handler = { request in
            if request.url?.path == "/sync/activities" {
                store.set(TraktLibrarySourceMode.local.rawValue, forKey: SettingsKey.traktLibrarySourceMode)
                return Self.response(for: request, json: #"{"all":"2026-10-14T00:00:00Z"}"#)
            }
            requestsAfterActivities += 1
            return Self.response(for: request, status: 404, json: "{}")
        }

        let items = await SimklLibraryService.fetchLibrary(
            repository: MockCatalogRepository(),
            store: store,
            force: true,
            client: SimklAPIClient(session: session),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertEqual(items?.count, 0)
        XCTAssertEqual(requestsAfterActivities, 0, "a source change during activities must stop the remaining sync and metadata stages")
        XCTAssertEqual(TraktSettingsStore.librarySourceMode(in: store), .local)
    }

    func testSyncOwnerAcceptsItsRefreshAcrossCopiedClients() async throws {
        authorizeReviewV2()
        let client = try reviewClient()
        let copy = client
        SimklURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth2/token" {
                return Self.response(for: request, json: #"{"access_token":"simkl_at_review_new","refresh_token":"simkl_rt_review_new","expires_in":604800}"#)
            }
            let old = request.value(forHTTPHeaderField: "Authorization") == "Bearer simkl_at_review_old"
            return Self.response(for: request, status: old ? 401 : 200, json: "{}")
        }
        let _: [String: String] = try await client.get([String: String].self, path: "sync/activities")
        XCTAssertTrue(client.isCurrentAuthorization())
        XCTAssertTrue(copy.isCurrentAuthorization())
        XCTAssertEqual(tokenStorage.accessToken(for: "profile-1"), "simkl_at_review_new")
    }

    func testSyncOwnerClearsTheRefreshedTokenRejectedByRetry() async throws {
        authorizeReviewV2()
        let client = try reviewClient()
        SimklURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth2/token" {
                return Self.response(for: request, json: #"{"access_token":"simkl_at_review_new","refresh_token":"simkl_rt_review_new","expires_in":604800}"#)
            }
            return Self.response(for: request, status: 401, json: "{}")
        }
        let value = await client.getOptional([String: String].self, path: "sync/activities")
        XCTAssertNil(value)
        XCTAssertNil(tokenStorage.accessToken(for: "profile-1"))
    }

    func testSyncOwnerKeepsRefreshedCredentialsAfterRetryServerFailure() async throws {
        authorizeReviewV2()
        let client = try reviewClient()
        SimklURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth2/token" {
                return Self.response(for: request, json: #"{"access_token":"simkl_at_review_new","refresh_token":"simkl_rt_review_new","expires_in":604800}"#)
            }
            let old = request.value(forHTTPHeaderField: "Authorization") == "Bearer simkl_at_review_old"
            return Self.response(for: request, status: old ? 401 : 500, json: "{}")
        }
        let value = await client.getOptional([String: String].self, path: "sync/activities")
        XCTAssertNil(value)
        XCTAssertEqual(tokenStorage.accessToken(for: "profile-1"), "simkl_at_review_new")
    }

    func testSyncOwnerDoesNotAdoptOrClearAnotherLoginAfterRefresh() async throws {
        authorizeReviewV2()
        let client = try reviewClient()
        let store = defaults!
        let storage = tokenStorage!
        SimklURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth2/token" {
                return Self.response(for: request, json: #"{"access_token":"simkl_at_review_new","refresh_token":"simkl_rt_review_new","expires_in":604800}"#)
            }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer simkl_at_review_old" {
                return Self.response(for: request, status: 401, json: "{}")
            }
            SimklAuthStore.saveToken(
                "simkl_at_other_login", refreshToken: "simkl_rt_other_login", expiresIn: 604800,
                clientID: "client-id", profileScope: "profile-1", store: store, tokenStorage: storage
            )
            return Self.response(for: request, status: 401, json: "{}")
        }
        let value = await client.getOptional([String: String].self, path: "sync/activities")
        XCTAssertNil(value)
        XCTAssertFalse(client.isCurrentAuthorization())
        XCTAssertEqual(storage.accessToken(for: "profile-1"), "simkl_at_other_login")
    }

    func testSyncOwnerDoesNotAdoptRefreshAfterAnotherLogin() async throws {
        authorizeReviewV2()
        let client = try reviewClient()
        let store = defaults!
        let storage = tokenStorage!
        SimklURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth2/token" {
                SimklAuthStore.saveToken(
                    "simkl_at_other_login", refreshToken: "simkl_rt_other_login", expiresIn: 604800,
                    clientID: "client-id", profileScope: "profile-1", store: store, tokenStorage: storage
                )
                return Self.response(for: request, json: #"{"access_token":"simkl_at_review_new","refresh_token":"simkl_rt_review_new","expires_in":604800}"#)
            }
            return Self.response(for: request, status: 401, json: "{}")
        }
        let value = await client.getOptional([String: String].self, path: "sync/activities")
        XCTAssertNil(value)
        XCTAssertFalse(client.isCurrentAuthorization())
        XCTAssertEqual(storage.accessToken(for: "profile-1"), "simkl_at_other_login")
    }

    func testSyncOwnerChecksCancellationInTheCallingTask() async throws {
        authorizeReviewV2()
        let client = try reviewClient()
        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return client.isCurrentAuthorization()
        }.value
        XCTAssertFalse(result)
        XCTAssertTrue(client.isCurrentAuthorization(), "one cancelled caller does not invalidate other copies")
    }

    func testWatchlistRejectsResponseAfterSourceChanges() async throws {
        authorize()
        defaults.set(TraktLibrarySourceMode.simkl.rawValue, forKey: SettingsKey.traktLibrarySourceMode)
        let store = defaults!
        SimklURLProtocolStub.handler = { request in
            store.set(TraktLibrarySourceMode.local.rawValue, forKey: SettingsKey.traktLibrarySourceMode)
            return Self.response(for: request, status: 201, json: "{}")
        }
        let accepted = await SimklLibraryService.setWatchlist(
            makeMeta(type: "movie"), isInWatchlist: true, store: defaults,
            client: makeClient(), tokenStorage: tokenStorage, profileScope: "profile-1"
        )
        XCTAssertFalse(accepted)
    }

    func testSyncOwnerRejectsResultsAfterProfileChanges() async throws {
        authorizeReviewV2()
        let client = try reviewClient()
        let scope = "SimklReviewSwitch.\(UUID().uuidString)"
        defer {
            ProfileSettings.clearActiveProfile()
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(scope)")
        }
        SimklURLProtocolStub.handler = { request in
            ProfileSettings.setActiveProfile(scope)
            return Self.response(for: request, json: "{}")
        }
        let _: [String: String] = try await client.get([String: String].self, path: "sync/activities")
        XCTAssertFalse(client.isCurrentAuthorization())
    }

    func testStartPINAuthFallbackToV1WhenV2FailsInvalidClient() async throws {
        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/oauth2/device":
                return Self.response(for: request, status: 401, json: #"{"error":"invalid_client","error_description":"Client ID not enabled for OAuth 2.0"}"#)
            case "/oauth/pin":
                return Self.pinResponse(for: request)
            default:
                XCTFail("Unexpected path: \(request.url?.path ?? "")")
                return Self.response(for: request, status: 404, json: #"{"error":"not_found"}"#)
            }
        }

        let service = makeService()
        let response = try await service.startPINAuth()
        XCTAssertEqual(response.userCode, "ABC123")
        XCTAssertFalse(service.currentState().isV2Flow)
    }

    func testFetchLibraryCategoryFailureDoesNotSaveIncompleteCacheAndRetries() async throws {
        authorizeReviewV2()
        defaults.set(TraktLibrarySourceMode.simkl.rawValue, forKey: SettingsKey.traktLibrarySourceMode)
        let store = defaults!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SimklURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            SimklURLProtocolStub.handler = nil
        }

        var shouldFailMovies = true
        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/sync/activities":
                return Self.response(for: request, json: #"{"all":"2026-10-14T00:00:00Z"}"#)
            case "/sync/all-items/shows":
                return Self.response(
                    for: request,
                    json: #"{"shows":[{"status":"plantowatch","added_to_watchlist_at":"2026-10-13T00:00:00Z","show":{"title":"Test Show","year":2024,"ids":{"imdb":"tt1234567"}}}]}"#
                )
            case "/sync/all-items/movies":
                if shouldFailMovies {
                    return Self.response(for: request, status: 503, json: "{}")
                }
                return Self.response(
                    for: request,
                    json: #"{"movies":[{"status":"plantowatch","added_to_watchlist_at":"2026-10-13T00:00:00Z","movie":{"title":"Test Movie","year":2024,"ids":{"imdb":"tt7654321"}}}]}"#
                )
            case "/sync/all-items/anime":
                return Self.response(for: request, status: 204, json: "")
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let firstItems = await SimklLibraryService.fetchLibrary(
            repository: MockCatalogRepository(),
            store: store,
            force: false,
            client: SimklAPIClient(session: session),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertNil(firstItems, "A failed category request must cause fetchLibrary to return nil so displayed items are preserved")
        XCTAssertNil(SimklSyncCache.itemSnapshot(in: store), "Incomplete category results must not be saved to cache")

        // Retry with same timestamp, now movies succeeds
        shouldFailMovies = false
        let secondItems = await SimklLibraryService.fetchLibrary(
            repository: MockCatalogRepository(),
            store: store,
            force: false,
            client: SimklAPIClient(session: session),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertNotNil(secondItems)
        XCTAssertEqual(secondItems?.count, 2)
        XCTAssertNotNil(SimklSyncCache.itemSnapshot(in: store), "Complete category results must be saved to cache")
        XCTAssertEqual(SimklSyncCache.itemActivities(in: store)?.all, "2026-10-14T00:00:00Z")
    }

    func testIncrementalSyncFailurePreservesPreviousCacheAndWatermark() async throws {
        authorizeReviewV2()
        defaults.set(TraktLibrarySourceMode.simkl.rawValue, forKey: SettingsKey.traktLibrarySourceMode)
        let store = defaults!
        let initialItem = SimklSyncItem(
            title: "Existing Show",
            year: 2024,
            ids: SimklSyncIDs(imdb: "tt1111111"),
            status: "plantowatch",
            addedToWatchlistAt: "2026-10-10T00:00:00Z",
            lastWatchedAt: nil,
            seasons: nil
        )
        let initialActivities = SimklActivitiesResponse(
            all: "2026-10-10T00:00:00Z",
            tvShows: nil,
            movies: nil,
            anime: nil,
            settings: nil
        )
        SimklSyncCache.saveItems(
            SimklAllItemsResponse(shows: [initialItem], movies: [], anime: []),
            activities: initialActivities,
            store: store
        )

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SimklURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            SimklURLProtocolStub.handler = nil
        }

        var deltaRequested = false
        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/sync/activities":
                return Self.response(for: request, json: #"{"all":"2026-10-15T00:00:00Z"}"#)
            case "/sync/all-items":
                deltaRequested = true
                XCTAssertTrue(request.url?.query?.contains("date_from=2026-10-10T00:00:00Z") == true)
                return Self.response(for: request, status: 500, json: "{}")
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let items = await SimklLibraryService.fetchLibrary(
            repository: MockCatalogRepository(),
            store: store,
            force: false,
            client: SimklAPIClient(session: session),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertTrue(deltaRequested)
        XCTAssertNil(items, "Failed incremental sync must return nil so caller preserves displayed results")
        XCTAssertEqual(SimklSyncCache.itemActivities(in: store)?.all, "2026-10-10T00:00:00Z", "Previous watermark must not advance on delta failure")
        XCTAssertEqual(SimklSyncCache.items(in: store)?.shows?.count, 1, "Previous cached items must be preserved")
    }

    func testIncrementalSyncHTTP204AdvancesWatermark() async throws {
        authorizeReviewV2()
        defaults.set(TraktLibrarySourceMode.simkl.rawValue, forKey: SettingsKey.traktLibrarySourceMode)
        let store = defaults!
        let initialItem = SimklSyncItem(
            title: "Existing Show",
            year: 2024,
            ids: SimklSyncIDs(imdb: "tt1111111"),
            status: "plantowatch",
            addedToWatchlistAt: "2026-10-10T00:00:00Z",
            lastWatchedAt: nil,
            seasons: nil
        )
        let initialActivities = SimklActivitiesResponse(
            all: "2026-10-10T00:00:00Z",
            tvShows: nil,
            movies: nil,
            anime: nil,
            settings: nil
        )
        SimklSyncCache.saveItems(
            SimklAllItemsResponse(shows: [initialItem], movies: [], anime: []),
            activities: initialActivities,
            store: store
        )

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SimklURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            SimklURLProtocolStub.handler = nil
        }

        SimklURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/sync/activities":
                return Self.response(for: request, json: #"{"all":"2026-10-15T00:00:00Z"}"#)
            case "/sync/all-items":
                return Self.response(for: request, status: 204, json: "")
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let items = await SimklLibraryService.fetchLibrary(
            repository: MockCatalogRepository(),
            store: store,
            force: false,
            client: SimklAPIClient(session: session),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertNotNil(items)
        XCTAssertEqual(items?.count, 1)
        XCTAssertEqual(SimklSyncCache.itemActivities(in: store)?.all, "2026-10-15T00:00:00Z", "HTTP 204 indicates clean sync and should advance the watermark")
    }

    func testForcedRefreshPerformsFullBootstrap() async throws {
        authorizeReviewV2()
        defaults.set(TraktLibrarySourceMode.simkl.rawValue, forKey: SettingsKey.traktLibrarySourceMode)
        let store = defaults!
        let initialItem = SimklSyncItem(
            title: "Old Show",
            year: 2024,
            ids: SimklSyncIDs(imdb: "tt1111111"),
            status: "plantowatch",
            addedToWatchlistAt: "2026-10-10T00:00:00Z",
            lastWatchedAt: nil,
            seasons: nil
        )
        let activities = SimklActivitiesResponse(
            all: "2026-10-14T00:00:00Z",
            tvShows: nil,
            movies: nil,
            anime: nil,
            settings: nil
        )
        SimklSyncCache.saveItems(
            SimklAllItemsResponse(shows: [initialItem], movies: [], anime: []),
            activities: activities,
            store: store
        )

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SimklURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            SimklURLProtocolStub.handler = nil
        }

        var queriedEndpoints = Set<String>()
        SimklURLProtocolStub.handler = { request in
            let path = request.url?.path ?? ""
            queriedEndpoints.insert(path)
            switch path {
            case "/sync/activities":
                return Self.response(for: request, json: #"{"all":"2026-10-14T00:00:00Z"}"#)
            case "/sync/all-items/shows":
                return Self.response(
                    for: request,
                    json: #"{"shows":[{"status":"plantowatch","added_to_watchlist_at":"2026-10-13T00:00:00Z","show":{"title":"Bootstrapped Show","year":2024,"ids":{"imdb":"tt2222222"}}}]}"#
                )
            case "/sync/all-items/movies":
                return Self.response(for: request, json: #"{"movies":[]}"#)
            case "/sync/all-items/anime":
                return Self.response(for: request, json: #"{"anime":[]}"#)
            default:
                XCTFail("Unexpected Simkl request: \(request.url?.absoluteString ?? "nil")")
                return Self.response(for: request, status: 404, json: "{}")
            }
        }

        let items = await SimklLibraryService.fetchLibrary(
            repository: MockCatalogRepository(),
            store: store,
            force: true,
            client: SimklAPIClient(session: session),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )

        XCTAssertNotNil(items)
        XCTAssertEqual(items?.map(\.id), ["tt2222222"])
        XCTAssertTrue(queriedEndpoints.contains("/sync/all-items/shows"))
        XCTAssertTrue(queriedEndpoints.contains("/sync/all-items/movies"))
        XCTAssertTrue(queriedEndpoints.contains("/sync/all-items/anime"))
        XCTAssertFalse(queriedEndpoints.contains("/sync/all-items"), "Forced refresh must not use incremental sync")
    }

    func testFetchLibraryReturnsNilWhenUnauthenticatedOrActivitiesFail() async throws {
        defaults.set(TraktLibrarySourceMode.simkl.rawValue, forKey: SettingsKey.traktLibrarySourceMode)
        let store = defaults!

        // 1. Unauthenticated client
        let unauthItems = await SimklLibraryService.fetchLibrary(
            repository: MockCatalogRepository(),
            store: store,
            force: false,
            client: makeClient(),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )
        XCTAssertNil(unauthItems, "Unauthenticated fetch must return nil to preserve displayed items")

        // 2. Activities failure
        authorizeReviewV2()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SimklURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            SimklURLProtocolStub.handler = nil
        }
        SimklURLProtocolStub.handler = { request in
            Self.response(for: request, status: 500, json: "{}")
        }

        let failedItems = await SimklLibraryService.fetchLibrary(
            repository: MockCatalogRepository(),
            store: store,
            force: false,
            client: SimklAPIClient(session: session),
            tokenStorage: tokenStorage,
            profileScope: "profile-1"
        )
        XCTAssertNil(failedItems, "Activities network failure must return nil to preserve displayed items")
    }
}

private final class SimklLibrarySnapshotProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedSnapshots: [[LibraryStoreItem]] = []
    private var metadataLookupStartedBeforeSnapshot = false

    var snapshots: [[LibraryStoreItem]] {
        lock.lock()
        defer { lock.unlock() }
        return recordedSnapshots
    }

    var sawMetadataBeforeSeedSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return metadataLookupStartedBeforeSnapshot
    }

    func recordSnapshot(_ snapshot: [LibraryStoreItem]) {
        lock.lock()
        recordedSnapshots.append(snapshot)
        lock.unlock()
    }

    func recordMetadataLookup() {
        lock.lock()
        if recordedSnapshots.isEmpty { metadataLookupStartedBeforeSnapshot = true }
        lock.unlock()
    }
}

private actor SimklIntegerRecorder {
    private var recordedValues: [Int] = []

    func append(_ value: Int) {
        recordedValues.append(value)
    }

    func values() -> [Int] {
        recordedValues
    }
}

private final class SimklContinueWatchingTestRepo: MockCatalogRepository {
    private let lookup: (String, String) -> NuvioMeta

    init(lookup: @escaping (String, String) -> NuvioMeta) {
        self.lookup = lookup
    }

    convenience init(meta: NuvioMeta) {
        self.init { _, _ in meta }
    }

    convenience init(metas: [String: NuvioMeta] = [:]) {
        self.init { id, type in
            metas[id] ?? NuvioMeta(id: id, name: "Title \(id)", type: type)
        }
    }

    override func getMetadata(id: String, type: String) async throws -> NuvioMeta {
        lookup(id, type)
    }

    override func refreshMetadata(id: String, type: String) async throws -> NuvioMeta {
        lookup(id, type)
    }
}

private final class SimklURLProtocolStub: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return host.contains("simkl.com")
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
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
