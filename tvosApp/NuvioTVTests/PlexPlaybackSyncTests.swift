import Foundation
import XCTest
@testable import NuvioTV

@MainActor
final class PlexPlaybackSyncTests: XCTestCase {
    private let serverID = "test-plex-server"
    private let partPath = "/library/parts/9/1/file.mkv"
    private var sync: PlexPlaybackSync!
    private var sent: [(state: PlexClient.TimelineState, timeMs: Int64)] = []
    private var clock = Date(timeIntervalSince1970: 1_700_000_000)

    private var storedLink: String { "http://10.0.0.5:32400\(partPath)?X-Plex-Token=old" }

    override func setUp() async throws {
        PlexServerStore.shared.upsert(PlexServerConfig(id: serverID, displayName: "Test", baseURLString: "http://192.168.1.10:32400"))
        let item = PlexIndexedItem(ratingKey: "101", partKey: partPath, container: "mkv", size: 1, durationMs: 600_000, season: 1, episode: 1)
        let title = PlexIndexedTitle(
            contentId: "plex-\(serverID)-50", serverID: serverID, libraryID: "4", libraryName: "TV", ratingKey: "50",
            type: "series", name: "Show", overview: nil, year: nil, genres: nil, rating: nil, contentRating: nil,
            premiereDate: nil, durationMs: nil, imdbId: nil, tmdbId: nil, thumb: nil, art: nil, cast: nil, directors: nil,
            items: [item]
        )
        try await PlexLibraryIndex.shared.replace(titles: [title], forServerID: serverID)
        PlexLibraryIndex.shared.setWatchStates(["101": PlexWatchState(viewOffsetMs: 120_000)], forServerID: serverID, merging: false)
        sent = []
        sync = PlexPlaybackSync()
        sync.now = { [unowned self] in self.clock }
        sync.sendTimeline = { [unowned self] _, state, timeMs, _ in self.sent.append((state, timeMs)) }
    }

    override func tearDown() async throws {
        PlexServerStore.shared.remove(serverID)
    }

    func testStoredLinkIsRecognisedAndPointedAtTheCurrentAddressWithoutAToken() {
        let resolved = sync.resolve(url: URL(string: storedLink)!, headers: ["User-Agent": "x"])
        XCTAssertEqual(resolved.url.absoluteString, "http://192.168.1.10:32400\(partPath)")
        XCTAssertEqual(resolved.headers["User-Agent"], "x")
        XCTAssertNotNil(resolved.headers[PlexClient.tokenHeader])
        XCTAssertNil(sync.headersForStorage(url: resolved.url.absoluteString, headers: resolved.headers)[PlexClient.tokenHeader])
    }

    func testExternalPlayersGetTheTokenInTheLink() {
        let external = sync.urlForExternalPlayer(URL(string: storedLink)!)
        let components = URLComponents(url: external, resolvingAgainstBaseURL: false)
        XCTAssertEqual(components?.path, partPath)
        XCTAssertEqual(components?.host, "192.168.1.10")
        // The token stored for the server, or none when there isn't one.
        let token = PlexCredentialStore.token(forServerID: serverID)
        let sentToken = components?.queryItems?.first { $0.name == PlexClient.tokenHeader }?.value
        XCTAssertEqual(sentToken, token.isEmpty ? nil : token)
        XCTAssertFalse(external.absoluteString.contains("Token=old"))
        let other = URL(string: "https://example.com/video.mkv?t=1")!
        XCTAssertEqual(sync.urlForExternalPlayer(other), other)
    }

    func testOtherStreamsPassThroughUnchanged() {
        let url = URL(string: "https://example.com/video.mkv?t=1")!
        let resolved = sync.resolve(url: url, headers: ["A": "b"])
        XCTAssertEqual(resolved.url, url)
        XCTAssertEqual(resolved.headers, ["A": "b"])
        XCTAssertEqual(sync.resumePosition(for: url, fallback: 42), 42)
    }

    func testPlexPositionWinsOncePerPlayIncludingForStoredLinks() {
        let url = URL(string: storedLink)!
        XCTAssertEqual(sync.resumePosition(for: url, fallback: 30), 120)
        // A reload within the same play keeps the caller's position.
        XCTAssertEqual(sync.resumePosition(for: url, fallback: 300), 300)
        // After a stop, the next play reads Plex's position again.
        sync.report(.playing, url: storedLink, currentTime: 200, duration: 600)
        sync.report(.stopped, url: storedLink, currentTime: 210, duration: 600)
        XCTAssertEqual(sync.resumePosition(for: url, fallback: 30), 210)
    }

