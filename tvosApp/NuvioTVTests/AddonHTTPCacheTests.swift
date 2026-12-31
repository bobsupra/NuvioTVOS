import XCTest
@testable import NuvioTV

/// Add-on catalog and meta answers are kept on disk and asked for conditionally; titles refreshed
/// before a relaunch are not fetched again within their refresh window.
final class AddonHTTPCacheTests: XCTestCase {
    private final class StubProtocol: URLProtocol, @unchecked Sendable {
        struct Reply {
            var status: Int
            var headers: [String: String]
            var body: Data
        }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var requests: [URLRequest] = []
        nonisolated(unsafe) static var replies: [String: Reply] = [:]
        nonisolated(unsafe) private static var held: [StubProtocol]?

        static func reset() { lock.withLock { requests = []; replies = [:]; held = nil } }
        /// From here until `release()`, requests are recorded but not answered.
        static func hold() { lock.withLock { held = [] } }
        static func release() {
            let waiting: [StubProtocol] = lock.withLock { defer { held = nil }; return held ?? [] }
            waiting.forEach { $0.answer() }
        }
        /// Answers one held request, by the order they came in; the others stay without an answer.
        static func answer(held index: Int) {
            let request: StubProtocol? = lock.withLock { held?.indices.contains(index) == true ? held?.remove(at: index) : nil }
            request?.answer()
        }
        static var heldCount: Int { lock.withLock { held?.count ?? 0 } }
        static func setReply(_ reply: Reply, for path: String) { lock.withLock { replies[path] = reply } }
        static var recorded: [URLRequest] { lock.withLock { requests } }
        static func requests(containing fragment: String) -> [URLRequest] {
            recorded.filter { $0.url?.path.contains(fragment) == true }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let isHeld: Bool = Self.lock.withLock {
                Self.requests.append(request)
                Self.held?.append(self)
                return Self.held != nil
            }
            if !isHeld { answer() }
        }

