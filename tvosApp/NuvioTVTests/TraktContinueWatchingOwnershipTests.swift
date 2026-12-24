import XCTest
@testable import NuvioTV

final class TraktContinueWatchingOwnershipTests: XCTestCase {
    private var profileA = ""
    private var profileB = ""
    private var previousSettingsProfileID: String?
    private var previousSettingsProfileIsPrimary = false
    private var previousContinueWatchingProfileID: String?

    override func setUp() {
        super.setUp()
        previousSettingsProfileID = ProfileSettings.activeProfileID
        previousSettingsProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        previousContinueWatchingProfileID = ContinueWatchingStore.activeProfileId
        profileA = "trakt-cw-a-\(UUID().uuidString)"
        profileB = "trakt-cw-b-\(UUID().uuidString)"
        activate(profileA)
    }

    override func tearDown() async throws {
        await MainActor.run {
            for profileID in [profileA, profileB] {
                activate(profileID)
                TraktProgressService.forgetLocalPlayback(meta: checkpointMeta, notify: false)
                TraktProgressService.forgetLocalPlayback(meta: remoteMeta, notify: false)
                Self.removeProfileDefaultsAndProviderCredentialMarkers(for: profileID)
            }
            ContinueWatchingStore.setActiveProfile(previousContinueWatchingProfileID)
            if let previousSettingsProfileID {
                ProfileSettings.setActiveProfile(previousSettingsProfileID, isPrimary: previousSettingsProfileIsPrimary)
            } else {
                ProfileSettings.clearActiveProfile()
            }
        }
        try await super.tearDown()
    }

    @MainActor
    func testOldProfileResultsCannotMergeNewProfileCheckpointsOrPublishSnapshot() {
        let context = capture()
        activate(profileB)
        seedCheckpoint()

        let result = TraktProgressService.finalizeContinueWatchingFetch(
            [remoteConfirmation(), item(meta: remoteMeta)], context: context
        )

        XCTAssertNil(result)
        XCTAssertEqual(current(checkpointMeta)?.position, 300)
        XCTAssertNil(current(remoteMeta))
    }

    @MainActor
    func testSettingsProfileSwitchAloneRejectsResultsBeforeCheckpointReconciliation() {
        let context = capture()
        seedCheckpoint()
        ProfileSettings.setActiveProfile(profileB, isPrimary: false)

        XCTAssertNil(TraktProgressService.finalizeContinueWatchingFetch(
            [remoteConfirmation(), item(meta: remoteMeta)], context: context
        ))
        XCTAssertEqual(current(checkpointMeta)?.position, 300)
        XCTAssertNil(current(remoteMeta))
    }

    @MainActor
    func testSourceSwitchRejectsDisplayedResultsBeforeCheckpointReconciliation() {
        let context = capture()
        seedCheckpoint()
        ProfileSettings.current.set(TraktWatchProgressSource.nuvioSync.rawValue,
                                    forKey: SettingsKey.traktWatchProgressSource)

        XCTAssertNil(TraktProgressService.finalizeContinueWatchingFetch(
            [remoteConfirmation(), item(meta: remoteMeta)], context: context
        ))
        XCTAssertEqual(current(checkpointMeta)?.position, 300)
        XCTAssertNil(current(remoteMeta))
    }

    @MainActor
    func testRemoteGuideReleaseDateWinsWhenLocalCheckpointOwnsPlayback() throws {
        let contentID = "cw-guide-release-\(profileA)"
        let localReleased = "2099-01-01"
        let remoteReleased = "2025-02-03"
        let localMeta = releaseSeriesMeta(id: contentID, released: localReleased)
        let remoteMeta = releaseSeriesMeta(id: contentID, released: remoteReleased)
        TraktProgressService.recordLocalPlayback(
            meta: localMeta,
            position: 300,
            duration: 1_000,
            season: 1,
            episode: 2,
            source: .trakt,
            notify: false
        )
        defer { TraktProgressService.forgetLocalPlayback(meta: localMeta, notify: false) }
        let remote = ContinueWatchingItem(
            meta: remoteMeta,
            streamUrl: "",
            position: 100,
            duration: 1_000,
            lastWatchedAt: Date(),
            season: 1,
            episode: 2,
            released: remoteReleased
        )

        let result = try XCTUnwrap(TraktProgressService.mergingLocalPlaybackCheckpoints(
            into: [remote],
            source: .trakt,
            profileId: profileA,
            limit: nil
        ).first)

        XCTAssertEqual(result.position, 300, "The local checkpoint still owns playback position")
        XCTAssertEqual(result.released, remoteReleased)
        XCTAssertEqual(result.meta.videos?.first?.released, remoteReleased)
    }

