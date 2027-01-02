import XCTest
@testable import NuvioTV

final class TorrentStreamTests: XCTestCase {
    func testASecondReaderHasAnAddressOfItsOwn() throws {
        let stream = try XCTUnwrap(URL(string: "http://127.0.0.1:8888/torrent/5B0E7C2A")), aside = try XCTUnwrap(TorrentStreamServer.asideURL(for: stream))
        XCTAssertEqual(aside.absoluteString, "http://127.0.0.1:8888/torrent/5B0E7C2A/aside")
        XCTAssertTrue(TorrentStreamServer.isStreamURL(aside))
        XCTAssertNil(TorrentStreamServer.asideURL(for: aside))
        XCTAssertNil(try TorrentStreamServer.asideURL(for: XCTUnwrap(URL(string: "https://example.com/torrent/5B0E7C2A"))))
    }

    private var testStore: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "test.torrent.stream.\(UUID().uuidString)"
        testStore = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        testStore.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testStreamTorrentDetection() {
        let torrentStream = NuvioStream(
            url: nil,
            name: "Torrentio 4K",
            description: "4K | 12.5 GB",
            addonName: "Torrentio",
            infoHash: "0123456789abcdef0123456789abcdef01234567"
        )
        XCTAssertTrue(torrentStream.isTorrentStream)
        XCTAssertTrue(torrentStream.isDebridResolvable)

        let directStream = NuvioStream(
            url: "https://example.com/video.mp4",
            name: "Direct Stream",
            description: "1080p",
            addonName: "HTTP"
        )
        XCTAssertFalse(directStream.isTorrentStream)
        XCTAssertFalse(directStream.isDebridResolvable)

        let emptyUrlStream = NuvioStream(
            url: "",
            name: "Empty URL",
            description: "No URL or hash",
            addonName: nil
        )
        XCTAssertFalse(emptyUrlStream.isTorrentStream)
    }

    func testTorrentSettingsDefaultsAndMutations() {
        XCTAssertFalse(TorrentSettings.isEnabled(store: testStore))
        XCTAssertFalse(TorrentSettings.hasConsent(store: testStore))
        XCTAssertFalse(TorrentSettings.hideStats(store: testStore))
        XCTAssertEqual(TorrentSettings.defaultCacheLimitGB, 10.0)
        XCTAssertEqual(TorrentSettings.cacheLimitGB(store: testStore), TorrentSettings.defaultCacheLimitGB)

        TorrentSettings.setEnabled(false, store: testStore)
        XCTAssertFalse(TorrentSettings.isEnabled(store: testStore))

        TorrentSettings.setEnabled(true, store: testStore)
        XCTAssertFalse(TorrentSettings.isEnabled(store: testStore), "P2P must stay disabled until consent is accepted")

        TorrentSettings.setConsentAccepted(true, store: testStore)
        XCTAssertTrue(TorrentSettings.isEnabled(store: testStore))

        TorrentSettings.setHideStats(true, store: testStore)
        XCTAssertTrue(TorrentSettings.hideStats(store: testStore))

        TorrentSettings.setCacheLimitGB(8.0, store: testStore)
        XCTAssertEqual(TorrentSettings.cacheLimitGB(store: testStore), 8.0)
    }

    func testTorrentCacheLimitBoundsRestoredValuesWithoutRewritingThem() {
        let cases: [(stored: Double, expected: Double)] = [
            (-1, TorrentSettings.defaultCacheLimitGB),
            (0, TorrentSettings.defaultCacheLimitGB),
            (0.5, 2),
            (2, 2),
            (8.5, 8.5),
            (40, 40),
            (41, 40),
            (.greatestFiniteMagnitude, 40)
        ]

        for sample in cases {
            testStore.set(sample.stored, forKey: SettingsKey.p2pCacheLimitGB)
            XCTAssertEqual(TorrentSettings.cacheLimitGB(store: testStore), sample.expected)
            XCTAssertEqual(testStore.double(forKey: SettingsKey.p2pCacheLimitGB), sample.stored)
        }
    }

    func testTorrentSourceParserNormalizesMagnetAndTorrentURLs() {
        let hash = "ABCDEF0123456789ABCDEF0123456789ABCDEF01"

        let magnet = TorrentSourceParser.parse(
            url: "magnet:?xt=urn:btih:\(hash)&index=4",
            infoHash: nil,
            fileIdx: nil
        )
        XCTAssertNil(magnet.directURL)
        XCTAssertEqual(magnet.infoHash, hash.lowercased())
        XCTAssertEqual(magnet.fileIdx, 4)

        let torrent = TorrentSourceParser.parse(
            url: "torrent://\(hash)/2",
            infoHash: nil,
            fileIdx: nil
        )
        XCTAssertNil(torrent.directURL)
        XCTAssertEqual(torrent.infoHash, hash.lowercased())
        XCTAssertEqual(torrent.fileIdx, 2)

        let direct = TorrentSourceParser.parse(
            urls: ["magnet:?xt=urn:btih:\(hash)", "https://example.com/video.mkv"],
            infoHash: nil,
            fileIdx: nil
        )
        XCTAssertEqual(direct.directURL, "https://example.com/video.mkv")
        XCTAssertEqual(direct.infoHash, hash.lowercased())
    }

    func testTorrentSourceParserStripsTrackerPrefixesAndInvalidHints() {
        XCTAssertEqual(
            TorrentSourceParser.normalizedTrackers([
                "tracker:udp://tracker.example/announce",
                "https://tracker.example/http",
                "dht://router.example",
                "tracker:udp://tracker.example/announce"
            ]),
            ["udp://tracker.example/announce", "https://tracker.example/http"]
        )
    }

