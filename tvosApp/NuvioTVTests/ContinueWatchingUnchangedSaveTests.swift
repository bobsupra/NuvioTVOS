import os
import XCTest
@testable import NuvioTV

/// How often the Continue Watching file is written, and the row announced, when it is saved again.
@MainActor
final class ContinueWatchingUnchangedSaveTests: XCTestCase {
    private let profileId = "cw-unchanged-save-\(UUID().uuidString)"
    private let movie = NuvioMeta(id: "tt-movie", name: "Movie", type: "movie")
    /// Its episodes give the file enough keys that two encodings hardly ever match by chance.
    private let show = NuvioMeta(id: "tt-show", name: "Show", type: "series", videos: (1...20).map {
        NuvioVideo(id: "tt-show:1:\($0)", title: "Episode \($0)", season: 1, episode: $0, overview: "Overview")
    })
    private let fileWrites = OSAllocatedUnfairLock(initialState: 0)
    private var announcements = 0
    private var observer: NSObjectProtocol?
    private var previousProfile: String?

    override func setUp() async throws {
        previousProfile = ContinueWatchingStore.activeProfileId
        ContinueWatchingBuilder.cancelScheduledRebuild()
        ContinueWatchingStore.setActiveProfile(profileId)
        ContinueWatchingStore.replaceAll([movie, show].map {
            ContinueWatchingItem(
                meta: $0, streamUrl: "", position: 600, duration: 3_600, lastWatchedAt: Date(timeIntervalSince1970: 1_000))
        })
        ContinueWatchingStore.waitForPendingWrites()
        ContinueWatchingStore.beforeFileWriteForTesting = { [fileWrites] in fileWrites.withLock { $0 += 1 } }
        observer = NotificationCenter.default.addObserver(
            forName: ContinueWatchingStore.changedNotification, object: nil, queue: nil
        ) { [weak self] _ in self?.announcements += 1 }
    }

    override func tearDown() async throws {
        observer.map(NotificationCenter.default.removeObserver)
        ContinueWatchingStore.waitForPendingWrites()
        ContinueWatchingStore.beforeFileWriteForTesting = nil
        ContinueWatchingBuilder.cancelScheduledRebuild()
        ContinueWatchingStore.eraseProfile(profileId)
        ContinueWatchingStore.setActiveProfile(previousProfile)
    }

    func testTheSameRowSavedTenTimesIsNotWrittenAgain() {
        saveTheSameRowTenTimes()
        expect(writes: 0, announcements: 0)
    }

    func testTheRowReadBackFromItsFileIsNotWrittenAgain() {
        // Leaving the profile drops the row kept in memory, as a relaunch does.
        ContinueWatchingStore.setActiveProfile(nil)
        ContinueWatchingStore.setActiveProfile(profileId)
        announcements = 0
        saveTheSameRowTenTimes()
        XCTAssertEqual(ContinueWatchingStore.items().map(\.meta.id), [movie.id, show.id])
        expect(writes: 0, announcements: 0)
    }

    /// The file is in Caches, which tvOS may empty while the app is suspended.
    func testTheSameRowIsWrittenAgainOnceItsFileIsGone() throws {
        let folder = try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
            .appendingPathComponent("Nuvio", isDirectory: true)
        let name = Data("nuvio.tv.continueWatching.items.\(profileId)".utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
        let file = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.lastPathComponent == "\(name).json" })
        try FileManager.default.removeItem(at: file)
        saveTheSameRowTenTimes()
        expect(writes: 1, announcements: 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testADifferentRowIsWrittenAndAnnouncedOnce() {
        ContinueWatchingStore.remove(metaId: movie.id, retainingLedger: true)
        expect(writes: 1, announcements: 1)
        XCTAssertEqual(ContinueWatchingStore.debugSnapshot().decodedCount, 1)
    }

    func testTwelvePeriodicSavesThatMoveThePositionAreEachWritten() {
        for save in 1...12 {
            // As the player's periodic save does: the announcement is owed until the film pauses.
            ProgressAnnouncements.holding {
                ContinueWatchingStore.save(
                    meta: movie, streamUrl: "", position: 600 + Double(save) * 10, duration: 3_600)
            }
            ContinueWatchingStore.waitForPendingWrites()
        }
        expect(writes: 12, announcements: 0)
        ProgressAnnouncements.releaseOwed()
        XCTAssertEqual(announcements, 1)
    }

    /// Removing a title the row does not hold saves the row as it is.
    private func saveTheSameRowTenTimes() {
        for _ in 1...10 {
            ContinueWatchingStore.remove(metaId: "tt-not-in-the-row", retainingLedger: true)
            ContinueWatchingStore.waitForPendingWrites()
        }
    }

    private func expect(writes: Int, announcements expected: Int, line: UInt = #line) {
        ContinueWatchingStore.waitForPendingWrites()
        XCTAssertEqual(fileWrites.withLock { $0 }, writes, "file writes", line: line)
        XCTAssertEqual(announcements, expected, "announcements", line: line)
    }
}
