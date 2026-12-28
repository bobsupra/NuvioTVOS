import XCTest
@testable import NuvioTV

@MainActor
final class CalendarSourceChangesTests: XCTestCase {
    private var player: FullScreenPlayback!
    private var changes: CalendarSourceChanges!
    private var looked: [CalendarSourceChanges.Kinds] = []

    override func setUp() async throws {
        player = FullScreenPlayback()
        changes = CalendarSourceChanges(player: player, delay: .milliseconds(40))
        looked = []
        changes.onDue = { [weak self] in
            guard let self else { return }
            self.looked.append(self.changes.take())
        }
    }

    private func pass(_ milliseconds: Int = 200) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    func testSeveralChangesInARowAreLookedAtOnce() async throws {
        changes.add(.continueWatching)
        changes.add(.watched)
        changes.add([.continueWatching, .refresh])
        XCTAssertTrue(looked.isEmpty)

        try await pass()
        XCTAssertEqual(looked, [[.continueWatching, .watched, .refresh]])

        changes.add(.watched)
        try await pass()
        XCTAssertEqual(looked.last, .watched)
        XCTAssertEqual(looked.count, 2)
    }

    func testChangesDuringPlaybackWaitForThePlayerToClose() async throws {
        player.update(isOpen: true)
        changes.add(.continueWatching)
        try await pass()
        changes.add(.continueWatching)
        try await pass()
        XCTAssertTrue(looked.isEmpty)

        player.update(isOpen: false)
        try await pass()
        XCTAssertEqual(looked, [.continueWatching])
    }

    func testAPlayerThatOpensRightAfterAChangeHoldsItBack() async throws {
        changes.add(.watched)
        player.update(isOpen: true)
        try await pass()
        XCTAssertTrue(looked.isEmpty)

        player.update(isOpen: false)
        try await pass()
        XCTAssertEqual(looked, [.watched])
    }

    func testNothingIsLookedAtWhenNothingChanged() async throws {
        player.update(isOpen: true)
        player.update(isOpen: false)
        try await pass()
        XCTAssertTrue(looked.isEmpty)
    }

    /// The calendar is opened or reloaded before the delay is over: it looks right away.
    func testChangesTakenEarlyAreNotLookedAtAgain() async throws {
        changes.add(.watched)
        XCTAssertEqual(changes.take(), .watched)
        XCTAssertTrue(changes.take().isEmpty)
        try await pass()
        XCTAssertTrue(looked.isEmpty)
    }
}