    @MainActor
    func testInvalidRemoteGuideReleaseFallsBackToValidLocalGuideDate() throws {
        let contentID = "cw-guide-release-fallback-\(profileA)"
        let localReleased = "2024-06-12"
        let localMeta = releaseSeriesMeta(id: contentID, released: localReleased)
        let remoteMeta = releaseSeriesMeta(id: contentID, released: "invalid date")
        TraktProgressService.recordLocalPlayback(
            meta: localMeta,
            position: 300,
            duration: 1_000,
            season: 1,
            episode: 2,
            source: .trakt,
            notify: false
        )
        defer { TraktProgressService.forgetLocalPlayback(meta: localMeta, notify: false) }
        let remote = ContinueWatchingItem(
            meta: remoteMeta,
            streamUrl: "",
            position: 100,
            duration: 1_000,
            lastWatchedAt: Date(),
            season: 1,
            episode: 2,
            released: "also invalid"
        )

        let result = try XCTUnwrap(TraktProgressService.mergingLocalPlaybackCheckpoints(
            into: [remote],
            source: .trakt,
            profileId: profileA,
            limit: nil
        ).first)

        XCTAssertEqual(result.position, 300)
        XCTAssertEqual(result.released, localReleased)
        XCTAssertEqual(result.meta.videos?.first?.released, localReleased)
    }

    @MainActor
    func testCurrentProfileResultsStillMergeAndPublish() {
        seedCheckpoint()
        let remote = item(meta: remoteMeta)
        let result = TraktProgressService.finalizeContinueWatchingFetch([remote], context: capture())

        XCTAssertEqual(Set(result?.map { $0.meta.id } ?? []), Set([checkpointMeta.id, remoteMeta.id]))
        XCTAssertEqual(current(checkpointMeta)?.position, 300)
        XCTAssertEqual(current(remoteMeta)?.position, remote.position)
    }

    @MainActor
    func testReadOnlyOverrideReturnsProviderItemsWithoutMergingOrPublishing() {
        seedCheckpoint()
        ProfileSettings.current.set(TraktWatchProgressSource.nuvioSync.rawValue,
                                    forKey: SettingsKey.traktWatchProgressSource)
        let remote = item(meta: remoteMeta)
        let result = TraktProgressService.finalizeContinueWatchingFetch(
            [remote], context: capture(updateDisplayedSnapshot: false)
        )

        XCTAssertEqual(result?.map { $0.meta.id }, [remoteMeta.id])
        XCTAssertEqual(current(checkpointMeta)?.position, 300)
        XCTAssertNil(current(remoteMeta))
    }

    @MainActor
    func testCalendarFetchMergesCheckpointsWithoutReplacingHomeSnapshot() {
        seedCheckpoint()
        let homeMeta = NuvioMeta(id: "cw-home-snapshot-\(profileA)", name: "Home", type: "movie")
        let calendarMeta = NuvioMeta(id: "cw-calendar-result-\(profileA)", name: "Calendar", type: "movie")
        _ = TraktProgressService.finalizeContinueWatchingFetch(
            [item(meta: homeMeta)],
            context: capture()
        )

        let calendarItems = TraktProgressService.finalizeContinueWatchingFetch(
            [item(meta: calendarMeta)],
            context: capture(replaceSnapshot: false)
        )

        XCTAssertEqual(
            Set(calendarItems?.map(\.meta.id) ?? []),
            Set([checkpointMeta.id, calendarMeta.id])
        )
        XCTAssertEqual(current(homeMeta)?.meta.id, homeMeta.id)
        XCTAssertEqual(current(calendarMeta)?.meta.id, calendarMeta.id)
    }

    @MainActor
    func testCalendarConfirmationUpdatesResumeCheckpoint() {
        seedCheckpoint()
        let result = TraktProgressService.finalizeContinueWatchingFetch(
            [remoteConfirmation()], context: capture(replaceSnapshot: false)
        )

        XCTAssertNotNil(result)
        XCTAssertEqual(current(checkpointMeta)?.position, 800)
    }