    func testStreamDTOUsesClientResolveTorrentMetadata() throws {
        let hash = "0123456789abcdef0123456789abcdef01234567"
        let payload = """
            {
              "clientResolve": {
                "magnetUri": "magnet:?xt=urn:btih:\(hash)",
                "fileIdx": 3,
                "sources": ["tracker:udp://tracker.example/announce"],
                "filename": "Episode.mkv"
              }
            }
            """
        let data = Data(payload.utf8)

        let raw = try JSONDecoder().decode(StreamAddonStreamDTO.self, from: data)
        let stream = try XCTUnwrap(raw.toNuvioStream(addonName: "Resolver"))

        XCTAssertNil(stream.url)
        XCTAssertEqual(stream.infoHash, hash)
        XCTAssertEqual(stream.fileIdx, 3)
        XCTAssertEqual(stream.sources, ["udp://tracker.example/announce"])
        XCTAssertEqual(stream.filename, "Episode.mkv")
        XCTAssertTrue(stream.isTorrentStream)
    }

    func testMagnetKeepsTrackersWithAQuery() throws {
        let tracker = "https://tracker.example/announce?key=1&user=2"
        let magnet = TorrentSession.buildMagnetURI(infoHash: String(repeating: "A", count: 40), trackers: [tracker])
        let items = try XCTUnwrap(URLComponents(string: magnet)?.queryItems)
        XCTAssertEqual(items.first?.value, "urn:btih:" + String(repeating: "a", count: 40))
        XCTAssertEqual(items.dropFirst().first?.value, tracker)
        XCTAssertTrue(items.dropFirst().allSatisfy { $0.name == "tr" })
    }

    func testSwarmStatsFormatting() {
        var stats = SwarmStats()
        stats.downloadRate = 500
        XCTAssertEqual(stats.downloadRateFormatted, "500 B/s")

        stats.downloadRate = 512 * 1024
        XCTAssertEqual(stats.downloadRateFormatted, "512 KB/s")

        stats.downloadRate = 5.5 * 1024 * 1024
        XCTAssertEqual(stats.downloadRateFormatted, "5.5 MB/s")
    }

    func testPieceWaiterRegistry() async {
        final class PieceState: @unchecked Sendable {
            private let lock = NSLock()
            private var _hasPiece = false
            var hasPiece: Bool {
                get { lock.lock(); defer { lock.unlock() }; return _hasPiece }
                set { lock.lock(); defer { lock.unlock() }; _hasPiece = newValue }
            }
        }

        let registry = PieceWaiterRegistry()
        let state = PieceState()

        let task = Task {
            await registry.wait(0) { _ in state.hasPiece }
            return true
        }

        // Initially not completed
        try? await Task.sleep(nanoseconds: 20_000_000)
        state.hasPiece = true
        registry.fulfill(0)

        let result = await task.value
        XCTAssertTrue(result)
    }

    func testStreamPickerIncludesTorrentWhenP2PEnabled() {
        let torrentStream = NuvioStream(
            url: nil,
            name: "Torrentio 1080p",
            description: "1080p | 3.2 GB",
            addonName: "Torrentio",
            infoHash: "abcdefabcdefabcdefabcdefabcdefabcdefabcd"
        )

        let streams = [torrentStream]

        // When P2P is disabled (includeDebrid is false)
        let excluded = SmartPlaybackSelector.playableStreams(from: streams, includeDebrid: false)
        XCTAssertEqual(excluded.count, 0)

        // When P2P is enabled (includeDebrid is true)
        let included = SmartPlaybackSelector.playableStreams(from: streams, includeDebrid: true)
        XCTAssertEqual(included.count, 1)
        XCTAssertEqual(included.first?.infoHash, "abcdefabcdefabcdefabcdefabcdefabcdefabcd")
    }

    func testTorrentStartupWatchdogExtendsWhilePiecesArriveAndCapsAtCeiling() {
        var tracker = TorrentStartupWatchdogTracker(
            initialDownloadedBytes: 0,
            maxTotalTimeoutSeconds: 120
        )

        var activeStats = SwarmStats()
        activeStats.connectedSeeds = 17
        activeStats.connectedPeers = 19
        activeStats.downloadRate = 629.5 * 1024
        activeStats.downloadedBytes = 12 * 1024 * 1024

        // Window 1 (30s): pieces actively downloading -> keep waiting.
        if case .waitAnotherWindow = tracker.evaluateWindow(windowSeconds: 30, stats: activeStats) {
            // expected
        } else {
            XCTFail("Expected active swarm to receive another watchdog window at 30s")
        }

        // Window 2 (60s): momentary 0 B/s rate, but total downloaded bytes grew -> keep waiting.
        activeStats.downloadRate = 0
        activeStats.downloadedBytes = 28 * 1024 * 1024
        if case .waitAnotherWindow = tracker.evaluateWindow(windowSeconds: 30, stats: activeStats) {
            // expected
        } else {
            XCTFail("Expected byte progress to keep watchdog waiting at 60s")
        }

        // Window 3 (90s): still downloading blocks inside a large piece (rate > 0, bytes unchanged) -> keep waiting.
        activeStats.downloadRate = 300 * 1024
        if case .waitAnotherWindow = tracker.evaluateWindow(windowSeconds: 30, stats: activeStats) {
            // expected
        } else {
            XCTFail("Expected positive download rate to keep watchdog waiting at 90s")
        }

        // Window 4 (120s): hits maxTotalTimeoutSeconds ceiling -> time out.
        XCTAssertEqual(tracker.evaluateWindow(windowSeconds: 30, stats: activeStats), .timeOut)
    }

