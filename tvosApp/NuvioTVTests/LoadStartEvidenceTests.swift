import XCTest
@testable import NuvioTV

/// The load watchdog disarms only on real evidence that playback started: a frame ready
/// for display, or the position moving. A resume reports its start position before any frame,
/// and AetherEngine reports "playing" while it waits, so neither counts on its own (a full segment
/// volume once hung a resume at 0:00 with the watchdog already disarmed).
final class LoadStartEvidenceTests: XCTestCase {
    func testWaitingResumeIsNotStarted() {
        // The full-disk hang: no frame, position parked on the resume point.
        XCTAssertFalse(PlayerViewModel.loadHasStarted(
            firstFrameReady: false, renderedFirstFrame: false,
            positionAdvanced: false, pausedWithDuration: false))
    }

    func testAFrameOrMovementCountsAsStarted() {
        XCTAssertTrue(PlayerViewModel.loadHasStarted(
            firstFrameReady: true, renderedFirstFrame: false, positionAdvanced: false, pausedWithDuration: false))
        XCTAssertTrue(PlayerViewModel.loadHasStarted(
            firstFrameReady: false, renderedFirstFrame: false, positionAdvanced: true, pausedWithDuration: false))
        XCTAssertTrue(PlayerViewModel.loadHasStarted(
            firstFrameReady: false, renderedFirstFrame: true, positionAdvanced: false, pausedWithDuration: false))
    }

    func testResumeJumpIsASeekNotProgress() {
        // 0 -> 4086 s when the item mounts at the resume point: the anchor moves, nothing advanced.
        let mount = PlayerViewModel.loadPositionStep(anchor: 0, last: 0, current: 4086.2)
        XCTAssertEqual(mount.anchor, 4086.2)
        XCTAssertFalse(mount.advanced)
        // Parked there: still nothing.
        let parked = PlayerViewModel.loadPositionStep(anchor: mount.anchor, last: 4086.2, current: 4086.2)
        XCTAssertFalse(parked.advanced)
    }

    func testSteadyPlaybackAdvancesPastOneSecond() {
        var anchor = 4086.2, last = 4086.2
        var advanced = false
        for t in stride(from: 4086.7, through: 4088.0, by: 0.5) {
            let step = PlayerViewModel.loadPositionStep(anchor: anchor, last: last, current: t)
            anchor = step.anchor; last = t; advanced = step.advanced
        }
        XCTAssertEqual(anchor, 4086.2, "half-second steps are progress, not seeks")
        XCTAssertTrue(advanced)
    }

    func testNonFinitePositionIsIgnored() {
        let step = PlayerViewModel.loadPositionStep(anchor: 10, last: 10, current: .nan)
        XCTAssertEqual(step.anchor, 10)
        XCTAssertFalse(step.advanced)
    }
}
