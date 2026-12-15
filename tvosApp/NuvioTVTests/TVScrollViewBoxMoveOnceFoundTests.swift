import XCTest
@testable import NuvioTV

/// A row asked to move as it appears may not have found its UIKit scroll view yet, so the move
/// waits for it (`TVScrollViewBox.moveOnceFound`). A move made meanwhile, such as the one a card
/// focused in the row makes, ends the wait: run after it, the waiting move took the row back to
/// where it was asked to go as it appeared, and the focused card off screen, where tvOS dropped
/// its focus.
@MainActor
final class TVScrollViewBoxMoveOnceFoundTests: XCTestCase {
    func testAMoveThatFindsTheScrollViewRunsOnce() {
        let box = TVScrollViewBox()
        var tries = 0
        box.moveOnceFound(interval: .milliseconds(5)) {
            tries += 1
            return true
        }
        XCTAssertEqual(tries, 1)
    }

    func testTriesAgainUntilTheScrollViewIsFound() async throws {
        let box = TVScrollViewBox()
        var tries = 0
        box.moveOnceFound(interval: .milliseconds(5)) {
            tries += 1
            return tries == 3
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(tries, 3)
    }

    func testGivesUpAfterItsRetries() async throws {
        let box = TVScrollViewBox()
        var tries = 0
        box.moveOnceFound(retries: 6, interval: .milliseconds(5)) {
            tries += 1
            return false
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(tries, 7)
    }

    func testAMoveMadeMeanwhileEndsTheWait() async throws {
        let box = TVScrollViewBox()
        var tries = 0
        box.moveOnceFound(interval: .milliseconds(5)) {
            tries += 1
            return false
        }
        XCTAssertEqual(tries, 1)

        box.noteMove()
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(tries, 1, "The waiting move ran after a newer move")
    }
}