    func testTorrentStartupWatchdogTimesOutDeadSwarmImmediatelyAndStalledConnectedSwarmAfterOneGraceWindow() {
        var deadTracker = TorrentStartupWatchdogTracker(initialDownloadedBytes: 0)
        XCTAssertEqual(
            deadTracker.evaluateWindow(windowSeconds: 30, stats: SwarmStats()),
            .timeOut,
            "A swarm with 0 peers, 0 seeds, 0 bytes, and 0 B/s must time out at 30s"
        )

        var connectedTracker = TorrentStartupWatchdogTracker(initialDownloadedBytes: 0)
        var connectedNoBytes = SwarmStats()
        connectedNoBytes.connectedSeeds = 5
        connectedNoBytes.connectedPeers = 8

        // First window with connected peers still unchoking gets one grace window.
        if case .waitAnotherWindow = connectedTracker.evaluateWindow(windowSeconds: 30, stats: connectedNoBytes) {
            // expected
        } else {
            XCTFail("Expected connected swarm to receive one grace window for peer unchoking")
        }

        // Second consecutive window with 0 bytes and 0 rate times out.
        XCTAssertEqual(
            connectedTracker.evaluateWindow(windowSeconds: 30, stats: connectedNoBytes),
            .timeOut,
            "Connected peers delivering zero bytes for two consecutive windows must time out"
        )

        var completeTracker = TorrentStartupWatchdogTracker(initialDownloadedBytes: 500_000_000)
        var completeStats = SwarmStats()
        completeStats.downloadedBytes = 500_000_000
        completeStats.isComplete = true

        // Completed file gets one probe grace window, then times out if player still never starts.
        if case .waitAnotherWindow = completeTracker.evaluateWindow(windowSeconds: 30, stats: completeStats) {
            // expected
        } else {
            XCTFail("Expected completed torrent on disk to receive one probe grace window")
        }
        XCTAssertEqual(completeTracker.evaluateWindow(windowSeconds: 30, stats: completeStats), .timeOut)
    }

    func testTorrentIdentityExclusionAndActiveSessionReuse() {
        let hashUpper = "0123456789ABCDEF0123456789ABCDEF01234567"
        let hashLower = hashUpper.lowercased()
        let otherHash = "fedcba9876543210fedcba9876543210fedcba98"

        let movieIdentity = TorrentStreamIdentity(infoHash: hashUpper, fileIdx: nil, filename: "Movie.1080p.mkv")
        let sameMovieNormalized = TorrentStreamIdentity(infoHash: hashLower, fileIdx: nil, filename: " movie.1080p.mkv ")
        let episode1 = TorrentStreamIdentity(infoHash: hashLower, fileIdx: 0, filename: "Show.S01E01.mkv")
        let episode2 = TorrentStreamIdentity(infoHash: hashLower, fileIdx: 1, filename: "Show.S01E02.mkv")
        let otherMovie = TorrentStreamIdentity(infoHash: otherHash, fileIdx: nil, filename: "Movie.1080p.mkv")

        XCTAssertEqual(movieIdentity, sameMovieNormalized)
        XCTAssertNotEqual(episode1, episode2)
        XCTAssertNotEqual(movieIdentity, otherMovie)

        let playbackURL = URL(string: "http://127.0.0.1:8888/stream/\(UUID().uuidString)")!
        TorrentEngineManager.remember(identity: episode1, playbackURL: playbackURL.absoluteString)

        XCTAssertTrue(
            TorrentEngineManager.isExcluded(
                infoHash: hashUpper,
                fileIdx: 0,
                filename: "Show.S01E01.mkv",
                excludedPlaybackURLs: [playbackURL.absoluteString]
            ),
            "Failed local playback URL must exclude the matching torrent identity on failover"
        )
        XCTAssertFalse(
            TorrentEngineManager.isExcluded(
                infoHash: hashUpper,
                fileIdx: 1,
                filename: "Show.S01E02.mkv",
                excludedPlaybackURLs: [playbackURL.absoluteString]
            ),
            "Excluding one file in a season pack must not exclude another episode in the same torrent"
        )
        XCTAssertFalse(
            TorrentEngineManager.isExcluded(
                infoHash: otherHash,
                fileIdx: 0,
                filename: "Show.S01E01.mkv",
                excludedPlaybackURLs: [playbackURL.absoluteString]
            )
        )

        XCTAssertEqual(
            TorrentEngineManager.shouldReuseActiveSession(
                isStreaming: true,
                hasActiveSession: true,
                activeIdentity: movieIdentity,
                activeStreamURL: playbackURL,
                requestedIdentity: sameMovieNormalized
            ),
            playbackURL,
            "Restarting the exact same active torrent must preserve the existing swarm session"
        )
        XCTAssertNil(
            TorrentEngineManager.shouldReuseActiveSession(
                isStreaming: true,
                hasActiveSession: true,
                activeIdentity: movieIdentity,
                activeStreamURL: playbackURL,
                requestedIdentity: otherMovie
            ),
            "A different torrent must start a fresh session"
        )
        XCTAssertNil(
            TorrentEngineManager.shouldReuseActiveSession(
                isStreaming: false,
                hasActiveSession: true,
                activeIdentity: movieIdentity,
                activeStreamURL: playbackURL,
                requestedIdentity: sameMovieNormalized
            ),
            "An inactive manager must not report a reusable URL"
        )
    }

