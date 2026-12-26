import XCTest
@testable import NuvioTV

/// The Continue Watching file when something happens while a save is about to write it.
@MainActor
final class ContinueWatchingSaveOrderTests: XCTestCase {
    private struct WriteFailed: Error {}

    private let profileId = "cw-save-order-\(UUID().uuidString)"
    private let otherProfileId = "cw-save-order-other-\(UUID().uuidString)"
    private var previousProfile: String?

    override func setUp() async throws {
        previousProfile = ContinueWatchingStore.activeProfileId
        ContinueWatchingBuilder.cancelScheduledRebuild()
        ContinueWatchingStore.setActiveProfile(profileId)
    }

    override func tearDown() async throws {
        ContinueWatchingStore.beforeFileWriteForTesting = nil
        ContinueWatchingStore.waitForPendingWrites()
        ContinueWatchingBuilder.cancelScheduledRebuild()
        ContinueWatchingStore.eraseProfile(profileId)
        ContinueWatchingStore.eraseProfile(otherProfileId)
        ContinueWatchingStore.setActiveProfile(previousProfile)
    }

    func testASaveAloneIsInTheFile() {
        save("tt-only")
        ContinueWatchingStore.waitForPendingWrites()
        XCTAssertEqual(rowAfterRelaunch(), ["tt-only"])
    }

    func testAnOlderSaveThatEndsLastLeavesTheNewerRow() async {
        await holdWrite(of: "tt-older") { save("tt-newer") }
        XCTAssertEqual(rowAfterRelaunch(), ["tt-newer"])
    }

    /// The file already holds an empty row, so the removal writes the bytes the store last wrote.
    func testATitleRemovedDuringItsSaveStaysRemoved() async {
        save("tt-first")
        ContinueWatchingStore.replaceAll([])
        ContinueWatchingStore.waitForPendingWrites()
        await holdWrite(of: "tt-second") { ContinueWatchingStore.replaceAll([]) }
        XCTAssertEqual(rowAfterRelaunch(), [])
    }

    func testAnOlderSaveThatFailsDoesNotCancelTheNewerOne() async {
        await holdWrite(of: "tt-older", thenFail: true) { save("tt-newer") }
        XCTAssertEqual(ContinueWatchingStore.items().map(\.meta.id), ["tt-newer"])
        XCTAssertEqual(rowAfterRelaunch(), ["tt-newer"])
    }

    func testAProfileSwitchDuringASaveKeepsTheRow() async {
        await holdWrite(of: "tt-only") { ContinueWatchingStore.setActiveProfile(otherProfileId) }
        XCTAssertEqual(rowAfterRelaunch(), ["tt-only"])
    }

    func testAProfileErasedDuringASaveStaysErased() async {
        await holdWrite(of: "tt-only") { ContinueWatchingStore.eraseProfile(profileId) }
        XCTAssertEqual(rowAfterRelaunch(), [])
    }

    private func save(_ id: String) {
        ContinueWatchingStore.replaceAll([ContinueWatchingItem(
            meta: NuvioMeta(id: id, name: id, type: "movie"),
            streamUrl: "", position: 600, duration: 3_600, lastWatchedAt: Date(timeIntervalSince1970: 1_000)
        )])
    }

    /// Saves `id`, runs `action` while that save is about to write the file, then lets it end half a
    /// second later: long enough for what `action` started to end first, if nothing makes it wait.
    private func holdWrite(of id: String, thenFail fails: Bool = false, during action: () -> Void) async {
        let held = expectation(description: "the save is about to write")
        let release = DispatchSemaphore(value: 0)
        ContinueWatchingStore.beforeFileWriteForTesting = {
            ContinueWatchingStore.beforeFileWriteForTesting = nil
            held.fulfill()
            release.wait()
            if fails { throw WriteFailed() }
        }
        save(id)
        await fulfillment(of: [held], timeout: 10)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { release.signal() }
        action()
        try? await Task.sleep(for: .seconds(1))
        ContinueWatchingStore.waitForPendingWrites()
    }

    /// Leaving the profile drops the row kept in memory, so the store reads its file again.
    private func rowAfterRelaunch() -> [String] {
        ContinueWatchingStore.setActiveProfile(otherProfileId)
        ContinueWatchingStore.setActiveProfile(profileId)
        return ContinueWatchingStore.items().map(\.meta.id)
    }
}
