import os
import XCTest
@testable import NuvioTV

/// How often the Top Shelf's Continue Watching feed is written while a title plays.
@MainActor
final class TopShelfDuringPlaybackTests: XCTestCase {
    private let profileId = "top-shelf-playback-\(UUID().uuidString)"
    /// It has a poster, so the player does not look one up and save the title again.
    private let movie = NuvioMeta(
        id: "tt-top-shelf-\(UUID().uuidString)", name: "Playing", posterUrl: "file:///poster.jpg", type: "movie")
    /// The feed's writes: each one runs `entryEnricher` once per title, and the store holds one title.
    private let feedWrites = OSAllocatedUnfairLock(initialState: 0)
    private var container: URL!
    private var coordinator: PlaybackSessionCoordinator!
    private var model: PlayerViewModel!
    private var restore: () -> Void = {}

    override func setUp() async throws {
        let settings = (ProfileSettings.activeProfileID, ProfileSettings.isPrimaryProfileStore(ProfileSettings.current))
        let watched = WatchedStore.activeProfileId
        let progress = ContinueWatchingStore.activeProfileId
        let enricher = TopShelfFeedStore.entryEnricher
        let ratings = TopShelfFeedStore.ratingsProvider
        restore = {
            TopShelfFeedStore.entryEnricher = enricher
            TopShelfFeedStore.ratingsProvider = ratings
            WatchedStore.setActiveProfile(watched)
            ContinueWatchingStore.setActiveProfile(progress)
            ProfileSettings.clearActiveProfile()
            if let id = settings.0 { ProfileSettings.setActiveProfile(id, isPrimary: settings.1) }
        }
        // Another class can leave a feed owed.
        ContinueWatchingStore.writeOwedTopShelfFeed()
        ProfileSettings.setActiveProfile(profileId, isPrimary: false)
        ProfileSettings.current.set(
            TraktWatchProgressSource.nuvioSync.rawValue, forKey: SettingsKey.traktWatchProgressSource)
        WatchedStore.setActiveProfile(profileId)
        ContinueWatchingStore.setActiveProfile(profileId)

        container = FileManager.default.temporaryDirectory.appendingPathComponent(profileId, isDirectory: true)
        TopShelfFeedStore.ratingsProvider = nil
        TopShelfFeedStore.entryEnricher = { [feedWrites, movie] entry in
            if entry.contentId == movie.id { feedWrites.withLock { $0 += 1 } }
            return entry
        }
        TopShelfFeedStore.groupContainerURLForTesting = container

        coordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: { nil }, engineSettingProvider: { "MPVKit" }, loadDispatcher: { _, _, _ in }
        )
        model = PlayerViewModel(sessionCoordinator: coordinator)
        model.load(url: URL(fileURLWithPath: "/tmp/nuvio-top-shelf.mkv"), meta: movie, subtitle: "", resumeFrom: 6)
        model.status = .playing
    }

    override func tearDown() async throws {
        model.shutdown()
        coordinator.stopAll()
        WatchProgressLedger.waitForPendingWrites()
        await settle()
        TopShelfFeedStore.groupContainerURLForTesting = nil
        ContinueWatchingStore.eraseProfile(profileId)
        WatchedStore.eraseProfile(profileId)
        restore()
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileId)")
        try? FileManager.default.removeItem(at: container)
    }

    func testTwelvePeriodicSavesThenAPauseWriteTheFeedOnce() async {
        for save in 1...12 { await periodicSave(at: 600 + Double(save) * 10) }
        XCTAssertEqual(feedWrites.withLock { $0 }, 0, "A periodic save rewrote a feed nobody sees")

        model.time = PlayerTime(current: 725, duration: 3_600)
        model.pause()
        await expectFeed(at: 725, writes: 1)
    }

    func testGoingToTheBackgroundPausingAndLeavingEachWriteTheFeed() async {
        await periodicSave(at: 600)
        model.time = PlayerTime(current: 605, duration: 3_600)
        // The call `PlayerView` makes when the app goes to the background.
        model.saveProgress(force: true, eventAction: .pause)
        await expectFeed(at: 605, writes: 1)

        // The store skips a save within a second of the last one, so this pause saves nothing itself.
        await periodicSave(at: 620)
        model.pause()
        await expectFeed(at: 620, writes: 2)

        await periodicSave(at: 640)
        model.time = PlayerTime(current: 645, duration: 3_600)
        model.shutdown()
        await expectFeed(at: 645, writes: 3)
    }

    /// Picture in Picture plays over the Home screen, where the Top Shelf shows. The player closes without a save.
    func testPictureInPictureWritesTheFeedAsItStartsAndAtEachPeriodicSave() async {
        await periodicSave(at: 600)
        model.isPictureInPictureActive = true
        await expectFeed(at: 600, writes: 1)
        await periodicSave(at: 610)
        await expectFeed(at: 610, writes: 2)
    }

    /// tvOS can end the app during a film, and nothing writes the feed then.
    func testAFilmThatIsNeverPausedWritesTheFeedEveryFiveMinutes() async {
        let uptime = ContinueWatchingStore.uptime
        defer { ContinueWatchingStore.uptime = uptime }
        var now: TimeInterval = 1_000
        ContinueWatchingStore.uptime = { now }

        await periodicSave(at: 600)
        now += 299
        await periodicSave(at: 890)
        XCTAssertEqual(feedWrites.withLock { $0 }, 0)
        now += 1
        await periodicSave(at: 900)
        await expectFeed(at: 900, writes: 1)

        now += 10
        await periodicSave(at: 910)
        now += 299
        await periodicSave(at: 1_200)
        XCTAssertEqual(feedWrites.withLock { $0 }, 1)
        now += 1
        await periodicSave(at: 1_210)
        await expectFeed(at: 1_210, writes: 2)
    }

    private func periodicSave(at position: Double) async {
        model.time = PlayerTime(current: position, duration: 3_600)
        model.saveProgress(force: false, isPeriodicHeartbeat: true)
        XCTAssertEqual(ContinueWatchingStore.item(for: movie.id)?.position, position)
        await settle()
    }

    private func expectFeed(at position: Double, writes: Int, line: UInt = #line) async {
        let progress = position / 3_600
        for _ in 0..<100 where TopShelfFeedStore.read()?.entries.first?.progress != progress { await settle() }
        await settle()
        XCTAssertEqual(TopShelfFeedStore.read()?.entries.first?.progress, progress, line: line)
        XCTAssertEqual(feedWrites.withLock { $0 }, writes, line: line)
    }

    /// Long enough for the store's background write and the feed's, which follow a save.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(100))
    }
}