    @MainActor
    func testPlayerWatchdogKeepsWaitingWhileActiveP2PTorrentDownloadsAndFailsOverWhenDead() async throws {
        let localTorrentURL = URL(string: "http://127.0.0.1:8888/stream/test-active-torrent")!

        // 1. Active torrent making progress across multiple windows must NOT fail over.
        do {
            let coordinator = PlaybackSessionCoordinator(
                engineSettingProvider: { "MPVKit" },
                loadDispatcher: { _, _, _ in }
            )
            let model = PlayerViewModel(sessionCoordinator: coordinator)
            defer { model.shutdown() }

            var pollCount = 0
            var reloadCalls = 0
            model.loadWatchdogSleepNanosecondsOverride = 25_000_000 // 25ms per 30s window
            model.loadWatchdogMaxTorrentTimeoutSeconds = 120
            model.activeTorrentWatchdogStatsProvider = { urlString in
                guard urlString == localTorrentURL.absoluteString else { return nil }
                pollCount += 1
                var stats = SwarmStats()
                stats.connectedSeeds = 17
                stats.connectedPeers = 19
                stats.downloadRate = 629.5 * 1024
                stats.downloadedBytes = Int64(pollCount) * 8 * 1024 * 1024
                return stats
            }
            model.reloadCurrentStream = { _, _ in
                reloadCalls += 1
                return nil
            }

            model.load(
                url: localTorrentURL,
                meta: NuvioMeta(id: "tt6910001", name: "Active Torrent Test", type: "movie"),
                subtitle: "",
                resumeFrom: nil
            )

            // Wait past two 30s windows (60s simulated) — still well below 120s cap.
            try await Task.sleep(nanoseconds: 70_000_000)
            XCTAssertEqual(reloadCalls, 0, "Active P2P torrent must not trigger failover at 30s or 60s")
            XCTAssertGreaterThanOrEqual(pollCount, 3, "Watchdog should have polled active swarm progress across windows")
        }

        // 2. Dead torrent (0 seeds, 0 peers, 0 bytes) must time out after one window and exclude its URL.
        do {
            let coordinator = PlaybackSessionCoordinator(
                engineSettingProvider: { "MPVKit" },
                loadDispatcher: { _, _, _ in }
            )
            let model = PlayerViewModel(sessionCoordinator: coordinator)
            defer { model.shutdown() }

            var excludedOnReload: [String] = []
            let reloadTriggered = expectation(description: "Dead torrent triggers failover")
            model.loadWatchdogSleepNanosecondsOverride = 20_000_000
            model.activeTorrentWatchdogStatsProvider = { urlString in
                guard urlString == localTorrentURL.absoluteString else { return nil }
                return SwarmStats()
            }
            model.reloadCurrentStream = { _, excluded in
                excludedOnReload = excluded
                reloadTriggered.fulfill()
                return nil
            }

            model.load(
                url: localTorrentURL,
                meta: NuvioMeta(id: "tt6910002", name: "Dead Torrent Test", type: "movie"),
                subtitle: "",
                resumeFrom: nil
            )

            await fulfillment(of: [reloadTriggered], timeout: 2.0)
            XCTAssertTrue(excludedOnReload.contains(localTorrentURL.absoluteString))
        }
    }

    func testTorrentStreamServerURLDetection() {
        XCTAssertTrue(TorrentStreamServer.isStreamURL(URL(string: "http://127.0.0.1:8888/torrent/abc-123")))
        XCTAssertTrue(TorrentStreamServer.isStreamURL(URL(string: "http://localhost:8888/torrent/abc-123")))
        XCTAssertTrue(TorrentStreamServer.isStreamURL(URL(string: "http://[::1]:8888/torrent/abc-123")))

        XCTAssertFalse(TorrentStreamServer.isStreamURL(URL(string: "http://127.0.0.1:8888/stream/abc-123")))
        XCTAssertFalse(TorrentStreamServer.isStreamURL(URL(string: "http://127.0.0.1:8888/usenet/abc-123/video.mkv")))
        XCTAssertFalse(TorrentStreamServer.isStreamURL(URL(string: "https://example.com/torrent/abc-123")))
        XCTAssertFalse(TorrentStreamServer.isStreamURL(nil))
    }

    func testPieceWaiterRegistryUnblocksImmediatelyOnTaskCancellation() async {
        let registry = PieceWaiterRegistry()
        let task = Task {
            await registry.wait(42) { _ in false }
            return Task.isCancelled
        }

        try? await Task.sleep(nanoseconds: 20_000_000)
        task.cancel()

        let wasCancelled = await task.value
        XCTAssertTrue(wasCancelled, "Waiter must resume immediately when its Task is cancelled")

        // Fulfilling after cancellation must be a safe no-op.
        registry.fulfill(42)
        registry.fulfillAll()
    }

