@testable import AetherEngine
import Combine
import XCTest
@testable import NuvioTV

/// Some files do not tell their length (a film written to a pipe). Their position is known all the same.
@MainActor
final class UnknownLengthPlaybackTests: XCTestCase {
    private let film = NuvioMeta(id: "tt-unknown-length", name: "Film", type: "movie")
    private let channel = NuvioMeta(id: "channel:news", name: "News", type: "channel")

    /// A player on `meta`, and the main engine as it stands while it plays `duration` seconds (0: not told).
    private func makePlayer(_ meta: NuvioMeta, duration: Double) throws -> (PlayerViewModel, AetherPlaybackController) {
        let model = PlayerViewModel(sessionCoordinator: PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        ))
        // As an action, so that nothing is saved in the profile.
        model.load(url: URL(fileURLWithPath: "/tmp/unknown-length.mkv"), meta: meta, subtitle: "", resumeFrom: nil,
                   isActionPlaybackSession: true)
        let controller = try XCTUnwrap(AetherPlaybackController())
        controller.engine.isLive = meta.type == "channel"
        controller.engine.duration = duration
        controller.engine.hasFirstFrameReadyForDisplay = true
        controller.engine.state = .playing
        controller.engine.playbackPhase = .playing
        addTeardownBlock { @MainActor in
            model.shutdown()
            controller.destroyPlayer()
        }
        return (model, controller)
    }

    private func play(_ model: PlayerViewModel, _ controller: AetherPlaybackController, at seconds: Double) {
        controller.engine.clock.currentTime = seconds
        model.pollForTesting(using: controller)
    }

    func testASkipStartsFromWhatIsOnScreen() throws {
        for duration in [0.0, 300] {
            let (model, controller) = try makePlayer(film, duration: duration)
            play(model, controller, at: 16.75)
            play(model, controller, at: 17)

            model.nudgeSeek(15)
            model.commitPendingSeekIfNeeded()
            XCTAssertEqual(model.time.current, 32, accuracy: 0.001, "length \(duration)")

            // The film goes on from there: the next skip starts from the new place, not from the last target.
            play(model, controller, at: 32)
            play(model, controller, at: 91)
            model.nudgeSeek(-15)
            model.commitPendingSeekIfNeeded()
            XCTAssertEqual(model.time.current, 76, accuracy: 0.001, "length \(duration)")
        }
    }

    func testTheTimelineShowsTheElapsedTimeAndNoRemainingTime() throws {
        let (model, controller) = try makePlayer(film, duration: 0)
        play(model, controller, at: 16.75)
        play(model, controller, at: 17)

        XCTAssertEqual(model.clock.targetPosition, 17)
        XCTAssertNil(model.clock.remaining(at: 17))
        XCTAssertEqual(model.clock.fraction(at: 17), 0)
        model.pendingSeekDelta = 15
        XCTAssertEqual(model.clock.targetPosition, 32)
        model.pendingSeekDelta = -60
        XCTAssertEqual(model.clock.targetPosition, 0)
    }

    func testTheTimelineOfAFilmWithALengthIsUnchanged() {
        let clock = NuvioTV.PlaybackClock()
        clock.duration = 200
        clock.position = 50
        XCTAssertEqual(clock.targetPosition, 50)
        XCTAssertEqual(clock.remaining(at: 50), 150)
        XCTAssertEqual(clock.fraction(at: 50), 0.25)
        clock.position = 230
        XCTAssertEqual(clock.targetPosition, 200)
        XCTAssertEqual(clock.remaining(at: 230), 0)
        XCTAssertEqual(clock.fraction(at: 230), 1)
    }

    /// Ten polls of steady playback, and what they published to the player and to its clock.
    private func publications(_ meta: NuvioMeta, duration: Double,
                              isHLS: Bool = false) throws -> (player: Int, clock: Int, model: PlayerViewModel) {
        let (model, controller) = try makePlayer(meta, duration: duration)
        controller.playsRemoteHLS = isHLS
        for tick in 1...4 { play(model, controller, at: 10 + Double(tick) / 4) }
        var published = (player: 0, clock: 0)
        let player = model.objectWillChange.sink { published.player += 1 }
        let clock = model.clock.objectWillChange.sink { published.clock += 1 }
        defer { [player, clock].forEach { $0.cancel() } }
        for tick in 5...14 { play(model, controller, at: 10 + Double(tick) / 4) }
        return (published.player, published.clock, model)
    }

    func testOnlyAFilmWithoutALengthPublishesMoreThanBefore() throws {
        let known = try publications(film, duration: 300)
        XCTAssertEqual([known.player, known.clock], [0, 10])
        XCTAssertEqual(known.model.clock.position, 13.5)

        // A channel, then one that nothing marks as live but its playlist.
        for live in [try publications(channel, duration: 0), try publications(film, duration: 0, isHLS: true)] {
            XCTAssertEqual([live.player, live.clock], [0, 0])
            XCTAssertEqual([live.model.time.current, live.model.clock.position, live.model.clock.livePosition], [0, 0, 0])
        }

        let unknown = try publications(film, duration: 0)
        XCTAssertEqual([unknown.player, unknown.clock], [0, 10])
        XCTAssertEqual(unknown.model.clock.position, 13.5)
    }

    /// A source that cannot be sought is most often a live channel that nothing marks as one: when another
    /// source or engine takes over, the time already watched must not be asked for.
    func testAStreamThatCannotBeSoughtStartsAgainWithoutAPosition() throws {
        var asked: [Double?] = []
        let model = PlayerViewModel(sessionCoordinator: PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { request, _, _ in asked.append(request.resumePositionSeconds) }
        ))
        model.load(url: URL(string: "https://example.test/stream")!, meta: film, subtitle: "", resumeFrom: nil,
                   isActionPlaybackSession: true)
        let controller = try XCTUnwrap(AetherPlaybackController())
        defer {
            model.shutdown()
            controller.destroyPlayer()
        }
        controller.engine.isSourceSeekable = false
        controller.engine.hasFirstFrameReadyForDisplay = true
        controller.engine.state = .playing
        controller.engine.playbackPhase = .playing
        play(model, controller, at: 59.75)
        play(model, controller, at: 60)

        XCTAssertTrue(model.switchPlaybackEngine(to: .aether))
        XCTAssertEqual(asked, [nil, nil])
    }

    /// The position the engine still gives while it opens the file again is not that of a film without a length.
    func testALengthOnceKnownIsNotLost() throws {
        let (model, controller) = try makePlayer(film, duration: 300)
        play(model, controller, at: 17)
        controller.engine.duration = 0
        play(model, controller, at: 3)
        XCTAssertEqual(model.time, PlayerTime(current: 17, duration: 300))

        // Its copy of the length follows on the main queue.
        for _ in 0..<500 where controller.durationMs > 0 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(controller.durationMs, 0)
        play(model, controller, at: 4)
        XCTAssertEqual(model.time, PlayerTime(current: 17, duration: 300))
        XCTAssertEqual(model.clock.duration, 300)
    }
}
