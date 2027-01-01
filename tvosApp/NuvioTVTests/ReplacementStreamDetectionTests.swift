import XCTest
import CoreGraphics
@testable import NuvioTV

@MainActor
private final class ReplacementDetectionTestEngine: PlaybackEngineControlling {
    var onPlaybackSuspended: ((Int64, Int64) -> Void)?
    var onFirstFrameReady: (() -> Void)?
    let audioTracks: [PlaybackTrackInfo] = []
    let subtitleTracks: [PlaybackTrackInfo] = []
    var isPlayerLoading = false
    var isPlayerPlaying = false
    var isTransportPlaying = false
    var isPlayerEnded = false
    var isAtEndOfFile = false
    var hasCoherentTimeSample = false
    var hasFirstFrameReadyForDisplay = false
    var durationMs: Int64 = 0
    var positionMs: Int64 = 0
    var bufferedMs: Int64 = 0
    var currentSpeed: Float = 1
    var currentErrorMessage = ""
    var videoFrameSize = CGSize.zero
    var playbackDebugInfo = PlaybackDebugInfo(player: "Test")
    var loadingStepMessage: String?
    var supportsAudioProcessing = false

    func loadFile(_ urlString: String) {}
    func playPlayback() {}
    func pausePlayback() {}
    func seekToMs(_ ms: Int64) {}
    func seekToMs(_ ms: Int64, exact: Bool) {}
    func setSpeed(_ speed: Float) {}
    func setAspectMode(_ mode: PlayerAspectMode) {}
    func setSubtitleDelay(_ seconds: Double) {}
    func setAudioDelay(_ seconds: Double) {}
    func setAudioVolumeGain(dB: Double) {}
    func setAudioProcessing(dialogue: EnhanceDialogueMode, reduceLoud: Bool) {}
    func selectAudio(_ trackId: Int) {}
    func selectSubtitle(_ trackId: Int) {}
    func addSubtitle(_ subtitle: NuvioSubtitle, select: Bool) {}
    func addAudioUrl(_ url: String) {}
    func applySubtitleStyle() {}
    func destroyPlayer() {}
    func refreshPlaybackState() {}
}

final class ReplacementStreamDetectionTests: XCTestCase {
    @MainActor
    func testShortClipWithoutExpectedDurationOrResumeIsNotReplacement() {
        XCTAssertFalse(PlayerViewModel.streamLooksLikeReplacement(
            loadedDuration: 90,
            pendingResumeSeconds: nil,
            expectedDurationSeconds: nil,
            isStandalonePlaybackSession: false,
            isLiveStream: false
        ))
    }

    @MainActor
    func testShortClipComparedWithKnownLongTitleIsReplacement() {
        XCTAssertTrue(PlayerViewModel.streamLooksLikeReplacement(
            loadedDuration: 90,
            pendingResumeSeconds: nil,
            expectedDurationSeconds: 2_400,
            isStandalonePlaybackSession: false,
            isLiveStream: false
        ))
    }

    @MainActor
    func testResumeBeyondLoadedDurationIsReplacement() {
        XCTAssertTrue(PlayerViewModel.streamLooksLikeReplacement(
            loadedDuration: 90,
            pendingResumeSeconds: 600,
            expectedDurationSeconds: nil,
            isStandalonePlaybackSession: false,
            isLiveStream: false
        ))
    }

    @MainActor
    func testFullEpisodeIsNotReplacementWhenResumeExceedsDuration() {
        XCTAssertFalse(PlayerViewModel.streamLooksLikeReplacement(
            loadedDuration: 2_525,
            pendingResumeSeconds: 3_000,
            expectedDurationSeconds: nil,
            isStandalonePlaybackSession: false,
            isLiveStream: false
        ))
    }

    @MainActor
    func testFullEpisodeIsNotReplacementWhenMuchShorterThanExpectedDuration() {
        XCTAssertFalse(PlayerViewModel.streamLooksLikeReplacement(
            loadedDuration: 2_869,
            pendingResumeSeconds: nil,
            expectedDurationSeconds: 6_000,
            isStandalonePlaybackSession: false,
            isLiveStream: false
        ))
    }