    func testPiecePriorityPlannerConcurrentPrimaryAndBoundedSecondaryReaders() {
        let pieceLength: Int64 = 2 * 1024 * 1024
        let fileLength: Int64 = 2_000 * 1024 * 1024
        var planner = TorrentPiecePriorityPlanner(
            fileOffset: 0,
            fileLength: fileLength,
            pieceLength: pieceLength
        )
        planner.headAndTailPrimingActive = false

        let primaryStart: Int64 = 345 * 1024 * 1024 // piece 172
        let secondaryStart: Int64 = 231 * 1024 * 1024 // piece 115
        let secondaryEnd: Int64 = secondaryStart + 32 * 1024 * 1024 - 1

        let primaryID = planner.registerReader(rangeStart: primaryStart, rangeEnd: fileLength - 1)
        let diff1 = planner.reconcile(hasPiece: { _ in false })
        XCTAssertEqual(planner.primaryReaderID, primaryID)
        XCTAssertTrue(diff1.updatedPriorities.contains(TorrentPiecePriorityUpdate(piece: 172, priority: 7)))
        XCTAssertTrue(diff1.updatedDeadlines.contains(TorrentPieceDeadlineUpdate(piece: 172, deadlineMs: 0)))
        XCTAssertTrue(diff1.updatedPriorities.contains(TorrentPiecePriorityUpdate(piece: 185, priority: 5)))

        // Opening a bounded 32 MB secondary reader (like Aether's subtitle prefetch) must NOT
        // hijack primary or clear primary's pieces to 0.
        let secondaryID = planner.registerReader(rangeStart: secondaryStart, rangeEnd: secondaryEnd)
        let diff2 = planner.reconcile(hasPiece: { _ in false })
        XCTAssertEqual(planner.primaryReaderID, primaryID)
        XCTAssertTrue(diff2.clearedPriorities.isEmpty, "Secondary reader must not clear primary pieces")
        XCTAssertTrue(diff2.clearedDeadlines.isEmpty, "Secondary reader must not clear primary deadlines")
        XCTAssertTrue(diff2.updatedPriorities.contains(TorrentPiecePriorityUpdate(piece: 115, priority: 6)))
        XCTAssertTrue(diff2.updatedDeadlines.contains(TorrentPieceDeadlineUpdate(piece: 115, deadlineMs: 600)))
        XCTAssertTrue(diff2.updatedPriorities.contains(TorrentPiecePriorityUpdate(piece: 118, priority: 4)))

        // Advancing the secondary reader keeps primary anchored at 172.
        let secondaryPieceChanged = planner.advanceReader(secondaryID, rangePosition: secondaryStart + pieceLength)
        XCTAssertTrue(secondaryPieceChanged)
        let diff3 = planner.reconcile(hasPiece: { _ in false })
        XCTAssertEqual(planner.primaryReaderID, primaryID)
        XCTAssertFalse(diff3.clearedPriorities.contains(172))
        XCTAssertEqual(planner.appliedSchedule[172]?.priority, 7)
        XCTAssertEqual(planner.appliedSchedule[116]?.priority, 6)

        // Unregistering secondary clears only uncompleted secondary pieces; completed and primary pieces remain intact.
        planner.unregisterReader(secondaryID)
        let diff4 = planner.reconcile(hasPiece: { piece in piece == 116 })
        XCTAssertFalse(diff4.clearedPriorities.contains(116), "Completed pieces must not be reset")
        XCTAssertGreaterThan(TorrentPiecePriorityPlanner.backgroundPriority, 0, "What a skip leaves behind must still come")
        XCTAssertTrue(diff4.clearedPriorities.contains(117))
        XCTAssertFalse(diff4.clearedPriorities.contains(172))
        XCTAssertEqual(planner.appliedSchedule[172]?.priority, 7)
    }

    func testPiecePriorityPlannerSeekAndTailReads() {
        let pieceLength: Int64 = 2 * 1024 * 1024
        let fileLength: Int64 = 1_000 * 1024 * 1024
        var planner = TorrentPiecePriorityPlanner(
            fileOffset: 0,
            fileLength: fileLength,
            pieceLength: pieceLength
        )

        let reader1 = planner.registerReader(rangeStart: 20 * 1024 * 1024, rangeEnd: fileLength - 1)
        _ = planner.reconcile(hasPiece: { _ in false })
        XCTAssertEqual(planner.primaryReaderID, reader1)
        // Head and tail priming stay active even after playhead updates.
        XCTAssertEqual(planner.appliedSchedule[0]?.priority, 7)
        XCTAssertEqual(planner.appliedSchedule[0]?.deadlineMs, 0)
        XCTAssertEqual(planner.appliedSchedule[planner.lastPiece]?.priority, 7)
        XCTAssertEqual(planner.appliedSchedule[planner.lastPiece]?.deadlineMs, 500)

        // A tail read in the last 16 MiB must never steal primary from reader1.
        let tailReader = planner.registerReader(rangeStart: fileLength - 4 * 1024 * 1024, rangeEnd: fileLength - 1)
        _ = planner.reconcile(hasPiece: { _ in false })
        XCTAssertEqual(planner.primaryReaderID, reader1)
        XCTAssertEqual(planner.appliedSchedule[planner.lastPiece - 1]?.deadlineMs, 0, "The player waits for it")

        // A newer open-ended non-tail reader (true seek) moves primary while reader1 remains active as secondary.
        let reader2 = planner.registerReader(rangeStart: 500 * 1024 * 1024, rangeEnd: fileLength - 1)
        _ = planner.reconcile(hasPiece: { _ in false })
        XCTAssertEqual(planner.primaryReaderID, reader2)
        XCTAssertEqual(planner.appliedSchedule[250]?.priority, 7)
        XCTAssertEqual(planner.appliedSchedule[10]?.priority, 6)

        // When all readers close, lastPlayheadOffset keeps the seek target window prioritized.
        planner.headAndTailPrimingActive = false
        planner.unregisterReader(reader1)
        planner.unregisterReader(tailReader)
        planner.unregisterReader(reader2)
        _ = planner.reconcile(hasPiece: { _ in false })
        XCTAssertEqual(planner.appliedSchedule[250]?.priority, 7)
        XCTAssertNil(planner.appliedSchedule[10])
    }