    func testNoReportAtZeroAndHeartbeatsEveryTenSeconds() {
        sync.report(.playing, url: storedLink, currentTime: 0, duration: 600)
        XCTAssertTrue(sent.isEmpty)
        sync.report(.playing, url: storedLink, currentTime: 120, duration: 600)
        clock += 5
        sync.report(.playing, url: storedLink, currentTime: 125, duration: 600)
        clock += 5
        sync.report(.playing, url: storedLink, currentTime: 130, duration: 600)
        sync.report(.paused, url: storedLink, currentTime: 131, duration: 600)
        sync.report(.stopped, url: storedLink, currentTime: 131, duration: 600)
        sync.report(.stopped, url: storedLink, currentTime: 131, duration: 600)
        XCTAssertEqual(sent.map(\.state), [.playing, .playing, .paused, .stopped])
        XCTAssertEqual(sent.map(\.timeMs), [120_000, 130_000, 131_000, 131_000])
    }

    func testStopBeforeAnyReportLeavesPlexAlone() {
        sync.report(.stopped, url: storedLink, currentTime: 0, duration: 600)
        XCTAssertTrue(sent.isEmpty)
    }

    func testInProgressTakesEachTitlesLatestEpisodeWithinSixteenWeeks() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func episode(_ key: String, _ number: Int) -> PlexIndexedItem {
            PlexIndexedItem(ratingKey: key, partKey: "/library/parts/\(key)/1/file.mkv", container: nil, size: nil, durationMs: 600_000, season: 1, episode: number)
        }
        func show(_ key: String, _ items: [PlexIndexedItem]) -> PlexIndexedTitle {
            PlexIndexedTitle(
                contentId: "plex-\(serverID)-\(key)", serverID: serverID, libraryID: "4", libraryName: "TV", ratingKey: key,
                type: "series", name: key, overview: nil, year: nil, genres: nil, rating: nil, contentRating: nil,
                premiereDate: nil, durationMs: nil, imdbId: nil, tmdbId: nil, thumb: nil, art: nil, cast: nil, directors: nil,
                items: items
            )
        }
        try await PlexLibraryIndex.shared.replace(titles: [
            show("A", [episode("a1", 1), episode("a2", 2)]),
            show("B", [episode("b1", 1)]),
            show("C", [episode("c1", 1)])
        ], forServerID: serverID)
        let recent = Int64(now.timeIntervalSince1970) - 3600
        PlexLibraryIndex.shared.setWatchStates([
            "a1": PlexWatchState(viewOffsetMs: 60_000, lastViewedAt: recent - 100),
            "a2": PlexWatchState(viewOffsetMs: 30_000, lastViewedAt: recent),          // A's latest
            "b1": PlexWatchState(viewOffsetMs: 0, viewCount: 1, lastViewedAt: recent), // finished
            "c1": PlexWatchState(viewOffsetMs: 90_000, lastViewedAt: recent - 17 * 7 * 24 * 3600) // too old
        ], forServerID: serverID, merging: false)
        let found = PlexLibraryIndex.shared.inProgress(now: now)
        XCTAssertEqual(found.map(\.title.ratingKey), ["A"])
        XCTAssertEqual(found.first?.item.ratingKey, "a2")
    }

    func testALookedUpTitleResumesAndItsStoredLinkWorksAfterARelaunch() {
        // A movie found by a lookup in a library too large to sync.
        let moviePart = "/library/parts/77/1/file.mkv"
        let movie = PlexIndexedItem(ratingKey: "777", partKey: moviePart, container: "mkv", size: 1, durationMs: 5_400_000)
        let title = PlexIndexedTitle(
            contentId: "plex-\(serverID)-700", serverID: serverID, libraryID: "9", libraryName: "Huge", ratingKey: "700",
            type: "movie", name: "Big", overview: nil, year: 2001, genres: nil, rating: nil, contentRating: nil,
            premiereDate: nil, durationMs: 5_400_000, imdbId: "tt7770001", tmdbId: nil, thumb: nil, art: nil, cast: nil,
            directors: nil, items: [movie]
        )
        PlexLibraryIndex.shared.recordLookup(contentId: "tt7770001", libraries: [(serverID: serverID, libraryID: "9")], found: [title])
        PlexLibraryIndex.shared.setWatchStates(["777": PlexWatchState(viewOffsetMs: 2_700_000)], forServerID: serverID, merging: true)
        let link = "http://10.0.0.5:32400\(moviePart)"
        let url = URL(string: link)!
        XCTAssertEqual(sync.resumePosition(for: url, fallback: 30), 2_700)

        // Stored for Continue Watching without its token.
        let stored = sync.headersForStorage(url: link, headers: [PlexClient.tokenHeader: "t", "User-Agent": "x"])
        XCTAssertNil(stored[PlexClient.tokenHeader])

        // After a relaunch the looked-up title is gone, but the link is still
        // recognised: the current address, a token, and progress reports.
        PlexLibraryIndex.shared.reload()
        XCTAssertTrue(PlexLibraryIndex.shared.titles(matching: "tt7770001").isEmpty)
        let resolved = sync.resolve(url: url, headers: stored)
        XCTAssertEqual(resolved.url.absoluteString, "http://192.168.1.10:32400\(moviePart)")
        XCTAssertNotNil(resolved.headers[PlexClient.tokenHeader])
        XCTAssertEqual(sync.item(for: url)?.ratingKey, "777")
        sync.report(.playing, url: link, currentTime: 2_710, duration: 5_400)
        XCTAssertEqual(sent.map(\.timeMs), [2_710_000])
    }

    func testFinishingMarksWatchedLocallyAndClearsThePosition() {
        sync.report(.playing, url: storedLink, currentTime: 100, duration: 600)
        sync.report(.stopped, url: storedLink, currentTime: 590, duration: 600)
        let state = PlexLibraryIndex.shared.watchState(serverID: serverID, ratingKey: "101")
        XCTAssertEqual(state?.viewOffsetMs, 0)
        XCTAssertEqual(state?.isWatched, true)
    }

    func testAnExternalPlayersStopReachesPlexEvenAfterAnEarlierStop() async {
        sync.serverReady = { _ in true }
        // The built-in player played this item and stopped earlier in the run.
        sync.report(.playing, url: storedLink, currentTime: 100, duration: 600)
        sync.report(.stopped, url: storedLink, currentTime: 110, duration: 600)
        sent = []
        await sync.externalPlaybackEnded(url: storedLink, position: 300, duration: nil)
        XCTAssertEqual(sent.map(\.state), [.stopped])
        XCTAssertEqual(sent.map(\.timeMs), [300_000])
        XCTAssertEqual(PlexLibraryIndex.shared.watchState(serverID: serverID, ratingKey: "101")?.viewOffsetMs, 300_000)
    }

    func testAnExternalPlayersStopUsesPlexsOwnLengthFirst() async {
        sync.serverReady = { _ in true }
        var lengths: [Int64] = []
        sync.sendTimeline = { _, _, _, durationMs in lengths.append(durationMs) }
        await sync.externalPlaybackEnded(url: storedLink, position: 300, duration: 650)
        XCTAssertEqual(lengths, [600_000])
        XCTAssertEqual(sync.duration(for: URL(string: storedLink)!), 600)
        XCTAssertNil(sync.duration(for: URL(string: "https://example.com/video.mkv")!))
    }

    func testAnExternalPlayersStopWithoutAConnectedServerChangesNothing() async {
        sync.serverReady = { _ in false }
        await sync.externalPlaybackEnded(url: storedLink, position: 300, duration: nil)
        XCTAssertTrue(sent.isEmpty)
        // The local copy of Plex's state stays where the server has it.
        XCTAssertEqual(PlexLibraryIndex.shared.watchState(serverID: serverID, ratingKey: "101")?.viewOffsetMs, 120_000)
    }

    func testAnExternalPlayerOnAnotherStreamLeavesPlexAlone() async {
        sync.serverReady = { _ in true }
        await sync.externalPlaybackEnded(url: "https://example.com/video.mkv", position: 300, duration: nil)
        XCTAssertTrue(sent.isEmpty)
    }

    func testANewerPlayOfTheSameItemWinsOverAnExternalStop() async {
        sync.serverReady = { _ in true }
        // The built-in player started the same item while the stop waited.
        sync.report(.playing, url: storedLink, currentTime: 200, duration: 600)
        sent = []
        await sync.externalPlaybackEnded(url: storedLink, position: 300, duration: nil)
        XCTAssertTrue(sent.isEmpty)
    }

    func testWaitingForAServerThatNeverConnectsGivesUp() async {
        let start = Date()
        let ready = await PlexSessionManager.shared.waitForClient(serverID: "no-such-server", timeout: 0.6)
        XCTAssertFalse(ready)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testItemLookupUsesCacheWhileIndexIsEvictedForPlayback() {
        defer { PlexLibraryIndex.shared.reload() }
        let url = URL(string: storedLink)!
        let first = sync.item(for: url)
        XCTAssertEqual(first?.ratingKey, "101")

        PlexLibraryIndex.shared.evictTitlesForPlayback()
        XCTAssertTrue(PlexLibraryIndex.shared.isEvictedForPlayback)

        // Cached hit must not trigger a synchronous reload from disk.
        let cached = sync.item(for: url)
        XCTAssertEqual(cached?.ratingKey, "101")
        XCTAssertTrue(PlexLibraryIndex.shared.isEvictedForPlayback)
    }
}