    @MainActor
    func testShortLiveStreamWithoutKnownMismatchIsNotReplacement() {
        XCTAssertFalse(PlayerViewModel.streamLooksLikeReplacement(
            loadedDuration: 90,
            pendingResumeSeconds: nil,
            expectedDurationSeconds: nil,
            isStandalonePlaybackSession: false,
            isLiveStream: true
        ))
    }

    @MainActor
    func testKnownDurationMismatchIsStillDetectedForLiveStream() {
        XCTAssertTrue(PlayerViewModel.streamLooksLikeReplacement(
            loadedDuration: 90,
            pendingResumeSeconds: nil,
            expectedDurationSeconds: 2_400,
            isStandalonePlaybackSession: false,
            isLiveStream: true
        ))
    }

    @MainActor
    func testExpectedDurationIgnoresSyntheticUpNextDurationAndKeepsWatchedDuration() {
        let meta = NuvioMeta(
            id: "tt-replacement-duration",
            name: "Episode",
            type: "series",
            runtime: "8 min"
        )
        let upNextEntry = ContinueWatchingItem(
            meta: meta,
            streamUrl: "",
            position: 30,
            duration: 3_600,
            lastWatchedAt: Date(),
            season: 1,
            episode: 2,
            isUpNext: true
        )
        XCTAssertEqual(PlayerViewModel.expectedDuration(for: meta, progressItem: upNextEntry), 480)

        let watchedEntry = ContinueWatchingItem(
            meta: meta,
            streamUrl: "test://watched-episode",
            position: 300,
            duration: 2_400,
            lastWatchedAt: Date(),
            season: 1,
            episode: 1
        )
        XCTAssertEqual(PlayerViewModel.expectedDuration(for: meta, progressItem: watchedEntry), 2_400)
    }

    @MainActor
    func testExpectedDurationComesOnlyFromTheSameEpisode() {
        let meta = NuvioMeta(
            id: "tt-replacement-other-episode",
            name: "Series",
            type: "series",
            runtime: "22 min"
        )
        // Episode 110 was watched from a source that serves three episodes in one file.
        let longFileEntry = ContinueWatchingItem(
            meta: meta,
            streamUrl: "test://three-episodes-in-one-file",
            position: 600,
            duration: 4_250,
            lastWatchedAt: Date(),
            season: 1,
            episode: 110
        )

        XCTAssertEqual(
            PlayerViewModel.expectedDuration(for: meta, progressItem: longFileEntry, episode: (season: 1, episode: 110)),
            4_250
        )
        // Episode 112 is another file: the title's runtime applies.
        let expected = PlayerViewModel.expectedDuration(
            for: meta, progressItem: longFileEntry, episode: (season: 1, episode: 112)
        )
        XCTAssertEqual(expected, 1_320)
        // A single-episode file of 22 minutes is then not taken for an expired-link slate.
        XCTAssertFalse(PlayerViewModel.streamLooksLikeReplacement(
            loadedDuration: 1_344,
            pendingResumeSeconds: nil,
            expectedDurationSeconds: expected,
            isStandalonePlaybackSession: false,
            isLiveStream: false
        ))
        // Even against the other episode's length, a full episode is not a slate.
        XCTAssertFalse(PlayerViewModel.streamLooksLikeReplacement(
            loadedDuration: 1_344,
            pendingResumeSeconds: nil,
            expectedDurationSeconds: 4_250,
            isStandalonePlaybackSession: false,
            isLiveStream: false
        ))
    }

