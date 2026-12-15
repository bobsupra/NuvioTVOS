import XCTest
import Combine
@testable import AetherEngine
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

    @MainActor
    func testPlayDuringPendingSeekWaitsForCompletionAndPauseCancelsResume() async throws {
        let controller = try XCTUnwrap(AetherPlaybackController())
        let engine = controller.engine
        let firstSeekCompleted = expectation(description: "first idle seek completed")
        let secondSeekCompleted = expectation(description: "second idle seek completed")
        var completedSeeks = 0
        let cancellable = engine.seekEvents.sink { event in
            guard case .rejected(.noActiveSession) = event.outcome else { return }
            completedSeeks += 1
            if completedSeeks == 1 { firstSeekCompleted.fulfill() }
            if completedSeeks == 2 { secondSeekCompleted.fulfill() }
        }
        defer { cancellable.cancel() }

        controller.pausePlayback()
        XCTAssertFalse(engine.playIntentMirror.get())
        controller.seekToMs(12_000)
        controller.playPlayback()
        XCTAssertFalse(engine.playIntentMirror.get(), "play must wait for the queued seek")
        await fulfillment(of: [firstSeekCompleted], timeout: 2)
        await Task.yield()
        XCTAssertTrue(engine.playIntentMirror.get(), "the completed seek should honor the resume request")

        controller.pausePlayback()
        XCTAssertFalse(engine.playIntentMirror.get())
        controller.seekToMs(20_000)
        controller.playPlayback()
        controller.pausePlayback()
        XCTAssertFalse(engine.playIntentMirror.get())
        await fulfillment(of: [secondSeekCompleted], timeout: 2)
        await Task.yield()
        XCTAssertFalse(engine.playIntentMirror.get(), "a later pause must cancel the pending resume")
    }
}