    func testPiecePriorityPlannerStartsWithTheBeginningAndTheIndex() {
        let pieceLength: Int64 = 16 * 1024 * 1024
        let fileLength: Int64 = 960 * 1024 * 1024
        var planner = TorrentPiecePriorityPlanner(fileOffset: 0, fileLength: fileLength, pieceLength: pieceLength)
        let last = planner.lastPiece
        var here: Set<Int> = []
        func urgent() -> [Int] { planner.appliedSchedule.filter { $0.value.deadlineMs != nil }.keys.sorted() }

        // The engine takes at once from all pieces with a deadline: only the two a picture needs have one.
        let start = planner.registerReader(rangeStart: 0, rangeEnd: fileLength - 1)
        _ = planner.reconcile(hasPiece: here.contains)
        XCTAssertEqual(urgent(), [0, last])
        XCTAssertEqual(planner.appliedSchedule.filter { $0.value.priority > 5 }.keys.sorted(), [0, last])
        XCTAssertEqual(planner.appliedSchedule[1]?.priority, 5)

        here = [0]
        planner.unregisterReader(start)
        let index = planner.registerReader(rangeStart: fileLength - 1000, rangeEnd: fileLength - 1)
        _ = planner.reconcile(hasPiece: here.contains)
        XCTAssertEqual(urgent(), [last])

        // With both here the film goes on from where the player is.
        here = [0, last]
        planner.unregisterReader(index)
        let film = planner.registerReader(rangeStart: pieceLength, rangeEnd: fileLength - 1)
        _ = planner.reconcile(hasPiece: here.contains)
        XCTAssertEqual(urgent(), [1])
        XCTAssertEqual(planner.appliedSchedule[2]?.priority, 6)
        XCTAssertEqual(planner.appliedSchedule[4]?.priority, 5)

        // Near the end of an episode it isn't the whole rest at once either.
        planner.unregisterReader(film)
        _ = planner.registerReader(rangeStart: pieceLength * 50, rangeEnd: fileLength - 1)
        _ = planner.reconcile(hasPiece: here.contains)
        XCTAssertEqual(urgent(), [50])
        XCTAssertEqual(planner.appliedSchedule[58]?.priority, 5)
    }

    func testPiecePriorityPlannerSendsThePriorityAgainWhenADeadlineGoes() {
        let pieceLength: Int64 = 1024 * 1024
        let fileLength: Int64 = 1_000 * pieceLength
        var planner = TorrentPiecePriorityPlanner(fileOffset: 0, fileLength: fileLength, pieceLength: pieceLength)
        planner.headAndTailPrimingActive = false
        let film = planner.registerReader(rangeStart: 100 * pieceLength, rangeEnd: fileLength - 1)
        _ = planner.reconcile(hasPiece: { _ in false })
        XCTAssertEqual(planner.appliedSchedule[108]?.deadlineMs, 640)

        planner.unregisterReader(film)
        _ = planner.registerReader(rangeStart: 95 * pieceLength, rangeEnd: fileLength - 1)
        let diff = planner.reconcile(hasPiece: { _ in false })
        XCTAssertTrue(diff.clearedDeadlines.contains(108))
        XCTAssertTrue(diff.updatedPriorities.contains(TorrentPiecePriorityUpdate(piece: 108, priority: 5)))
    }

    func testMPVStartupResyncTimeoutBudgetExtendsActiveTorrentAndTimesOutNonTorrentOrDeadSwarm() {
        // Non-torrent stream times out immediately (no extension).
        var nonTorrent = MPVStartupResyncTimeoutBudget(maxTotalTimeoutSeconds: 40)
        XCTAssertEqual(nonTorrent.evaluateTimeout(windowSeconds: 8, torrentStats: nil), .timeOut)

        // Active P2P torrent armed before the initial 8s window extends across multiple prep (8s)
        // and seek (12s) windows up to maxTotalTimeoutSeconds, then times out at the ceiling.
        var active = MPVStartupResyncTimeoutBudget(maxTotalTimeoutSeconds: 32)
        var initial = SwarmStats()
        initial.connectedSeeds = 12
        initial.connectedPeers = 20
        initial.downloadedBytes = 10 * 1024 * 1024
        active.armIfNeeded(stats: initial)

        var progressed = initial
        progressed.downloadedBytes = 18 * 1024 * 1024
        progressed.downloadRate = 1_500_000
        if case .waitAnotherWindow = active.evaluateTimeout(windowSeconds: 8, torrentStats: progressed) {
            // expected
        } else {
            XCTFail("Expected active torrent to extend startup resync preparation at 8s")
        }

        progressed.downloadedBytes = 30 * 1024 * 1024
        if case .waitAnotherWindow = active.evaluateTimeout(windowSeconds: 12, torrentStats: progressed) {
            // expected
        } else {
            XCTFail("Expected active torrent to extend startup resync seek at 20s")
        }

        // At 32s (hits maxTotalTimeoutSeconds == 32), budget expires cleanly.
        XCTAssertEqual(active.evaluateTimeout(windowSeconds: 12, torrentStats: progressed), .timeOut)

        // Reset allows a new seek/load cycle to start fresh.
        active.reset()
        XCTAssertEqual(active.elapsedSeconds, 0)

        // Dead torrent (0 seeds, 0 peers, 0 bytes, 0 rate) times out immediately.
        var dead = MPVStartupResyncTimeoutBudget(maxTotalTimeoutSeconds: 300)
        dead.armIfNeeded(stats: SwarmStats())
        XCTAssertEqual(dead.evaluateTimeout(windowSeconds: 8, torrentStats: SwarmStats()), .timeOut)

        // Completed torrent gets one grace window, then times out.
        var complete = MPVStartupResyncTimeoutBudget(maxTotalTimeoutSeconds: 300)
        var completeStats = SwarmStats()
        completeStats.downloadedBytes = 500_000_000
        completeStats.isComplete = true
        complete.armIfNeeded(stats: completeStats)
        if case .waitAnotherWindow = complete.evaluateTimeout(windowSeconds: 8, torrentStats: completeStats) {
            // expected
        } else {
            XCTFail("Expected completed torrent to receive one grace window")
        }
        XCTAssertEqual(complete.evaluateTimeout(windowSeconds: 8, torrentStats: completeStats), .timeOut)
    }