    @MainActor
    func testContinueWatchingResumePastReplacementSlateFailsOverInsteadOfEndingBlack() async throws {
        let coordinator = PlaybackSessionCoordinator(
            engineSettingProvider: { "AetherEngine" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        let slateURL = try XCTUnwrap(URL(string: "https://slate.elfhosted.com/expired.mp4"))
        let fallbackURL = try XCTUnwrap(URL(string: "https://cdn.example.test/episode.mkv"))
        let meta = NuvioMeta(
            id: "tt-cw-slate-failover-\(UUID().uuidString)",
            name: "Series",
            type: "series",
            runtime: "60 min"
        )
        let episode = NuvioVideo(id: "\(meta.id):1:3", title: "Episode 3", season: 1, episode: 3)
        let failoverTriggered = expectation(description: "Replacement slate triggers failover")
        var capturedExclusions: [String] = []
        model.reloadCurrentStream = { _, excluded in
            capturedExclusions = excluded
            failoverTriggered.fulfill()
            return PreparedNextStream(
                url: fallbackURL,
                subtitleLine: "S1 · E3 · Episode 3",
                subtitles: []
            )
        }
        defer {
            model.cancelStartupBenchmark()
            model.shutdown()
        }

        model.load(
            url: slateURL,
            meta: meta,
            subtitle: "S1 · E3 · Episode 3",
            resumeFrom: 1_460.003,
            currentEpisode: episode
        )

        let engine = ReplacementDetectionTestEngine()
        engine.isPlayerLoading = false
        engine.isPlayerPlaying = false
        engine.isTransportPlaying = false
        engine.isPlayerEnded = true
        engine.isAtEndOfFile = true
        engine.hasFirstFrameReadyForDisplay = false
        engine.hasCoherentTimeSample = true
        engine.durationMs = 120_000
        engine.positionMs = 1_460_003

        model.pollForTesting(using: engine)

        XCTAssertTrue(model.didDetectReplacementStream)
        XCTAssertFalse(model.hasRenderedFirstFrame)
        XCTAssertEqual(model.status, .buffering, "Startup replacement detection must keep loading instead of flipping to .ended")
        await fulfillment(of: [failoverTriggered], timeout: 2)
        XCTAssertTrue(capturedExclusions.contains(slateURL.absoluteString))
    }

    /// MPV gives no length for a film whose file does not tell it. The film has played all the same, so its
    /// next failure is a new one: it must not end on the error screen after the third of the evening.
    @MainActor
    func testAFilmThatPlayedGetsAllItsAttemptsBackAtTheNextFailure() async throws {
        // A clip that stands for an expired link may not tell its length either: it gives nothing back.
        for (durationMs, positionMs, isClip): (Int64, Int64, Bool) in [
            (150_000, 70_000, false), (0, 70_000, false), (0, 5_000, true)
        ] {
            let film = NuvioMeta(id: "tt-failover-\(UUID().uuidString)", name: "Film", type: "movie")
            let model = PlayerViewModel(sessionCoordinator: PlaybackSessionCoordinator(
                engineSettingProvider: { "MPVKit" }, loadDispatcher: { _, _, _ in }
            ))
            defer {
                model.cancelStartupBenchmark()
                model.shutdown()
                ContinueWatchingStore.remove(metaId: film.id)
            }
            var reloads = 0
            model.reloadCurrentStream = { _, _ in
                reloads += 1
                return PreparedNextStream(
                    url: URL(string: "https://cdn.example.test/film-\(reloads).mkv")!, subtitleLine: "", subtitles: []
                )
            }
            model.load(url: URL(string: "https://cdn.example.test/film-0.mkv")!,
                       meta: film, subtitle: "", resumeFrom: nil)

            let attempts = ProfileSettings.current.object(forKey: SettingsKey.sourceFallbackMaxSources) as? Int ?? 3
            for failure in 1...attempts + 1 {
                let engine = ReplacementDetectionTestEngine()
                engine.isPlayerPlaying = true
                engine.isTransportPlaying = true
                engine.hasFirstFrameReadyForDisplay = true
                engine.hasCoherentTimeSample = true
                engine.durationMs = durationMs
                for step: Int64 in [0, 1_000] {
                    engine.positionMs = positionMs + step
                    model.pollForTesting(using: engine)
                }
                engine.currentErrorMessage = "The connection was lost"
                model.pollForTesting(using: engine)
                if isClip, failure > attempts {
                    guard case .error = model.status else { return XCTFail("Still trying: \(model.status)") }
                    XCTAssertEqual(reloads, attempts)
                    break
                }
                for _ in 0..<500 where reloads < failure || model.isSwitchingSource || model.isReloadingStream {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertEqual(reloads, failure, "length \(durationMs)")
                if reloads < failure { break }
            }
        }
    }

    @MainActor
    func testReplacementSlateIsDetectedDuringStartupBeforeFirstFrameRenders() async throws {
        let coordinator = PlaybackSessionCoordinator(
            engineSettingProvider: { "AetherEngine" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        let slateURL = try XCTUnwrap(URL(string: "https://slate.elfhosted.com/expired.mp4"))
        let meta = NuvioMeta(
            id: "tt-slate-start-\(UUID().uuidString)",
            name: "Movie",
            type: "movie",
            runtime: "95 min"
        )
        let failoverTriggered = expectation(description: "Slate detected before first frame")
        model.reloadCurrentStream = { _, _ in
            failoverTriggered.fulfill()
            return nil
        }
        defer {
            model.cancelStartupBenchmark()
            model.shutdown()
        }

        model.load(
            url: slateURL,
            meta: meta,
            subtitle: "",
            resumeFrom: nil
        )

        let engine = ReplacementDetectionTestEngine()
        engine.isPlayerLoading = false
        engine.isPlayerPlaying = true
        engine.isTransportPlaying = true
        engine.hasFirstFrameReadyForDisplay = false
        engine.hasCoherentTimeSample = true
        engine.durationMs = 120_000
        engine.positionMs = 200

        model.pollForTesting(using: engine)

        XCTAssertTrue(model.didDetectReplacementStream)
        XCTAssertFalse(model.hasRenderedFirstFrame)
        await fulfillment(of: [failoverTriggered], timeout: 2)
    }

    @MainActor
    func testPrematureStartupEOFBeyondReplacementThresholdFailsOverAndSurfacesErrorWhenExhausted() async throws {
        let coordinator = PlaybackSessionCoordinator(
            engineSettingProvider: { "AetherEngine" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        let brokenURL = try XCTUnwrap(URL(string: "https://cdn.example.test/short-cut.mkv"))
        let meta = NuvioMeta(
            id: "tt-premature-eof-\(UUID().uuidString)",
            name: "Movie",
            type: "movie"
        )
        let failoverTriggered = expectation(description: "Premature EOF triggers failover")
        model.reloadCurrentStream = { _, _ in
            failoverTriggered.fulfill()
            return nil
        }
        defer {
            model.cancelStartupBenchmark()
            model.shutdown()
        }

        model.load(
            url: brokenURL,
            meta: meta,
            subtitle: "",
            resumeFrom: 2_680
        )
        XCTAssertNotNil(model.loadWatchdogTask)

        let engine = ReplacementDetectionTestEngine()
        engine.isPlayerLoading = false
        engine.isPlayerPlaying = false
        engine.isPlayerEnded = true
        engine.isAtEndOfFile = true
        engine.hasFirstFrameReadyForDisplay = false
        engine.hasCoherentTimeSample = true
        engine.durationMs = 2_650_000
        engine.positionMs = 2_680_000

        model.pollForTesting(using: engine)

        XCTAssertFalse(model.didDetectReplacementStream)
        XCTAssertEqual(model.status, .buffering)
        await fulfillment(of: [failoverTriggered], timeout: 2)
        for _ in 0..<20 where model.status == .buffering {
            await Task.yield()
        }
        guard case .error = model.status else {
            return XCTFail("Exhausted premature startup EOF must surface an error overlay")
        }
        XCTAssertNil(model.loadWatchdogTask)
    }

    func testStatusOverlayPolicyKeepsLoadingOverlayOnEndedStartupAndHidesAfterPlayback() {
        XCTAssertEqual(
            PlayerStatusOverlayPolicy.resolve(
                hasErrorDiagnostic: false,
                hasPendingLivePreviewHandoff: false,
                status: .ended,
                isLoadingOverlayVisible: true,
                hasRenderedFirstFrame: false,
                hasRebufferProgress: false
            ),
            .loadingOverlay
        )
        XCTAssertEqual(
            PlayerStatusOverlayPolicy.resolve(
                hasErrorDiagnostic: false,
                hasPendingLivePreviewHandoff: false,
                status: .ended,
                isLoadingOverlayVisible: false,
                hasRenderedFirstFrame: true,
                hasRebufferProgress: false
            ),
            .hidden
        )
        XCTAssertEqual(
            PlayerStatusOverlayPolicy.resolve(
                hasErrorDiagnostic: true,
                hasPendingLivePreviewHandoff: false,
                status: .error("Failed"),
                isLoadingOverlayVisible: true,
                hasRenderedFirstFrame: false,
                hasRebufferProgress: false
            ),
            .errorDiagnostic
        )
    }
}