        private func answer() {
            guard let url = request.url else { return }
            let reply: Reply? = Self.lock.withLock { Self.replies["\(url.host ?? "")\(url.path)"] }
            let r = reply ?? Reply(status: 404, headers: [:], body: Data())
            var headers = r.headers
            headers["Content-Type"] = "application/json"
            let response = HTTPURLResponse(url: url, statusCode: r.status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: r.body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() { Self.lock.withLock { Self.held?.removeAll { $0 === self } } }
    }

    private var directory: URL!
    private var session: URLSession!
    private let secret = "s3cr3tConfigToken"
    private var catalogURL: URL { URL(string: "https://addon.invalid/\(secret)/catalog/movie/top.json")! }
    private let noCacheHeaders = [
        "Cache-Control": "no-cache, must-revalidate, max-age=0", "Pragma": "no-cache", "Expires": "0"
    ]

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AddonHTTPCacheTests-\(UUID().uuidString)", isDirectory: true)
        StubProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() async throws {
        AddonHTTPCache.setSharedForTesting(nil)
        AddonRefreshTimes.setSharedForTesting(nil)
        session.invalidateAndCancel()
        StubProtocol.reset()
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func get(_ url: URL, cache: AddonHTTPCache) async throws -> Data {
        try await AddonHTTPCache.data(for: URLRequest(url: url), session: session, cache: cache)
    }

    private func path(_ url: URL) -> String { "\(url.host ?? "")\(url.path)" }

    // MARK: - Conditional requests

    func testETagIsStoredAndSentAsIfNoneMatch() async throws {
        let cache = AddonHTTPCache(directory: directory)
        let body = Data(#"{"metas":[]}"#.utf8)
        var headers = noCacheHeaders
        headers["ETag"] = #"W/"abc-123""#
        headers["Last-Modified"] = "Tue, 01 Dec 2026 10:00:00 GMT"
        StubProtocol.setReply(.init(status: 200, headers: headers, body: body), for: path(catalogURL))

        let first = try await get(catalogURL, cache: cache)
        XCTAssertEqual(first, body)
        XCTAssertEqual(cache.entry(forKey: AddonHTTPCache.key(for: catalogURL))?.etag, #"W/"abc-123""#)
        XCTAssertNil(StubProtocol.recorded.first?.value(forHTTPHeaderField: "If-None-Match"))

        _ = try await get(catalogURL, cache: cache)
        let second = try XCTUnwrap(StubProtocol.recorded.last)
        XCTAssertEqual(second.value(forHTTPHeaderField: "If-None-Match"), #"W/"abc-123""#)
        XCTAssertEqual(second.value(forHTTPHeaderField: "If-Modified-Since"), "Tue, 01 Dec 2026 10:00:00 GMT")
    }

    func testA304AnswersWithTheStoredBody() async throws {
        let cache = AddonHTTPCache(directory: directory)
        let body = Data(#"{"metas":[{"id":"tt1","name":"One"}]}"#.utf8)
        var headers = noCacheHeaders
        headers["ETag"] = #"W/"v1""#
        StubProtocol.setReply(.init(status: 200, headers: headers, body: body), for: path(catalogURL))
        _ = try await get(catalogURL, cache: cache)

        StubProtocol.setReply(.init(status: 304, headers: ["ETag": #"W/"v1""#], body: Data()), for: path(catalogURL))
        let revalidated = try await get(catalogURL, cache: cache)
        XCTAssertEqual(revalidated, body)
        XCTAssertEqual(StubProtocol.recorded.count, 2)

        // A new answer replaces the stored one.
        let newer = Data(#"{"metas":[]}"#.utf8)
        StubProtocol.setReply(.init(status: 200, headers: ["ETag": #"W/"v2""#], body: newer), for: path(catalogURL))
        let replaced = try await get(catalogURL, cache: cache)
        XCTAssertEqual(replaced, newer)
        XCTAssertEqual(cache.entry(forKey: AddonHTTPCache.key(for: catalogURL))?.etag, #"W/"v2""#)
    }

    func testNoStoreIsNotKept() async throws {
        let cache = AddonHTTPCache(directory: directory)
        StubProtocol.setReply(.init(status: 200, headers: ["Cache-Control": "private, no-store", "ETag": #""x""#],
                                    body: Data(#"{"metas":[]}"#.utf8)), for: path(catalogURL))
        _ = try await get(catalogURL, cache: cache)
        XCTAssertNil(cache.entry(forKey: AddonHTTPCache.key(for: catalogURL)))
        XCTAssertEqual(cache.storedBytes, 0)
        _ = try await get(catalogURL, cache: cache)
        XCTAssertNil(StubProtocol.recorded.last?.value(forHTTPHeaderField: "If-None-Match"))
    }

    func testEntriesAreKeyedByAHashAndNoURLReachesTheDisk() async throws {
        let cache = AddonHTTPCache(directory: directory)
        StubProtocol.setReply(.init(status: 200, headers: ["ETag": #""e""#], body: Data(#"{"metas":[]}"#.utf8)),
                              for: path(catalogURL))
        _ = try await get(catalogURL, cache: cache)
        cache.saveIndexNow()

        let key = AddonHTTPCache.key(for: catalogURL)
        XCTAssertEqual(key.count, 64)
        XCTAssertTrue(key.allSatisfy { $0.isHexDigit })
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(files.contains("\(key).body"))
        for file in files {
            XCTAssertFalse(file.contains(secret))
            let contents = try String(decoding: Data(contentsOf: directory.appendingPathComponent(file)), as: UTF8.self)
            XCTAssertFalse(contents.contains(secret), "\(file) holds the add-on URL")
            XCTAssertFalse(contents.contains("addon.invalid"), "\(file) holds the add-on host")
        }
    }

    func testLeastRecentlyUsedEntriesAreEvictedPastTheCap() throws {
        let cache = AddonHTTPCache(directory: directory, capBytes: 1_000)
        let response = HTTPURLResponse(url: catalogURL, statusCode: 200, httpVersion: nil, headerFields: ["ETag": #""e""#])!
        let start = Date(timeIntervalSince1970: 1_000_000)
        cache.store(Data(count: 400), response: response, key: "a", now: start)
        cache.store(Data(count: 400), response: response, key: "b", now: start.addingTimeInterval(1))
        XCTAssertNotNil(cache.body(forKey: "a", now: start.addingTimeInterval(2)))  // "a" used again
        cache.store(Data(count: 400), response: response, key: "c", now: start.addingTimeInterval(3))

        XCTAssertEqual(cache.storedKeys, ["a", "c"])
        XCTAssertLessThanOrEqual(cache.storedBytes, 1_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("b.body").path))
    }

    func testTheIndexSurvivesAReopen() async throws {
        let cache = AddonHTTPCache(directory: directory)
        StubProtocol.setReply(.init(status: 200, headers: ["ETag": #""e1""#], body: Data(#"{"metas":[]}"#.utf8)),
                              for: path(catalogURL))
        _ = try await get(catalogURL, cache: cache)
        cache.saveIndexNow()

        let reopened = AddonHTTPCache(directory: directory)
        XCTAssertEqual(reopened.entry(forKey: AddonHTTPCache.key(for: catalogURL))?.etag, #""e1""#)
        _ = try await get(catalogURL, cache: reopened)
        XCTAssertEqual(StubProtocol.recorded.last?.value(forHTTPHeaderField: "If-None-Match"), #""e1""#)
    }

    func testOnlyAddonCatalogAndMetaGETsAreEligible() {
        XCTAssertTrue(AddonHTTPCache.isEligible(URLRequest(url: catalogURL)))
        XCTAssertTrue(AddonHTTPCache.isEligible(URLRequest(url: URL(string: "https://addon.invalid/cfg/meta/series/tt1.json")!)))
        XCTAssertFalse(AddonHTTPCache.isEligible(URLRequest(url: URL(string: "https://addon.invalid/cfg/subtitles/movie/tt1.json")!)))
        XCTAssertFalse(AddonHTTPCache.isEligible(URLRequest(url: URL(string: "https://addon.invalid/cfg/stream/movie/tt1.json")!)))
        var post = URLRequest(url: catalogURL)
        post.httpMethod = "POST"
        XCTAssertFalse(AddonHTTPCache.isEligible(post))
        let plugin = URL(string: "https://\(PluginAddonRegistry.host)/p/catalog/movie/top.json")!
        XCTAssertFalse(AddonHTTPCache.isEligible(URLRequest(url: plugin)))
    }

    func testStoredCopyIsUsedOnlyIfConfirmedSinceTheRefresh() async throws {
        let cache = AddonHTTPCache(directory: directory)
        StubProtocol.setReply(.init(status: 200, headers: ["ETag": #""e""#], body: Data(#"{"metas":[]}"#.utf8)),
                              for: path(catalogURL))
        _ = try await get(catalogURL, cache: cache)
        let validated = try XCTUnwrap(cache.entry(forKey: AddonHTTPCache.key(for: catalogURL))?.validatedAt)

        _ = try await AddonHTTPCache.$storedCopyValidSince.withValue(validated.addingTimeInterval(-1)) {
            try await get(catalogURL, cache: cache)
        }
        XCTAssertEqual(StubProtocol.recorded.count, 1, "confirmed after the refresh started: no request")

        StubProtocol.setReply(.init(status: 304, headers: [:], body: Data()), for: path(catalogURL))
        _ = try await AddonHTTPCache.$storedCopyValidSince.withValue(validated.addingTimeInterval(1)) {
            try await get(catalogURL, cache: cache)
        }
        XCTAssertEqual(StubProtocol.recorded.count, 2, "older than the refresh: asked")
        let revalidated = try XCTUnwrap(cache.entry(forKey: AddonHTTPCache.key(for: catalogURL))?.validatedAt)
        XCTAssertGreaterThan(revalidated, validated, "a 304 confirms the body")
    }

    func testClearEmptiesBothStoresAndWritesRecreateTheFolder() async throws {
        let cache = AddonHTTPCache(directory: directory)
        StubProtocol.setReply(.init(status: 200, headers: ["ETag": #""e""#], body: Data(#"{"metas":[]}"#.utf8)),
                              for: path(catalogURL))
        _ = try await get(catalogURL, cache: cache)
        cache.clear()
        XCTAssertTrue(cache.storedKeys.isEmpty)
        XCTAssertEqual(cache.storedBytes, 0)

        // The folder was removed since launch: the next answer is still kept.
        try FileManager.default.removeItem(at: directory)
        _ = try await get(catalogURL, cache: cache)
        let key = AddonHTTPCache.key(for: catalogURL)
        XCTAssertNotNil(cache.entry(forKey: key))
        XCTAssertNotNil(cache.body(forKey: key))

        let file = directory.appendingPathComponent(AddonRefreshTimes.fileName)
        let times = AddonRefreshTimes(fileURL: file)
        times.noteRefreshed("tt1")
        times.saveNow()
        times.clear()
        XCTAssertFalse(times.isFresh("tt1"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: - Requests in flight

    private var metaURL: URL { URL(string: "https://addon.invalid/\(secret)/meta/series/tt1.json")! }
    private let metaBody = Data(#"{"meta":{"id":"tt1","type":"series","name":"Show"}}"#.utf8)

    /// A seam to wait at, not a delay. Bounded by a count of yields: a regression fails here and
    /// frees the held requests, so the test ends instead of hanging the suite.
    private func wait(until what: String, _ condition: () -> Bool) async {
        for _ in 0..<100_000 {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("never happened: \(what)")
        StubProtocol.release()
    }

    /// Two callers for the same address while the add-on has not answered: both wait for one
    /// request, or (when requests are not shared) each has sent its own.
    private func twoCallers(_ cache: AddonHTTPCache) async -> (first: Task<Data, Error>, second: Task<Data, Error>) {
        StubProtocol.setReply(.init(status: 200, headers: noCacheHeaders, body: metaBody), for: path(metaURL))
        StubProtocol.hold()
        let first = Task { try await self.get(self.metaURL, cache: cache) }
        await wait(until: "the first request reaches the add-on") { StubProtocol.recorded.count == 1 }
        let second = Task { try await self.get(self.metaURL, cache: cache) }
        let key = AddonHTTPCache.key(for: metaURL)
        await wait(until: "the second caller waits or asks") {
            cache.callersInFlight(forKey: key) == 2 || StubProtocol.recorded.count == 2
        }
        return (first, second)
    }

    func testASecondCallerGetsTheAnswerOfTheRequestInFlight() async throws {
        let cache = AddonHTTPCache(directory: directory, sharedRequestPatience: .seconds(3600))
        let callers = await twoCallers(cache)
        StubProtocol.release()
        let answers = [try await callers.first.value, try await callers.second.value]
        XCTAssertEqual(answers, [metaBody, metaBody])
        XCTAssertEqual(StubProtocol.recorded.count, 1, "one request for two callers")
        XCTAssertEqual(cache.callersInFlight(forKey: AddonHTTPCache.key(for: metaURL)), 0)
    }

    func testTheRequestOutlivesTheCallerThatStartedIt() async throws {
        let cache = AddonHTTPCache(directory: directory, sharedRequestPatience: .seconds(3600))
        let callers = await twoCallers(cache)
        callers.first.cancel()
        let key = AddonHTTPCache.key(for: metaURL)
        await wait(until: "the cancelled caller leaves the request") {
            cache.callersInFlight(forKey: key) == 1 || StubProtocol.recorded.count == 2
        }
        StubProtocol.release()
        let answer = try await callers.second.value
        XCTAssertEqual(answer, metaBody)
        XCTAssertEqual(StubProtocol.recorded.count, 1, "the second caller did not ask again")
    }

    func testAFailedRequestIsNotHandedToTheNextCaller() async throws {
        let cache = AddonHTTPCache(directory: directory, sharedRequestPatience: .seconds(3600))
        let callers = await twoCallers(cache)
        StubProtocol.setReply(.init(status: 500, headers: [:], body: Data()), for: path(metaURL))
        StubProtocol.release()
        for caller in [callers.first, callers.second] {
            let result = await caller.result
            XCTAssertThrowsError(try result.get())
        }
        XCTAssertEqual(StubProtocol.recorded.count, 1, "both callers got the one failure")

        StubProtocol.setReply(.init(status: 200, headers: noCacheHeaders, body: metaBody), for: path(metaURL))
        let next = try await get(metaURL, cache: cache)
        XCTAssertEqual(next, metaBody)
        XCTAssertEqual(StubProtocol.recorded.count, 2, "the next caller asked the add-on")
    }

    func testARequestWhoseOnlyCallerIsCancelledIsCancelled() async throws {
        let cache = AddonHTTPCache(directory: directory)
        StubProtocol.setReply(.init(status: 200, headers: noCacheHeaders, body: metaBody), for: path(metaURL))
        StubProtocol.hold()
        let only = Task { try await self.get(self.metaURL, cache: cache) }
        await wait(until: "the request reaches the add-on") { StubProtocol.recorded.count == 1 }
        only.cancel()
        let key = AddonHTTPCache.key(for: metaURL)
        await wait(until: "the cancelled request leaves the table") { cache.callersInFlight(forKey: key) == 0 }
        let result = await only.result
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual(($0 as? URLError)?.code, .cancelled) }

        StubProtocol.release()
        let next = try await get(metaURL, cache: cache)
        XCTAssertEqual(next, metaBody)
        XCTAssertEqual(StubProtocol.recorded.count, 2)
    }

    /// Home's request hangs; a page opened meanwhile waited for it, and gave up with it.
    func testACallerPastItsPatienceTakesTheFirstOfTwoAnswers() async throws {
        for answered in [1, 0] {
            var hasJoined = false
            for _ in 0..<20 where !hasJoined { hasJoined = try await joinThenAnswer(held: answered) }
            XCTAssertTrue(hasJoined)
        }
    }

    /// False when a slow machine left the second caller too late to join the first one's request.
    private func joinThenAnswer(held answered: Int) async throws -> Bool {
        StubProtocol.reset()
        StubProtocol.setReply(.init(status: 200, headers: noCacheHeaders, body: metaBody), for: path(metaURL))
        StubProtocol.hold()
        let cache = AddonHTTPCache(directory: directory, sharedRequestPatience: .milliseconds(500))
        let key = AddonHTTPCache.key(for: metaURL)
        let first = Task { try await self.get(self.metaURL, cache: cache) }
        await waitPatiently(until: "the first request reaches the add-on") { StubProtocol.heldCount == 1 }
        let second = Task { try await self.get(self.metaURL, cache: cache) }
        var hasJoined = false
        await waitPatiently(until: "the second caller asks for itself") {
            hasJoined = hasJoined || cache.callersInFlight(forKey: key) == 2
            return StubProtocol.heldCount == 2
        }
        if hasJoined {
            StubProtocol.answer(held: answered)
            let body = try await second.value
            XCTAssertEqual(body, metaBody)
        }
        StubProtocol.release()
        _ = try await [first.value, second.value]
        XCTAssertEqual(StubProtocol.recorded.count, 2)
        XCTAssertEqual(cache.callersInFlight(forKey: key), 0)
        return hasJoined
    }

    func testDetailsHasItsEpisodesWhileHomesRequestForTheSeriesHangs() async throws {
        try await withMetaAddon {
            launch()
            // The manifest is known; only the series' own requests are held.
            _ = try await CinemetaCatalogRepository().refreshMetadata(id: "tt7654321", type: "series")
            CinemetaCatalogRepository.clearMetadataCache()
            AddonRefreshTimes.setSharedForTesting(nil)
            StubProtocol.hold()
            let home = Task { try? await CinemetaCatalogRepository().refreshMetadata(id: "tt7654321", type: "series") }
            await waitPatiently(until: "Home asks") { StubProtocol.heldCount == 1 }
            let details = Task {
                try await AniListClient.$isInteractive.withValue(true) {
                    try await CinemetaCatalogRepository().getMetadata(id: "tt7654321", type: "series")
                }
            }
            await waitPatiently(until: "the page asks for itself") { StubProtocol.heldCount == 2 }
            StubProtocol.answer(held: 1)
            let episodes = try await details.value.videos?.count
            XCTAssertEqual(episodes, 2)
            XCTAssertEqual(StubProtocol.heldCount, 1, "Home's request still hangs")
            home.cancel()
            _ = await home.value
        }
    }

    func testACancelledCallerIsReleasedWhileAnotherWaits() async throws {
        let cache = AddonHTTPCache(directory: directory, sharedRequestPatience: .seconds(3600))
        let callers = await twoCallers(cache)
        let released = expectation(description: "the cancelled caller returns")
        let watching = Task {
            let result = await callers.second.result
            released.fulfill()
            return result
        }
        callers.second.cancel()
        await fulfillment(of: [released], timeout: 60)
        StubProtocol.release()
        let result = await watching.value
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual(($0 as? URLError)?.code, .cancelled) }
        let answer = try await callers.first.value
        XCTAssertEqual(answer, metaBody)
        XCTAssertEqual(StubProtocol.recorded.count, 1)
    }

    /// The hung request is no longer the one later callers find, but it still ends with its caller.
    func testARequestLeftByEveryCallerIsCancelledOnceItIsNotTheNewest() async throws {
        let cache = AddonHTTPCache(directory: directory, sharedRequestPatience: .zero)
        let callers = await twoCallers(cache)
        await wait(until: "each caller has its request") { StubProtocol.heldCount == 2 }
        callers.first.cancel()
        await waitPatiently(until: "the first request is cancelled") { StubProtocol.heldCount == 1 }
        StubProtocol.release()
        let answer = try await callers.second.value
        XCTAssertEqual(answer, metaBody)
        XCTAssertEqual(StubProtocol.recorded.count, 2)
    }

    /// As `wait`, for what a timer brings.
    private func waitPatiently(until what: String, _ condition: () -> Bool) async {
        for _ in 0..<3000 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        guard !condition() else { return }
        XCTFail("never happened: \(what)")
        StubProtocol.release()
    }

    // MARK: - Refresh times

    func testRefreshTimesSurviveANewInstanceAndArePruned() {
        let file = directory.appendingPathComponent(AddonRefreshTimes.fileName)
        let now = Date()
        let times = AddonRefreshTimes(fileURL: file)
        for index in 0..<(AddonRefreshTimes.maxEntries + 50) {
            times.noteRefreshed("tt\(index)", now: now.addingTimeInterval(TimeInterval(index) * 0.01))
        }
        times.noteRefreshed("old", now: now.addingTimeInterval(-2 * AddonRefreshTimes.window))  // already expired
        times.saveNow(now: now)

        let reopened = AddonRefreshTimes(fileURL: file)
        XCTAssertEqual(reopened.count, AddonRefreshTimes.maxEntries)
        XCTAssertFalse(reopened.isFresh("old", now: now))
        XCTAssertFalse(reopened.isFresh("tt0", now: now), "soonest to expire went past the cap")
        let newest = "tt\(AddonRefreshTimes.maxEntries + 49)"
        XCTAssertTrue(reopened.isFresh(newest, now: now))
        XCTAssertFalse(reopened.isFresh(newest, now: now.addingTimeInterval(AddonRefreshTimes.window + 60)),
                       "a refresh counts only within the window")
    }

    // MARK: - Relaunch through the repository

    private let manifest = "https://meta.invalid/cfg-key/manifest.json"
    private let metaPath = "meta.invalid/cfg-key/meta/series/tt7654321.json"
    private let settingsKeys = [SettingsKey.streamAddonManifestStates, SettingsKey.streamAddonManifestURLs,
                                SettingsKey.streamAddonManifestURL, SettingsKey.cinemetaDisabled]

    private func withMetaAddon(_ body: () async throws -> Void) async throws {
        let defaults = ProfileSettings.current
        var saved: [String: Any?] = [:]
        for key in settingsKeys { saved[key] = defaults.object(forKey: key) }
        defaults.set("[{\"url\":\"\(manifest)\",\"enabled\":true}]", forKey: SettingsKey.streamAddonManifestStates)
        defaults.set(manifest, forKey: SettingsKey.streamAddonManifestURLs)
        defaults.set(manifest, forKey: SettingsKey.streamAddonManifestURL)
        defaults.set(true, forKey: SettingsKey.cinemetaDisabled)
        StubProtocol.setReply(.init(status: 200, headers: [:], body: Data(
            #"{"id":"com.meta","name":"Meta","types":["series"],"idPrefixes":["tt"],"resources":["meta"],"catalogs":[]}"#.utf8
        )), for: "meta.invalid/cfg-key/manifest.json")
        StubProtocol.setReply(.init(status: 200, headers: noCacheHeaders.merging(["ETag": #"W/"guide-1""#]) { $1 }, body: Data(
            #"{"meta":{"id":"tt7654321","type":"series","name":"Show","videos":[{"id":"tt7654321:1:1","title":"Pilot","season":1,"episode":1,"released":"2019-01-01T00:00:00.000Z"},{"id":"tt7654321:1:2","title":"Two","season":1,"episode":2,"released":"2019-01-08T00:00:00.000Z"}]}}"#.utf8
        )), for: metaPath)
        await StremioManifestDataCache.shared.clear()
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        CinemetaCatalogRepository.setNetworkSessionForTesting(session)
        CinemetaCatalogRepository.clearMetadataCache()
        do {
            try await body()
        } catch {
            XCTFail("\(error)")
        }
        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        await StremioManifestDataCache.shared.clear()
        CinemetaCatalogRepository.setNetworkSessionForTesting(nil)
        CinemetaCatalogRepository.clearMetadataCache()
        for key in settingsKeys {
            if let value = saved[key] ?? nil { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }

    /// Opens the cache and refresh times from disk, as a new launch does.
    private func launch() {
        AddonHTTPCache.setSharedForTesting(AddonHTTPCache(directory: directory))
        AddonRefreshTimes.setSharedForTesting(AddonRefreshTimes(fileURL: directory.appendingPathComponent(AddonRefreshTimes.fileName)))
    }

    private func quit() {
        AddonHTTPCache.shared?.saveIndexNow()
        AddonRefreshTimes.shared?.saveNow()
        CinemetaCatalogRepository.clearMetadataCache()
    }

    func testARelaunchWithinTheWindowMakesNoRequest() async throws {
        try await withMetaAddon {
            launch()
            let first = try await CinemetaCatalogRepository().refreshMetadata(id: "tt7654321", type: "series")
            XCTAssertEqual(first.videos?.count, 2)
            XCTAssertEqual(StubProtocol.requests(containing: "/meta/").count, 1)
            quit()

            launch()
            let again = try await CinemetaCatalogRepository().refreshMetadata(id: "tt7654321", type: "series")
            XCTAssertEqual(again.videos?.count, 2, "the guide comes from disk")
            XCTAssertEqual(StubProtocol.requests(containing: "/meta/").count, 1, "no request within the window")
        }
    }

    func testInteractiveLoadsAlwaysAskTheServer() async throws {
        try await withMetaAddon {
            launch()
            _ = try await CinemetaCatalogRepository().refreshMetadata(id: "tt7654321", type: "series")
            quit()

            launch()
            StubProtocol.setReply(.init(status: 304, headers: [:], body: Data()), for: metaPath)
            let meta = try await AniListClient.$isInteractive.withValue(true) {
                try await CinemetaCatalogRepository().getMetadata(id: "tt7654321", type: "series")
            }
            XCTAssertEqual(meta.videos?.count, 2, "the 304 used the stored guide")
            let metaRequests = StubProtocol.requests(containing: "/meta/")
            XCTAssertEqual(metaRequests.count, 2, "Details asks even within the window")
            XCTAssertEqual(metaRequests.last?.value(forHTTPHeaderField: "If-None-Match"), #"W/"guide-1""#)
        }
    }

    func testAStoredAnswerOlderThanTheRefreshIsAskedFor() async throws {
        try await withMetaAddon {
            launch()
            _ = try await CinemetaCatalogRepository().refreshMetadata(id: "tt7654321", type: "series")
            quit()

            // The title was refreshed after this answer was stored (say this add-on failed then and
            // another answered): the stored answer is not that refresh's, so it is asked for.
            launch()
            AddonRefreshTimes.shared?.noteRefreshed("tt7654321", now: Date().addingTimeInterval(60))
            StubProtocol.setReply(.init(status: 304, headers: [:], body: Data()), for: metaPath)
            let meta = try await CinemetaCatalogRepository().refreshMetadata(id: "tt7654321", type: "series")
            XCTAssertEqual(meta.videos?.count, 2)
            let metaRequests = StubProtocol.requests(containing: "/meta/")
            XCTAssertEqual(metaRequests.count, 2)
            XCTAssertEqual(metaRequests.last?.value(forHTTPHeaderField: "If-None-Match"), #"W/"guide-1""#)
        }
    }

    func testAfterTheWindowTheGuideIsRevalidated() async throws {
        try await withMetaAddon {
            launch()
            _ = try await CinemetaCatalogRepository().refreshMetadata(id: "tt7654321", type: "series")
            quit()

            // A new launch with no current refresh time (window over) but the stored answer.
            AddonHTTPCache.setSharedForTesting(AddonHTTPCache(directory: directory))
            AddonRefreshTimes.setSharedForTesting(AddonRefreshTimes(fileURL: nil))
            StubProtocol.setReply(.init(status: 304, headers: [:], body: Data()), for: metaPath)
            let meta = try await CinemetaCatalogRepository().refreshMetadata(id: "tt7654321", type: "series")
            XCTAssertEqual(meta.videos?.count, 2, "the 304 used the stored guide")
            let metaRequests = StubProtocol.requests(containing: "/meta/")
            XCTAssertEqual(metaRequests.count, 2)
            XCTAssertEqual(metaRequests.last?.value(forHTTPHeaderField: "If-None-Match"), #"W/"guide-1""#)
        }
    }

    func testAnAnswerThatDoesNotDecodeIsDropped() async throws {
        try await withMetaAddon {
            launch()
            StubProtocol.setReply(.init(status: 200, headers: ["ETag": #""broken""#], body: Data("{not json".utf8)),
                                  for: metaPath)
            _ = try? await CinemetaCatalogRepository().getMetadata(id: "tt7654321", type: "series")
            let url = try XCTUnwrap(StubProtocol.requests(containing: "/meta/").last?.url)
            XCTAssertNil(AddonHTTPCache.shared?.entry(forKey: AddonHTTPCache.key(for: url)))
        }
    }

    func testSeriesMetadataFallsBackToNextAddonWhenFirstReturnsNoEpisodes() async throws {
        let aioManifest = "https://aio.invalid/manifest.json"
        let cinemetaManifest = "https://cinemeta.invalid/manifest.json"
        let defaults = ProfileSettings.current
        var saved: [String: Any?] = [:]
        for key in settingsKeys { saved[key] = defaults.object(forKey: key) }

        defaults.set(
            "[{\"url\":\"\(aioManifest)\",\"enabled\":true},{\"url\":\"\(cinemetaManifest)\",\"enabled\":true}]",
            forKey: SettingsKey.streamAddonManifestStates
        )
        defaults.set("\(aioManifest)\n\(cinemetaManifest)", forKey: SettingsKey.streamAddonManifestURLs)
        defaults.set(aioManifest, forKey: SettingsKey.streamAddonManifestURL)
        defaults.set(true, forKey: SettingsKey.cinemetaDisabled)

        StubProtocol.setReply(.init(status: 200, headers: [:], body: Data(
            #"{"id":"aiometadata","name":"AIO Metadata","types":["series"],"idPrefixes":["tt"],"resources":["meta"],"catalogs":[]}"#.utf8
        )), for: "aio.invalid/manifest.json")
        StubProtocol.setReply(.init(status: 200, headers: [:], body: Data(
            #"{"id":"com.linvo.cinemeta","name":"Cinemeta","types":["series"],"idPrefixes":["tt"],"resources":["meta"],"catalogs":[]}"#.utf8
        )), for: "cinemeta.invalid/manifest.json")

        StubProtocol.setReply(.init(status: 200, headers: [:], body: Data(
            #"{"meta":{"id":"tt1112223","type":"series","name":"The Traitors","poster":"https://aio.invalid/poster.jpg","cast":"Claudia Winkleman","videos":[]}}"#.utf8
        )), for: "aio.invalid/meta/series/tt1112223.json")
        StubProtocol.setReply(.init(status: 200, headers: [:], body: Data(
            #"{"meta":{"id":"tt1112223","type":"series","name":"The Traitors","poster":"https://cinemeta.invalid/poster.jpg","videos":[{"id":"tt1112223:1:1","title":"Episode 1","season":1,"episode":1},{"id":"tt1112223:1:2","title":"Episode 2","season":1,"episode":2}]}}"#.utf8
        )), for: "cinemeta.invalid/meta/series/tt1112223.json")

        await StremioManifestDataCache.shared.clear()
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        CinemetaCatalogRepository.setNetworkSessionForTesting(session)
        CinemetaCatalogRepository.clearMetadataCache()
        defer {
            CinemetaCatalogRepository.setNetworkSessionForTesting(nil)
            CinemetaCatalogRepository.clearMetadataCache()
            for key in settingsKeys {
                if let value = saved[key] ?? nil { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }

        let meta = try await CinemetaCatalogRepository().getMetadata(id: "tt1112223", type: "tv")
        XCTAssertEqual(meta.posterUrl, "https://aio.invalid/poster.jpg")
        XCTAssertEqual(meta.cast, ["Claudia Winkleman"])
        XCTAssertEqual(meta.videos?.count, 2)
        XCTAssertEqual(meta.videos?.first?.title, "Episode 1")
        XCTAssertTrue(CinemetaCatalogRepository().isCachedFullMetadata(id: "tt1112223"))

        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        await StremioManifestDataCache.shared.clear()
    }

    func testSecondaryProfileWithoutTmdbKeyResolvesEpisodesFromUpstreamCinemeta() async throws {
        let aioManifest = "https://aio.invalid/manifest.json"
        let profileID = "secondary-parity-\(UUID().uuidString)"
        let previousProfileID = ProfileSettings.activeProfileID
        let previousIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)

        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        let defaults = ProfileSettings.current
        defaults.set("[{\"url\":\"\(aioManifest)\",\"enabled\":true}]", forKey: SettingsKey.streamAddonManifestStates)
        defaults.set(aioManifest, forKey: SettingsKey.streamAddonManifestURLs)
        defaults.set(aioManifest, forKey: SettingsKey.streamAddonManifestURL)
        defaults.set(false, forKey: SettingsKey.cinemetaDisabled)

        StubProtocol.setReply(.init(status: 200, headers: [:], body: Data(
            #"{"id":"aiometadata","name":"AIO Metadata","types":["series"],"idPrefixes":["tmdb:","tt"],"resources":["meta"],"catalogs":[]}"#.utf8
        )), for: "aio.invalid/manifest.json")
        StubProtocol.setReply(.init(status: 200, headers: [:], body: Data(
            #"{"meta":{"id":"tmdb:54321","imdb_id":"tt5432100","type":"series","name":"Pushpaka Vimanam","cast":["Actor One"]}}"#.utf8
        )), for: "aio.invalid/meta/series/tmdb:54321.json")
        StubProtocol.setReply(.init(status: 200, headers: [:], body: Data(
            #"{"meta":{"id":"tt5432100","type":"series","name":"Pushpaka Vimanam","videos":[{"id":"tt5432100:1:1","title":"Episode 1","season":1,"episode":1}]}}"#.utf8
        )), for: "v3-cinemeta.strem.io/meta/series/tt5432100.json")

        await StremioManifestDataCache.shared.clear()
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        CinemetaCatalogRepository.setNetworkSessionForTesting(session)
        CinemetaCatalogRepository.clearMetadataCache()
        defer {
            CinemetaCatalogRepository.setNetworkSessionForTesting(nil)
            CinemetaCatalogRepository.clearMetadataCache()
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousIsPrimary)
            } else {
                ProfileSettings.clearActiveProfile()
            }
        }

        let meta = try await CinemetaCatalogRepository().getMetadata(id: "tmdb:54321", type: "series")
        XCTAssertEqual(meta.id, "tmdb:54321")
        XCTAssertEqual(meta.imdbId, "tt5432100")
        XCTAssertEqual(meta.cast, ["Actor One"])
        XCTAssertEqual(meta.videos?.count, 1)
        XCTAssertEqual(meta.videos?.first?.season, 1)
        XCTAssertEqual(meta.videos?.first?.episode, 1)

        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        await StremioManifestDataCache.shared.clear()
    }

    func testEpisodeLessSeriesMetadataIsNotMarkedAsFullInMemoryCache() async throws {
        let aioManifest = "https://aio.invalid/manifest.json"
        let defaults = ProfileSettings.current
        var saved: [String: Any?] = [:]
        for key in settingsKeys { saved[key] = defaults.object(forKey: key) }

        defaults.set("[{\"url\":\"\(aioManifest)\",\"enabled\":true}]", forKey: SettingsKey.streamAddonManifestStates)
        defaults.set(aioManifest, forKey: SettingsKey.streamAddonManifestURLs)
        defaults.set(aioManifest, forKey: SettingsKey.streamAddonManifestURL)
        defaults.set(true, forKey: SettingsKey.cinemetaDisabled)

        StubProtocol.setReply(.init(status: 200, headers: [:], body: Data(
            #"{"id":"aiometadata","name":"AIO Metadata","types":["series"],"idPrefixes":["tt"],"resources":["meta"],"catalogs":[]}"#.utf8
        )), for: "aio.invalid/manifest.json")
        StubProtocol.setReply(.init(status: 200, headers: [:], body: Data(
            #"{"meta":{"id":"tt8889990","type":"series","name":"Incomplete Show"}}"#.utf8
        )), for: "aio.invalid/meta/series/tt8889990.json")

        await StremioManifestDataCache.shared.clear()
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        CinemetaCatalogRepository.setNetworkSessionForTesting(session)
        CinemetaCatalogRepository.clearMetadataCache()
        defer {
            CinemetaCatalogRepository.setNetworkSessionForTesting(nil)
            CinemetaCatalogRepository.clearMetadataCache()
            for key in settingsKeys {
                if let value = saved[key] ?? nil { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }

        let repo = CinemetaCatalogRepository()
        let meta = try await repo.getMetadata(id: "tt8889990", type: "series")
        XCTAssertNil(meta.videos)
        XCTAssertFalse(repo.isCachedFullMetadata(id: "tt8889990"))

        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        await StremioManifestDataCache.shared.clear()
    }
}