    @MainActor
    func testPlayerViewModelSkipsFailoverOnMPVStartupResyncErrorAfterFirstFrameRendered() {
        let resyncError = MPVPlayerViewController.startupVideoResyncErrorMessage
        XCTAssertFalse(
            PlayerViewModel.shouldSkipSourceFailoverForRenderedFrame(
                errorMessage: resyncError,
                hasRenderedFirstFrame: false,
                hasFirstFrameReadyForDisplay: false
            )
        )
        XCTAssertTrue(
            PlayerViewModel.shouldSkipSourceFailoverForRenderedFrame(
                errorMessage: resyncError,
                hasRenderedFirstFrame: true,
                hasFirstFrameReadyForDisplay: false
            )
        )
        XCTAssertTrue(
            PlayerViewModel.shouldSkipSourceFailoverForRenderedFrame(
                errorMessage: resyncError,
                hasRenderedFirstFrame: false,
                hasFirstFrameReadyForDisplay: true
            )
        )
        XCTAssertFalse(
            PlayerViewModel.shouldSkipSourceFailoverForRenderedFrame(
                errorMessage: "[mpv] network error",
                hasRenderedFirstFrame: true,
                hasFirstFrameReadyForDisplay: true
            )
        )

        let coordinator = PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer { model.shutdown() }

        var reloadCalls = 0
        model.reloadCurrentStream = { _, _ in
            reloadCalls += 1
            return nil
        }

        let torrentURL = URL(string: "http://127.0.0.1:8888/torrent/resync-test")!
        model.load(
            url: torrentURL,
            meta: NuvioMeta(id: "tt8470001", name: "Resume Torrent Test", type: "movie"),
            subtitle: "",
            resumeFrom: 260
        )

        let engine = TorrentTestPlaybackEngine()
        engine.isPlayerPlaying = true
        engine.isTransportPlaying = true
        engine.hasCoherentTimeSample = true
        engine.hasFirstFrameReadyForDisplay = true
        engine.videoFrameSize = CGSize(width: 1920, height: 1080)
        engine.durationMs = 3_600_000
        engine.positionMs = 260_000

        model.pollForTesting(using: engine)
        XCTAssertTrue(model.hasRenderedFirstFrame)
        XCTAssertEqual(model.status, .playing)

        // If a late startup resync error arrives after the first frame is on screen,
        // PlayerViewModel must NOT trigger silent source failover.
        engine.currentErrorMessage = resyncError
        model.pollForTesting(using: engine)

        XCTAssertEqual(reloadCalls, 0, "Startup resync timeout after first frame must not trigger source failover")
        XCTAssertEqual(model.status, .playing)
    }

