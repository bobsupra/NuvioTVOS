import XCTest
@testable import NuvioTV

final class SeekStatusTests: XCTestCase {
    func testASeekWhilePlayingStaysPlaying() {
        XCTAssertTrue(PlayerViewModel.keepsPlayingThroughSeek(isLoading: true, previous: .playing))
    }

    func testARealPauseIsStillAPause() {
        XCTAssertFalse(PlayerViewModel.keepsPlayingThroughSeek(isLoading: false, previous: .playing))
    }

    func testASeekWhilePausedStaysPaused() {
        XCTAssertFalse(PlayerViewModel.keepsPlayingThroughSeek(isLoading: true, previous: .paused))
    }
}