    @MainActor
    func testCancelledResultCannotReconcileOrPublish() async {
        seedCheckpoint()
        let context = capture()
        let items = [remoteConfirmation(), item(meta: remoteMeta)]
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return TraktProgressService.finalizeContinueWatchingFetch(items, context: context)
        }
        let result = await task.value

        XCTAssertNil(result)
        XCTAssertEqual(current(checkpointMeta)?.position, 300)
        XCTAssertNil(current(remoteMeta))
    }

    @MainActor
    func testHomeMetadataResolutionBackfillsPastTheFirstBatch() async {
        let batchSize = TraktProgressService.homeContinueWatchingBatchSize
        let isVisible: (ContinueWatchingItem) -> Bool = { $0.meta.id != "hidden" }
        let resolved = await TraktProgressService.resolveContinueWatchingMetadata(
            from: Array(0..<(batchSize * 3)),
            batchSize: batchSize
        ) { seed in
            if seed < batchSize - 2 { return nil }
            let id = seed < batchSize ? "hidden" : "home-seed-\(seed / 2)"
            return self.item(meta: NuvioMeta(id: id, name: "Seed", type: "movie"))
        }

        let selected = TraktProgressService.selectContinueWatchingItemsForDisplay(
            resolved ?? [],
            predicate: isVisible
        )
        XCTAssertEqual(selected.map(\.meta.id), (18..<54).map { "home-seed-\($0)" })
    }

    @MainActor
    func testHomeMetadataResolutionContinuesPastAFilledBatch() async {
        var resolvedSeeds: [Int] = []
        let batchSize = TraktProgressService.homeContinueWatchingBatchSize
        let resolved = await TraktProgressService.resolveContinueWatchingMetadata(
            from: Array(0..<100),
            batchSize: batchSize
        ) { seed in
            resolvedSeeds.append(seed)
            return self.item(meta: NuvioMeta(id: "bounded-seed-\(seed)", name: "Seed", type: "movie"))
        }

        XCTAssertEqual(resolved?.count, 100)
        XCTAssertEqual(resolvedSeeds.sorted(), Array(0..<100))
    }

    @MainActor
    func testBackfilledHomeItemsRemainAvailableForDetailsResumeLookup() {
        let now = Date()
        let items = (0..<36).map { seed in
            item(
                meta: NuvioMeta(id: "resume-seed-\(seed)", name: "Seed \(seed)", type: "movie"),
                date: now.addingTimeInterval(Double(-seed))
            )
        }
        let displayed = TraktProgressService.finalizeContinueWatchingFetch(
            items,
            context: capture(),
            displayPredicate: { item in
                guard let seed = Int(item.meta.id.replacingOccurrences(of: "resume-seed-", with: "")) else {
                    return false
                }
                return seed >= 16
            },
            displaySort: { $0 }
        ) ?? []

        XCTAssertEqual(displayed.map(\.meta.id), (16..<36).map { "resume-seed-\($0)" })
        for item in displayed {
            XCTAssertEqual(
                TraktProgressService.currentContinueWatchingItem(for: item.meta, source: .trakt)?.meta.id,
                item.meta.id
            )
        }
    }

    @MainActor
    func testHomeEligibilityAndTitleDedupApplyAfterCheckpointMergeAndWithoutACap() {
        seedCheckpoint()
        let now = Date()
        let visibleItems = (0..<22).map { index in
            item(
                meta: NuvioMeta(id: "home-visible-\(index)", name: "Visible \(index)", type: "movie"),
                date: now.addingTimeInterval(Double(-index))
            )
        }
        let olderDuplicate = item(
            meta: visibleItems[0].meta,
            date: now.addingTimeInterval(-100)
        )
        let result = TraktProgressService.finalizeContinueWatchingFetch(
            [olderDuplicate] + visibleItems,
            context: capture(),
            displayPredicate: { $0.meta.id != self.checkpointMeta.id },
            displaySort: { $0 }
        )

        XCTAssertEqual(result?.count, 22)
        XCTAssertEqual(result?.map(\.meta.id), (0..<22).map { "home-visible-\($0)" })
        XCTAssertFalse(result?.contains { $0.meta.id == checkpointMeta.id } ?? true)
    }

    @MainActor
    func testHomeSelectionKeepsUnfilteredSharedSnapshotCappedAtTwenty() {
        let now = Date()
        let hiddenItems = (0..<4).map { index in
            item(
                meta: NuvioMeta(id: "snapshot-hidden-\(index)", name: "Hidden \(index)", type: "movie"),
                date: now.addingTimeInterval(Double(100 - index))
            )
        }
        let visibleItems = (0..<20).map { index in
            item(
                meta: NuvioMeta(id: "snapshot-visible-\(index)", name: "Visible \(index)", type: "movie"),
                date: now.addingTimeInterval(Double(-index))
            )
        }

        let result = TraktProgressService.finalizeContinueWatchingFetch(
            hiddenItems + visibleItems,
            context: capture(),
            displayPredicate: { $0.meta.id.hasPrefix("snapshot-visible-") }
        )
        let sharedSnapshot = TraktProgressService.currentContinueWatchingItems(source: .trakt)

        XCTAssertEqual(result?.count, 20)
        XCTAssertEqual(sharedSnapshot?.count, 20)
        XCTAssertTrue(sharedSnapshot?.contains { $0.meta.id == "snapshot-hidden-0" } ?? false)
        XCTAssertFalse(result?.contains { $0.meta.id == "snapshot-hidden-0" } ?? true)
    }

    @MainActor
    func testSeparateUpcomingSelectionSortsUpcomingInTheCombinedPool() {
        let now = Date()
        let releasedItems = (0..<20).map { index in
            item(
                meta: NuvioMeta(id: "released-\(index)", name: "Released \(index)", type: "movie"),
                date: now.addingTimeInterval(Double(-100 - index))
            )
        }
        let upcoming = ContinueWatchingItem(
            meta: NuvioMeta(id: "upcoming-show", name: "Upcoming", type: "series"),
            streamUrl: "",
            position: 1,
            duration: 1_800,
            lastWatchedAt: now,
            season: 1,
            episode: 2,
            released: "2099-01-01",
            isUpNext: true
        )
        let selected = TraktProgressService.selectContinueWatchingItemsForDisplay(
            releasedItems + [upcoming],
            predicate: { _ in true },
            sort: {
                TraktProgressService.sortContinueWatchingForDisplaySelection(
                    $0,
                    preference: "Separate Upcoming Row"
                )
            }
        )

        XCTAssertEqual(selected.count, 21)
        XCTAssertEqual(selected.first?.meta.id, upcoming.meta.id)
    }

    func testWatchedShowsFetchesAllPagesUsingPaginationHeader() async {
        let context = makePaginatedService()
        defer { context.cleanup() }
        TraktWatchedShowsStubURLProtocol.responder = { request in
            switch Self.pageNumber(from: request) {
            case 1:
                return (
                    200,
                    ["X-Pagination-Page": "1", "X-Pagination-Page-Count": "3, 3"],
                    Self.watchedShowsJSON([("tt0000001", "Show 1")])
                )
            case 2:
                return (
                    200,
                    ["X-Pagination-Page": "2", "X-Pagination-Page-Count": "3, 3"],
                    Self.watchedShowsJSON([("tt0000002", "Show 2")])
                )
            case 3:
                return (
                    200,
                    ["X-Pagination-Page": "3", "X-Pagination-Page-Count": "3, 3"],
                    Self.watchedShowsJSON([("tt0000003", "Show 3")])
                )
            default:
                return (500, [:], Data())
            }
        }

        let result = await TraktProgressService.fetchWatchedShows(service: context.service)

        guard case .complete(let shows) = result else {
            return XCTFail("Expected complete multi-page result")
        }
        XCTAssertEqual(shows.compactMap { $0.show?.ids?.imdb }, ["tt0000001", "tt0000002", "tt0000003"])
        XCTAssertEqual(
            TraktWatchedShowsStubURLProtocol.capturedPaths(),
            [
                "/sync/watched/shows?page=1&limit=250&extended=progress",
                "/sync/watched/shows?page=2&limit=250&extended=progress",
                "/sync/watched/shows?page=3&limit=250&extended=progress"
            ]
        )
    }

    func testWatchedShowsWithoutPageCountHeaderContinuesUntilEmptyPage() async {
        let context = makePaginatedService()
        defer { context.cleanup() }
        TraktWatchedShowsStubURLProtocol.responder = { request in
            switch Self.pageNumber(from: request) {
            case 1:
                return (200, [:], Self.watchedShowsJSON([("tt0000011", "Show 11")]))
            case 2:
                return (200, [:], Self.watchedShowsJSON([("tt0000012", "Show 12")]))
            default:
                return (200, [:], Data("[]".utf8))
            }
        }

        let result = await TraktProgressService.fetchWatchedShows(service: context.service)

        guard case .complete(let shows) = result else {
            return XCTFail("Expected complete result terminating on empty page")
        }
        XCTAssertEqual(shows.compactMap { $0.show?.ids?.imdb }, ["tt0000011", "tt0000012"])
        XCTAssertEqual(
            TraktWatchedShowsStubURLProtocol.capturedPaths(),
            [
                "/sync/watched/shows?page=1&limit=250&extended=progress",
                "/sync/watched/shows?page=2&limit=250&extended=progress",
                "/sync/watched/shows?page=3&limit=250&extended=progress"
            ]
        )
    }

    func testWatchedShowsDistinguishesFirstPageAndSubsequentPageFailures() async {
        let context = makePaginatedService()
        defer { context.cleanup() }

        TraktWatchedShowsStubURLProtocol.responder = { _ in
            (500, [:], Data(#"{"error":"boom"}"#.utf8))
        }
        let firstPageResult = await TraktProgressService.fetchWatchedShows(service: context.service)
        guard case .failedFirstPage = firstPageResult else {
            return XCTFail("Expected .failedFirstPage when page 1 fails")
        }

        TraktWatchedShowsStubURLProtocol.reset()
        TraktWatchedShowsStubURLProtocol.responder = { request in
            if Self.pageNumber(from: request) == 1 {
                return (
                    200,
                    ["X-Pagination-Page-Count": "2"],
                    Self.watchedShowsJSON([("tt0000021", "Show 21")])
                )
            }
            return (500, [:], Data(#"{"error":"boom"}"#.utf8))
        }
        let secondPageResult = await TraktProgressService.fetchWatchedShows(service: context.service)
        guard case .failedSubsequentPage = secondPageResult else {
            return XCTFail("Expected .failedSubsequentPage when page 2 fails")
        }
    }

    func testWatchedShowsCancellationStopsBeforeIssuingRequests() async {
        let context = makePaginatedService()
        defer { context.cleanup() }
        TraktWatchedShowsStubURLProtocol.responder = { _ in
            (200, ["X-Pagination-Page-Count": "2"], Self.watchedShowsJSON([("tt0000031", "Show 31")]))
        }

        let cancelledTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await TraktProgressService.fetchWatchedShows(service: context.service)
        }
        let result = await cancelledTask.value

        guard case .failedFirstPage = result else {
            return XCTFail("Expected .failedFirstPage when cancelled before page 1")
        }
        XCTAssertTrue(TraktWatchedShowsStubURLProtocol.capturedPaths().isEmpty)
    }

    private func makePaginatedService() -> (service: TraktAuthService, cleanup: () -> Void) {
        let testProfileID = "trakt-watched-pages-\(UUID().uuidString)"
        let suiteName = "nuvio.tv.profile.settings.\(testProfileID)"
        let previousProfileID = ProfileSettings.activeProfileID
        let previousIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        ProfileSettings.setActiveProfile(testProfileID, isPrimary: false)
        let store = ProfileSettings.current
        store.set("test-client-id", forKey: SettingsKey.traktClientID)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "test-access",
                tokenType: "Bearer",
                expiresIn: 7_776_000,
                refreshToken: "test-refresh",
                createdAt: Int(Date().timeIntervalSince1970)
            ),
            clientID: "test-client-id",
            store: store
        )
        store.set(true, forKey: SettingsKey.traktConnected)
        TraktWatchedShowsStubURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TraktWatchedShowsStubURLProtocol.self]
        let service = TraktAuthService(session: URLSession(configuration: config), store: store)
        let cleanup = {
            TraktWatchedShowsStubURLProtocol.reset()
            TraktKeychainStorage.shared.removeSession(for: testProfileID)
            TraktKeychainStorage.shared.setClientID(nil, for: testProfileID)
            Self.removeProfileDefaultsAndProviderCredentialMarkers(for: testProfileID)
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousIsPrimary)
            } else {
                ProfileSettings.clearActiveProfile()
            }
        }
        return (service, cleanup)
    }

    private static func removeProfileDefaultsAndProviderCredentialMarkers(for profileID: String) {
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        for key in ProviderCredentialStore.keys {
            let account = "\(profileID):\(key)"
            UserDefaults.standard.removeObject(
                forKey: "nuvio.tv.security.providerCredentialDeletionPending.\(account)"
            )
            UserDefaults.standard.removeObject(
                forKey: "nuvio.tv.security.providerCredentialExplicitlyCleared.\(account)"
            )
        }
    }

    private static func pageNumber(from request: URLRequest) -> Int {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = components.queryItems?.first(where: { $0.name == "page" })?.value,
              let page = Int(raw) else { return -1 }
        return page
    }

    private static func watchedShowsJSON(_ shows: [(imdb: String, title: String)]) -> Data {
        let payload = shows.map { show in
            [
                "last_watched_at": "2026-12-01T12:00:00.000Z",
                "show": [
                    "title": show.title,
                    "ids": ["imdb": show.imdb]
                ],
                "seasons": [
                    [
                        "number": 1,
                        "episodes": [
                            ["number": 1, "plays": 1, "last_watched_at": "2026-12-01T12:00:00.000Z"]
                        ]
                    ]
                ]
            ] as [String: Any]
        }
        return try! JSONSerialization.data(withJSONObject: payload)
    }

    @MainActor
    private func capture(
        updateDisplayedSnapshot: Bool = true,
        replaceSnapshot: Bool = true
    ) -> TraktProgressService.ContinueWatchingFetchContext {
        TraktProgressService.ContinueWatchingFetchContext(source: .trakt,
                                                       updateDisplayedSnapshot: updateDisplayedSnapshot,
                                                       replaceSnapshot: replaceSnapshot)
    }

    private var checkpointMeta: NuvioMeta { NuvioMeta(id: "cw-checkpoint-\(profileA)", name: "Local", type: "movie") }
    private var remoteMeta: NuvioMeta { NuvioMeta(id: "cw-remote-\(profileA)", name: "Remote", type: "movie") }

    private func releaseSeriesMeta(id: String, released: String) -> NuvioMeta {
        NuvioMeta(
            id: id,
            name: "Guide Release",
            type: "series",
            videos: [NuvioVideo(
                id: "\(id):1:2",
                title: "Episode 2",
                season: 1,
                episode: 2,
                thumbnail: nil,
                overview: nil,
                released: released,
                rating: nil
            )]
        )
    }

    private func activate(_ profileID: String) {
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        ContinueWatchingStore.setActiveProfile(profileID)
        ProfileSettings.current.set(TraktWatchProgressSource.trakt.rawValue,
                                    forKey: SettingsKey.traktWatchProgressSource)
    }

    @MainActor
    private func seedCheckpoint() {
        TraktProgressService.recordLocalPlayback(meta: checkpointMeta, position: 300, duration: 1000,
                                                season: nil, episode: nil, source: .trakt, notify: false)
    }

    private func item(meta: NuvioMeta, position: Double = 100, date: Date = Date()) -> ContinueWatchingItem {
        ContinueWatchingItem(meta: meta, streamUrl: "", position: position, duration: 1000,
                             lastWatchedAt: date, season: nil, episode: nil)
    }

    private func remoteConfirmation() -> ContinueWatchingItem {
        // If stale reconciliation runs, this newer/further row removes the
        // current profile's local checkpoint as server-confirmed progress.
        item(meta: checkpointMeta, position: 800, date: Date().addingTimeInterval(60))
    }

    @MainActor
    private func current(_ meta: NuvioMeta) -> ContinueWatchingItem? {
        TraktProgressService.currentContinueWatchingItem(for: meta, source: .trakt)
    }
}

private final class TraktWatchedShowsStubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var paths: [String] = []
    private static var responderStorage: ((URLRequest) -> (Int, [String: String], Data))?

    static var responder: ((URLRequest) -> (Int, [String: String], Data))? {
        get { lock.withLock { responderStorage } }
        set { lock.withLock { responderStorage = newValue } }
    }

    static func reset() {
        lock.withLock {
            paths = []
            responderStorage = nil
        }
    }

    static func capturedPaths() -> [String] {
        lock.withLock { paths }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let pathWithQuery: String = {
            guard let url = request.url else { return "" }
            if let query = url.query, !query.isEmpty {
                return "\(url.path)?\(query)"
            }
            return url.path
        }()
        let handler: ((URLRequest) -> (Int, [String: String], Data))? = Self.lock.withLock {
            Self.paths.append(pathWithQuery)
            return Self.responderStorage
        }
        let (status, extraHeaders, data) = handler?(request) ?? (200, [:], Data("[]".utf8))
        var headers = ["Content-Type": "application/json"]
        for (key, value) in extraHeaders {
            headers[key] = value
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
