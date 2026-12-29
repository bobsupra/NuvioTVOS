import XCTest
@testable import NuvioTV

final class PlexAutoSyncTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testNeverSyncedServerIsDue() {
        XCTAssertTrue(PlexSessionManager.isSyncDue(lastSyncDate: nil, minimumInterval: 300, now: now))
    }

    func testSyncIsDueOnceTheIntervalHasPassed() {
        let interval = PlexSessionManager.streamListAutoSyncInterval
        XCTAssertFalse(PlexSessionManager.isSyncDue(
            lastSyncDate: now.addingTimeInterval(-(interval - 1)), minimumInterval: interval, now: now))
        XCTAssertTrue(PlexSessionManager.isSyncDue(
            lastSyncDate: now.addingTimeInterval(-interval), minimumInterval: interval, now: now))
    }

    func testReturningToTheAppLooksForNewTitlesWithinMinutes() {
        XCTAssertEqual(PlexSessionManager.foregroundAutoSyncInterval, 15 * 60)
        XCTAssertTrue(PlexSessionManager.isSyncDue(
            lastSyncDate: now.addingTimeInterval(-16 * 60),
            minimumInterval: PlexSessionManager.foregroundAutoSyncInterval,
            now: now))
    }

    func testAFailedSyncWaitsAsLongAsAFinishedOne() {
        let interval = PlexSessionManager.streamListAutoSyncInterval
        // Last finished a day ago, but an attempt failed a minute ago.
        XCTAssertFalse(PlexSessionManager.isSyncDue(
            lastSyncDate: now.addingTimeInterval(-86_400),
            lastAttemptDate: now.addingTimeInterval(-60),
            minimumInterval: interval,
            now: now))
        // Never finished: still waits after an attempt.
        XCTAssertFalse(PlexSessionManager.isSyncDue(
            lastSyncDate: nil, lastAttemptDate: now.addingTimeInterval(-60), minimumInterval: interval, now: now))
        XCTAssertTrue(PlexSessionManager.isSyncDue(
            lastSyncDate: nil, lastAttemptDate: now.addingTimeInterval(-interval), minimumInterval: interval, now: now))
    }

    func testStreamListWaitStaysShort() {
        XCTAssertLessThanOrEqual(PlexSessionManager.streamListSyncWait, 2)
        XCTAssertLessThan(PlexSessionManager.streamListAutoSyncInterval, PlexSessionManager.foregroundAutoSyncInterval)
    }

    /// A server just added picks its movie and TV libraries; one unpicked after
    /// a sync keeps its choice.
    func testANewServerPicksItsVideoLibraries() {
        let fresh = PlexServerConfig(id: "s1", displayName: "Plex")
        XCTAssertTrue(PlexSessionManager.picksVideoLibrariesOnFirstSync(fresh))
        var unpicked = fresh
        unpicked.lastSyncDate = now
        XCTAssertFalse(PlexSessionManager.picksVideoLibrariesOnFirstSync(unpicked))
        let libraries = [
            PlexLibrary(id: "1", name: "Movies", type: "movie"),
            PlexLibrary(id: "2", name: "TV Shows", type: "show"),
            PlexLibrary(id: "3", name: "Music", type: "artist"),
            PlexLibrary(id: "4", name: "Photos", type: "photo"),
        ]
        XCTAssertEqual(PlexSessionManager.videoLibraryIDs(libraries), ["1", "2"])
    }

    /// Nothing indexed here: a restored server that had titles syncs again; one
    /// whose last sync found none, such as only oversized libraries, waits.
    func testAnEmptyIndexHereSyncsAServerThatHadTitles() {
        let restored = PlexServerConfig(
            id: "s1", displayName: "Plex", selectedLibraryIDs: ["1"], lastSyncDate: now, lastSyncTitleCount: 250
        )
        XCTAssertTrue(PlexSessionManager.needsFirstSyncHere(restored, indexedTitles: 0))
        XCTAssertFalse(PlexSessionManager.needsFirstSyncHere(restored, indexedTitles: 250))
        let foundNone = PlexServerConfig(
            id: "s2", displayName: "Plex", selectedLibraryIDs: ["1"], lastSyncDate: now, lastSyncTitleCount: 0
        )
        XCTAssertFalse(PlexSessionManager.needsFirstSyncHere(foundNone, indexedTitles: 0))
        let neverSynced = PlexServerConfig(id: "s3", displayName: "Plex", selectedLibraryIDs: ["1"])
        XCTAssertTrue(PlexSessionManager.needsFirstSyncHere(neverSynced, indexedTitles: 0))
    }

    func testDisabledOrCustomizedServerDoesNotAutoPickLibraries() {
        var disabled = PlexServerConfig(id: "s1", displayName: "Plex")
        disabled.isDisabled = true
        XCTAssertFalse(PlexSessionManager.picksVideoLibrariesOnFirstSync(disabled))

        var customized = PlexServerConfig(id: "s2", displayName: "Plex")
        customized.hasCustomizedLibraries = true
        XCTAssertFalse(PlexSessionManager.picksVideoLibrariesOnFirstSync(customized))
    }

    @MainActor
    func testPlaybackBlocksAutoSyncAndCollectionSyncAndCancelsInFlight() {
        let serverID = "playback-block-\(UUID().uuidString)"
        let server = PlexServerConfig(
            id: serverID, displayName: "Plex", baseURLString: "http://192.168.1.10:32400", selectedLibraryIDs: ["1"]
        )
        let manager = PlexSessionManager.shared
        PlexServerStore.shared.upsert(server)
        manager.setClientForTesting(PlexClient(baseURL: URL(string: server.baseURLString)!, token: "t"), forServerID: serverID)
        manager.setConnectionStateForTesting(.connected(libraries: [PlexLibrary(id: "1", name: "Movies", type: "movie")]), forServerID: serverID)
        defer {
            FullScreenPlayback.shared.update(isOpen: false)
            manager.disconnect(server)
            PlexServerStore.shared.remove(serverID)
        }

        FullScreenPlayback.shared.update(isOpen: false)
        manager.sync(server)
        XCTAssertEqual(manager.syncState(for: serverID), .syncing(found: 0, library: ""))

        FullScreenPlayback.shared.update(isOpen: true)
        XCTAssertTrue(manager.isPlaybackActive)
        XCTAssertEqual(manager.syncState(for: serverID), .idle)
        manager.autoSyncConnectedServers(minimumInterval: 0)
        XCTAssertEqual(manager.syncState(for: serverID), .idle)
        manager.syncDueCollections(minimumInterval: 0, runsInTests: true)
        XCTAssertNotEqual(manager.isSyncingCollections[serverID], true)
    }

    @MainActor
    func testDisablePersistsAndPreventsConnectAllAndEnableClearsIt() async {
        let serverID = "disable-test-\(UUID().uuidString)"
        let server = PlexServerConfig(
            id: serverID, displayName: "Plex", baseURLString: "http://127.0.0.1:1", selectedLibraryIDs: ["1"]
        )
        let manager = PlexSessionManager.shared
        PlexServerStore.shared.upsert(server)
        defer {
            manager.disconnect(server)
            PlexServerStore.shared.remove(serverID)
        }

        manager.disable(server)
        XCTAssertEqual(PlexServerStore.shared.server(id: serverID)?.isDisabled, true)
        XCTAssertEqual(manager.connectionState(for: serverID), .disconnected)

        await manager.connect(PlexServerStore.shared.server(id: serverID)!)
        XCTAssertEqual(manager.connectionState(for: serverID), .disconnected)

        await manager.enableAndConnect(PlexServerStore.shared.server(id: serverID)!)
        XCTAssertEqual(PlexServerStore.shared.server(id: serverID)?.isDisabled, false)
    }

    @MainActor
    func testDeletedServerIsNotResurrectedByMergeAndSignOutClearsTombstones() {
        let store = PlexServerStore.shared
        let tempProfileID = "plex-delete-test-\(UUID().uuidString)"
        let previousProfileID = ProfileSettings.activeProfileID
        let previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        ProfileSettings.setActiveProfile(tempProfileID, isPrimary: false)
        store.reload()

        let serverID = "deleted-test-\(UUID().uuidString)"
        let resource = PlexResource(
            name: "Deleted Server",
            clientIdentifier: serverID,
            accessToken: nil,
            isOwned: true,
            connections: []
        )
        defer {
            store.signOut()
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
            } else {
                ProfileSettings.clearActiveProfile()
            }
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(tempProfileID)")
            store.reload()
        }

        store.upsert(PlexServerConfig(id: serverID, displayName: "Deleted Server"))
        store.remove(serverID)
        XCTAssertTrue(store.removedServerIDs.contains(serverID))
        XCTAssertNil(store.server(id: serverID))

        store.merge([resource])
        XCTAssertNil(store.server(id: serverID))

        store.signOut()
        XCTAssertTrue(store.removedServerIDs.isEmpty)
    }

    @MainActor
    func testApplyLibrarySelectionPersistsEmptySelectionAndSyncAutomatically() async throws {
        let serverID = "selection-test-\(UUID().uuidString)"
        let store = PlexServerStore.shared
        let index = PlexLibraryIndex.shared
        let server = PlexServerConfig(
            id: serverID, displayName: "Plex", selectedLibraryIDs: ["1"], syncAutomatically: true
        )
        store.upsert(server)
        let movie = PlexIndexedTitle(
            contentId: "plex-\(serverID)-1", serverID: serverID, libraryID: "1", libraryName: "Movies", ratingKey: "1",
            type: "movie", name: "Up", overview: nil, year: 2009, genres: nil, rating: nil, contentRating: nil,
            premiereDate: nil, durationMs: nil, imdbId: nil, tmdbId: nil, thumb: nil, art: nil, cast: nil, directors: nil,
            items: [PlexIndexedItem(ratingKey: "1", partKey: "/library/parts/1/1/file.mkv", container: "mkv", size: 1, durationMs: nil)]
        )
        try await index.replace(titles: [movie], forServerID: serverID)
        defer { store.remove(serverID) }

        PlexSessionManager.shared.applyLibrarySelection(serverID: serverID, selectedLibraryIDs: [], syncAutomatically: false)
        let updated = store.server(id: serverID)
        XCTAssertEqual(updated?.selectedLibraryIDs, [])
        XCTAssertEqual(updated?.syncAutomatically, false)
        XCTAssertEqual(updated?.hasCustomizedLibraries, true)
        XCTAssertFalse(PlexSessionManager.picksVideoLibrariesOnFirstSync(updated!))
        XCTAssertEqual(index.titleCount(forServerID: serverID), 0)
    }
}