    func testTorrentCachePruneCountsFolderSizesAndStopsAtTarget() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("nuvio-torrent-prune-size-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        func makeReleaseFolder(name: String, byteCount: Int, modifiedAt: Date) throws -> URL {
            let folder = tempDir.appendingPathComponent(name, isDirectory: true)
            let sub = folder.appendingPathComponent("Season 1", isDirectory: true)
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
            let file = sub.appendingPathComponent("episode.mkv")
            try Data(repeating: 0xAB, count: byteCount).write(to: file)
            try fm.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: file.path)
            try fm.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: sub.path)
            try fm.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: folder.path)
            return folder
        }

        let now = Date()
        let oldest = try makeReleaseFolder(name: "OldestRelease", byteCount: 200 * 1024, modifiedAt: now.addingTimeInterval(-300))
        let middle = try makeReleaseFolder(name: "MiddleRelease", byteCount: 200 * 1024, modifiedAt: now.addingTimeInterval(-200))
        let newest = try makeReleaseFolder(name: "NewestRelease", byteCount: 200 * 1024, modifiedAt: now.addingTimeInterval(-100))

        let oldestBytes = TorrentSettings.itemDiskUsageAndModificationDate(at: oldest, fileManager: fm).bytes
        let middleBytes = TorrentSettings.itemDiskUsageAndModificationDate(at: middle, fileManager: fm).bytes
        let newestBytes = TorrentSettings.itemDiskUsageAndModificationDate(at: newest, fileManager: fm).bytes
        XCTAssertGreaterThanOrEqual(oldestBytes, 200 * 1024)
        XCTAssertEqual(TorrentSettings.currentCacheSizeBytes(in: tempDir, fileManager: fm), oldestBytes + middleBytes + newestBytes)

        // Limit requires reclaiming only OldestRelease; MiddleRelease and NewestRelease must stay.
        let pruned = TorrentSettings.pruneCacheIfNeeded(
            in: tempDir,
            maxBytes: middleBytes + newestBytes,
            headroomBytes: 0,
            fileManager: fm
        )

        XCTAssertEqual(pruned, oldestBytes)
        XCTAssertFalse(fm.fileExists(atPath: oldest.path), "Oldest folder should be pruned")
        XCTAssertTrue(fm.fileExists(atPath: middle.path), "Middle folder must NOT be pruned once target is reached")
        XCTAssertTrue(fm.fileExists(atPath: newest.path), "Newest folder must NOT be pruned")
    }

    func testTorrentCachePruneExemptsProtectedTorrentAndUsesLatestChildModificationDate() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("nuvio-torrent-prune-protect-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let now = Date()

        // Folder A: top-level directory mtime is old, but its child file was written recently.
        let folderA = tempDir.appendingPathComponent("RecentlyWatchedFolder", isDirectory: true)
        try fm.createDirectory(at: folderA, withIntermediateDirectories: true)
        let fileA = folderA.appendingPathComponent("movie.mkv")
        try Data(repeating: 0x11, count: 160 * 1024).write(to: fileA)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-10)], ofItemAtPath: fileA.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-500)], ofItemAtPath: folderA.path)

        // Folder B: older effective mtime than Folder A.
        let folderB = tempDir.appendingPathComponent("StaleFolder", isDirectory: true)
        try fm.createDirectory(at: folderB, withIntermediateDirectories: true)
        let fileB = folderB.appendingPathComponent("episode.mkv")
        try Data(repeating: 0x22, count: 160 * 1024).write(to: fileB)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-250)], ofItemAtPath: fileB.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-250)], ofItemAtPath: folderB.path)

        // Folder C: oldest of all, but protected as the torrent about to stream.
        let folderC = tempDir.appendingPathComponent("ActiveTorrentPack", isDirectory: true)
        let subC = folderC.appendingPathComponent("Subs", isDirectory: true)
        try fm.createDirectory(at: subC, withIntermediateDirectories: true)
        let fileC = folderC.appendingPathComponent("S01E01.mkv")
        try Data(repeating: 0x33, count: 160 * 1024).write(to: fileC)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-900)], ofItemAtPath: fileC.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-900)], ofItemAtPath: folderC.path)

        let bytesA = TorrentSettings.itemDiskUsageAndModificationDate(at: folderA, fileManager: fm).bytes
        let bytesB = TorrentSettings.itemDiskUsageAndModificationDate(at: folderB, fileManager: fm).bytes
        let bytesC = TorrentSettings.itemDiskUsageAndModificationDate(at: folderC, fileManager: fm).bytes

        // Verify topLevelCacheItemNames resolves symlinked /var vs /private/var and relative paths.
        let resolvedSaveDir = tempDir.resolvingSymlinksInPath()
        let protected = TorrentSettings.topLevelCacheItemNames(
            for: [
                fileC.path,
                resolvedSaveDir.appendingPathComponent("ActiveTorrentPack/Subs/en.srt").path,
                "ActiveSingleFile.mkv",
            ],
            in: tempDir
        )
        XCTAssertEqual(protected, ["ActiveTorrentPack", "ActiveSingleFile.mkv"])

        // Limit allows keeping A + C (or just enough that B must go, while A stays because its child mtime is newest).
        _ = TorrentSettings.pruneCacheIfNeeded(
            in: tempDir,
            maxBytes: bytesA + bytesC,
            headroomBytes: 0,
            protectedItemNames: protected,
            fileManager: fm
        )
        XCTAssertTrue(fm.fileExists(atPath: folderC.path), "Protected active torrent must survive pruning even when oldest")
        XCTAssertFalse(fm.fileExists(atPath: folderB.path), "Unprotected stale folder should be pruned before Folder A")
        XCTAssertTrue(fm.fileExists(atPath: folderA.path), "Folder A with newest child mtime should survive")

        // Even with maxBytes == 1 (forcing every unprotected item out), Folder C must remain intact.
        let prunedRemainder = TorrentSettings.pruneCacheIfNeeded(
            in: tempDir,
            maxBytes: 1,
            headroomBytes: 0,
            protectedItemNames: protected,
            fileManager: fm
        )
        XCTAssertEqual(prunedRemainder, bytesA)
        XCTAssertFalse(fm.fileExists(atPath: folderA.path))
        XCTAssertTrue(fm.fileExists(atPath: folderC.path), "Protected torrent must never be deleted regardless of limit")
        _ = bytesB
    }
}

@MainActor
private final class TorrentTestPlaybackEngine: PlaybackEngineControlling {
    var onPlaybackSuspended: ((Int64, Int64) -> Void)?
    var onFirstFrameReady: (() -> Void)?
    let audioTracks: [PlaybackTrackInfo] = []
    let subtitleTracks: [PlaybackTrackInfo] = []
    var isPlayerLoading = false
    var isPlayerPlaying = false
    var isTransportPlaying = false
    var isPlayerEnded = false
    var isAtEndOfFile = false
    var hasCoherentTimeSample = false
    var hasFirstFrameReadyForDisplay = false
    var durationMs: Int64 = 0
    var positionMs: Int64 = 0
    var bufferedMs: Int64 = 0
    var currentSpeed: Float = 1
    var currentErrorMessage = ""
    var videoFrameSize = CGSize.zero
    var playbackDebugInfo = PlaybackDebugInfo(player: "Test")
    var loadingStepMessage: String?

    func loadFile(_ urlString: String) {}
    func playPlayback() {}
    func pausePlayback() {}
    func seekToMs(_ ms: Int64) {}
    func seekToMs(_ ms: Int64, exact: Bool) {}
    func setSpeed(_ speed: Float) {}
    func setAspectMode(_ mode: PlayerAspectMode) {}
    func setSubtitleDelay(_ seconds: Double) {}
    func setAudioDelay(_ seconds: Double) {}
    func setAudioVolumeGain(dB: Double) {}
    func selectAudio(_ trackId: Int) {}
    func selectSubtitle(_ trackId: Int) {}
    func addSubtitle(_ subtitle: NuvioSubtitle, select: Bool) {}
    func addAudioUrl(_ url: String) {}
    func applySubtitleStyle() {}
    func destroyPlayer() {}
    func refreshPlaybackState() {}
}
